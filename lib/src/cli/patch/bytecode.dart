import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../core.dart';
import '../baseline/manifest.dart';
import '../build/pins.dart';
import '../build/virtual_paths.dart';
import '../version.dart';
import 'hooks.dart';
import 'pipeline.dart';
import 'rules.dart';
import 'sources.dart';
import 'summary.dart';

typedef _Module = ({
  Map<String, Object?> remap,
  Map<String, String> names,
  String dir,
});

/// A bytecode host's patch: a dynamic module of the changed code, linked
/// against the host. The lean tier carries the application's own packages;
/// the whole tier also every free dependency.
class BytecodeProducer implements CodeProducer {
  BytecodeProducer(this.run);
  final PatchRun run;
  late final Map<String, dynamic> compileReceipt;
  late Set<String> own;
  Set<String>? wholeOwn;
  late String tier;
  bool dependencyChanged = false;

  PatchPipeline get _p => run.pipeline;
  String get _baseline => run.resolved.compileRoot;

  @override
  Future<void> prepare() async {
    final manifest = run.resolved.compile;
    require(
      run.resolved.receipt['module_identity'] == 1,
      'PATCH_BASELINE_INCOMPATIBLE',
      'Rebuild this bytecode host to support publication-time sequences.',
    );
    require(
      manifest['flutter_version'] == _p.sdk.version &&
          manifest['engine_commit'] == _p.sdk.engine,
      'PATCH_BASELINE_INCOMPATIBLE',
      'SDK differs from baseline',
    );
    // Bytecode patches install only on hosts with a host policy.
    require(
      [3, 5].contains(manifest['schema']) &&
          manifest['runtime_bootstrap'] == true &&
          manifest['host_policy_sha256'] is String,
      'BASELINE_NOT_RELEASE',
      'A baseline archived by build ${run.req.platform} is required',
    );
    final usage = await _p.commands.run(_p.sdk.dart, [_p.tool, '--help']);
    require(
      usage.contains('compile-patch'),
      'TOOLS_VERSION_UNSUPPORTED',
      'Tools with compile-patch support are required; update the tools release',
    );
    run.facts.sourcePositionsUnsupported =
        run.req.sourcePositions && !usage.contains('source_positions');
    compileReceipt = await baselineObject(
      p.join(_baseline, 'compile_receipt.json'),
    );
  }

  @override
  Future<void> inputs(bool dependencyChanged) async {
    final facts = run.facts, changed = facts.changed, app = run.app;
    final oldState = run.receipt['package_inputs'] as Map;
    final oldRoots = await packageRoots(
      p.join(run.resolved.releaseRoot, 'package_config.json'),
    );
    final roots = await packageRoots(run.config);
    final hashes =
        (await readObject(p.join(_baseline, 'source_hashes.json')))['files']
            as Map;
    final compiled = {
      for (final key in hashes.keys)
        Uri.parse(key as String).pathSegments.first,
    };
    final now = await computePackagePins(
      run.config,
      app,
      leaves: const {runtimePackage},
    );
    // The application and what the patch imports that is new since the release.
    own = {app};
    final imported = <String>{}, scanned = <String>{};
    // Adds what package [start] imports, and what the packages the host lacks
    // import in turn: the patch would bring those along.
    Future<void> scan(String start) async {
      final queue = [start];
      while (queue.isNotEmpty) {
        final name = queue.removeLast();
        if (!scanned.add(name)) continue;
        for (final used in await importedPackages(roots, name)) {
          imported.add(used);
          if (!roots.containsKey(used)) continue;
          if (!oldRoots.containsKey(used)) own.add(used);
          if (own.contains(used) ||
              (!compiled.contains(used) && now.free.contains(used))) {
            queue.add(used);
          }
        }
      }
    }

    await scan(app);
    // Whether a change of package [name] can reach the patch. It cannot when
    // the host never compiled the package and the patch does not import it (a
    // dev dependency, what this plugin's command line needs), or when only this
    // plugin uses it: that is the host's copy.
    bool matters(String name) =>
        name != runtimePackage &&
        (imported.contains(name) ||
            name == 'dynamic_modules' ||
            (compiled.contains(name) &&
                (!roots.containsKey(name)
                    ? !_onlyRuntimeUsed(name)
                    : now.pinned.containsKey(name) ||
                          now.free.contains(name))));
    for (final row in hashes.entries) {
      final uri = Uri.parse(row.key as String), name = uri.pathSegments.first;
      if (name != app && !matters(name)) continue;
      final root = roots[name] as Uri?;
      final file = root == null
          ? null
          : File.fromUri(root.resolve(uri.pathSegments.skip(1).join('/')));
      if (file == null ||
          !await file.exists() ||
          await hashFile(file.path) != row.value) {
        changed.add(row.key as String);
      }
    }
    // A changed package the host compiled is carried, with what it imports.
    for (final c in [...changed]) {
      final name = c.startsWith('dependency:')
          ? c.substring('dependency:'.length)
          : Uri.parse(c).pathSegments.first;
      if (compiled.contains(name) && now.free.contains(name)) await scan(name);
    }
    changed.removeWhere(
      (c) =>
          c.startsWith('dependency:') &&
          !matters(c.substring('dependency:'.length)),
    );
    dependencyChanged = changed.any((c) => !c.startsWith('package:$app/'));
    facts.keptImported = facts.keptPackages.intersection(imported);
    // A changed define changes every library that reads it, as an edit
    // of that library would.
    for (final reader in facts.defineReaders.values.expand((r) => r)) {
      final name = Uri.parse(reader).pathSegments.first;
      if (changed.contains(reader) || !hashes.containsKey(reader)) {
        continue;
      }
      changed.add(reader);
      if (name != app) dependencyChanged = true;
    }
    // The generated host.dart imports the host's entry file: a different
    // --target is a mistake, not a dependency change for the whole tier to
    // carry (it would ship the other entry's main).
    require(
      !changed.contains('package:dynamic_modules/host.dart'),
      'PATCH_TARGET_MISMATCH',
      'The host was built from a different entry file than ${run.target}; '
          'patch with the --target the host was built with.',
    );
    // Libraries the host never compiled are new only if they changed since
    // the release (older baselines did not record them: all count).
    final released = oldState[app] is Map
        ? (oldState[app] as Map)['dart_files'] as Map?
        : null;
    for (final name in own) {
      final root = roots[name] as Uri?;
      if (root == null) continue;
      await for (final entity in Directory.fromUri(
        root,
      ).list(recursive: true, followLinks: false)) {
        if (entity is File && entity.path.endsWith('.dart')) {
          final relative = p
              .relative(entity.path, from: root.toFilePath())
              .replaceAll('\\', '/');
          final identity = 'package:$name/$relative';
          if (hashes.containsKey(identity)) continue;
          if (name == app &&
              released != null &&
              released[relative] == await hashFile(entity.path)) {
            continue;
          }
          changed.add(identity);
        }
      }
    }
    // Native plugin capability cannot be supplied by a Dart module.
    for (final name in roots.keys) {
      if (name == app) continue;
      final spec = File.fromUri(
        (roots[name] as Uri).resolve('../pubspec.yaml'),
      );
      if (!await spec.exists()) continue;
      final data = loadYaml(await spec.readAsString());
      final plugin =
          data is Map &&
          data['flutter'] is Map &&
          (data['flutter'] as Map)['plugin'] != null;
      if (plugin &&
          (!oldRoots.containsKey(name) ||
              changed.any((c) => c.startsWith('package:$name/')))) {
        facts.changedPlugins.add(name);
      }
    }
    trace('source changes');
    // The whole tier renames every free package into the module as well.
    // The packages pinned at the host build (native capability and all it
    // reaches) always stay the host's, so changing one needs a release.
    final pinned = compileReceipt['pinned_packages'];
    if (pinned is Map) {
      final changedPackages = {
        for (final c in changed)
          if (c.startsWith('dependency:'))
            c.substring('dependency:'.length)
          else if (c.startsWith('package:'))
            Uri.parse(c).pathSegments.first,
        for (final name in pinned.keys.cast<String>())
          if (!roots.containsKey(name) && matters(name)) name,
      };
      for (final name in changedPackages.toList()..sort()) {
        if (!pinned.containsKey(name)) continue;
        final row = pinned[name] as Map;
        facts.changedPinned[name] = (
          why: row['reason'] == 'dependency'
              ? 'reached via ${(row['via'] as List).join(' -> ')}'
              : '${row['reason']}',
          version: oldState[name] is Map ? oldState[name]['version'] : null,
        );
      }
      facts.newlyPinned.addAll(
        now.pinned.keys.where((n) => !pinned.containsKey(n)).toList()..sort(),
      );
      wholeOwn = {...own, ...now.free.where((n) => !pinned.containsKey(n))};
    }
    require(
      !dependencyChanged || wholeOwn != null,
      'PATCH_BASELINE_INCOMPATIBLE',
      'This host predates pinned-package records; rebuild it to patch '
          'dependency changes',
    );
    this.dependencyChanged = dependencyChanged;
    tier = dependencyChanged ? 'whole' : 'lean';
  }

  /// Whether the host has package [name] only because this plugin needs it.
  bool _onlyRuntimeUsed(String name) {
    final row = (compileReceipt['pinned_packages'] as Map?)?[name];
    final via = row is Map ? row['via'] : null;
    return via is List && via.first == runtimePackage;
  }

  /// The first errors of a failed compile, and that the host's copy of this
  /// plugin is what the patch compiles with, when the project's is another.
  String _compileErrors(Map<String, dynamic> report) {
    final errors = [
      for (final row in report['diagnostics'] as List? ?? const [])
        if (row is Map) '${row['message']}'.trim(),
    ];
    String? version(Map? inputs) =>
        (inputs?[runtimePackage] as Map?)?['version'] as String?;
    final host = version(run.receipt['package_inputs'] as Map?);
    return [
      for (final error in errors.take(3)) '$error; ',
      if (host != null && host != packageVersion)
        'the host has $runtimePackage $host, so a patch cannot use what '
            'later versions added to it; ',
    ].join();
  }

  final Map<String, _Module> _modules = {};
  Future<_Module> _module(String tier) async {
    if (_modules[tier] case final ready?) return ready;
    final dir = p.join(run.work, tier == 'lean' ? 'module' : 'module-whole');
    final remap = await remapSources(
      run.config,
      dir,
      tier == 'lean' ? own : wholeOwn!,
      run.req.moduleId,
    );
    require(
      !await File(p.join(dir, run.app, '__patch_entry.dart')).exists(),
      'PATCH_SOURCE_INVALID',
      'Application uses reserved __patch_entry.dart',
    );
    return _modules[tier] = (
      remap: remap,
      names: Map<String, String>.from(remap['names'] as Map),
      dir: dir,
    );
  }

  Future<Map<String, dynamic>> _compile() async {
    final req = run.req, work = run.work;
    run.phase = '$tier-emit';
    final m = await _module(tier);
    final names = m.names;
    await File(p.join(m.dir, run.app, '__patch_entry.dart')).writeAsString(
      patchEntry(
        names[run.app]!,
        run.target.substring(4),
        req.moduleId,
        run.resolved.fingerprint,
        tier,
      ),
    );
    // As for the baseline kernel: virtual source URIs keep the run's work
    // path (and the developer's directories) out of the shipped module.
    final virtual = await VirtualPackages.write(m.remap['packages'] as String, [
      p.absolute(work),
      p.absolute(_p.cache),
    ]);
    final input = p.join(work, '${run.phase}-request.json'),
        output = p.join(work, '${run.phase}-report.json');
    await writeObject(input, {
      'tier': tier,
      // Lets the whole tier drop Flutter's code for other platforms.
      'target_os': req.platform,
      'environment_defines': run.inputs.compileDefines,
      'emit': true,
      'source_positions': req.sourcePositions,
      // Tools call this module identity 'seq'; it is not patch_seq.
      'seq': req.moduleId,
      'fingerprint': run.resolved.fingerprint,
      'entry': 'package:${names[run.app]}/__patch_entry.dart',
      'packages': virtual.packagesUri,
      'filesystem_scheme': virtualScheme,
      'filesystem_roots': virtual.roots,
      'baseline': p.join(_baseline, 'app.dill'),
      'interface': p.join(_baseline, 'dynamic_interface.yaml'),
      'compiler_interface': p.join(_baseline, 'compiler_interface.json'),
      'platform': p.join(
        _p.sdk.root,
        (run.resolved.compile['platform'] as Map)['path'] as String,
      ),
      'allocated': p.join(_baseline, 'allocate_finalized.json'),
      'own': names.values.toList(),
      'original_own': (tier == 'lean' ? own : wholeOwn!).toList(),
      'out': p.join(work, 'module.bc'),
    });
    final result = await _p.commands.runResult(_p.sdk.dart, [
      _p.tool,
      'compile-patch',
      '--request',
      input,
    ]);
    await File(p.join(work, '${run.phase}.log'))
        .writeAsString('${result.stdout}\n${result.stderr}');
    if (result.exitCode != 0) {
      throw stepFailure('PATCH_TOOL_FAILED', 'Compiler/checker', result, work);
    }
    // Tools write their report to stdout; CFE incidental diagnostics stay in the log.
    await File(output).writeAsString(result.stdout);
    final report = await readObject(output);
    // The host's icon list only feeds font subsetting; reports keep its size.
    run.reports.add({
      for (final entry in report.entries)
        if (entry.key != 'host_icons') entry.key: entry.value,
      if (report['host_icons'] case final List icons)
        'host_icon_count': icons.length,
    });
    require(
      report['status'] != 'compile_failed',
      'PATCH_COMPILE_FAILED',
      'Source compilation failed: ${_compileErrors(report)}evidence: $work',
    );
    run.facts.report = report;
    run.rules.check(PatchStage.compile, run.facts);
    return report;
  }

  @override
  Future<PatchCode> produce() async {
    final req = run.req, work = run.work, sdk = _p.sdk;
    // Before the bundle build: it shadows hook packages in this config.
    await _module(tier);
    run.phase = 'resources';
    final bundle = p.join(work, 'flutter_assets');
    final options = await run.inputs.flutterOptions(run.project, bundle: true);
    // The bundle build compiles the whole app once more just for assets.
    // Meanwhile the module compiles: assets never change it. The compile
    // emits right away (the tool emits only when every check passes).
    final bundling = withoutBuildHooks(
      run.config,
      p.join(work, 'no-hooks'),
      () => _p.commands.run(
        sdk.host.flutterLauncher(_p.managed),
        [
          '--suppress-analytics',
          'build',
          'bundle',
          '--release',
          '--no-pub',
          '--target-platform',
          req.platform == 'ios' ? 'ios' : 'android-arm64',
          '--target',
          run.target,
          ...options,
          '--asset-dir',
          bundle,
        ],
        cwd: run.project,
        extraEnvironment: run.inputs.flutterEnvironment,
      ),
    );
    // Its failure is reported when it is awaited, also if it comes first.
    final compiling = _compile()..ignore();
    try {
      await bundling;
    } catch (_) {
      await compiling.then<void>((_) {}, onError: (_) {});
      rethrow;
    }
    var outcome = await compiling;
    var missing = const <String>{};
    // Lean rejected: the whole tier carries the free packages the module
    // used through the host interface, and may pass.
    if (outcome['status'] != 'compiled' && tier == 'lean' && wholeOwn != null) {
      tier = 'whole';
      missing = {
        for (final match in RegExp(
          r'package:(\w+)/',
        ).allMatches(jsonEncode(outcome['checks'])))
          if (wholeOwn!.contains(match[1]) && !own.contains(match[1]))
            match[1]!,
      };
      outcome = await _compile();
    }
    run.facts
      ..tier = tier
      ..report = outcome;
    final hostFiles = (run.receipt['resources'] as Map?)?['files'] as Map?;
    // Tools that leave out code the patch cannot reach list what is in it.
    final emitted = outcome['emitted_libraries'] as List?;
    final carried = tier == 'lean' || emitted == null
        ? wholeOwn ?? own
        : {
            for (final uri in emitted)
              ?RegExp(r'^package:patch\.\d+\.(\w+)/').firstMatch('$uri')?[1],
          };
    return PatchCode(
      kind: 'bytecode',
      file: p.join(work, 'module.bc'),
      bundle: bundle,

      // A host with whole icon fonts gets whole ones, carried only when
      // they changed.
      fonts: (payload) => payload.collectFonts(
        outcome['fonts'] as List? ?? [],
        hostIcons: outcome['host_icons'] as List?,
        hostFiles: hostFiles ?? const {},
        wholeFamilies: !run.inputs.treeShakeIcons,
      ),
      metadata: {'tier': tier},
      report: {
        'tier': tier,
        if (tier == 'whole')
          'upgrade': {
            'dependency_changed': dependencyChanged,
            'carried_packages': (carried.toList()..sort()),
            'message': carriedReason(
              {...carried}..remove(run.app),
              changed: {
                for (final c in run.facts.changed)
                  if (c.startsWith('dependency:'))
                    c.substring('dependency:'.length)
                  else if (c.startsWith('package:'))
                    Uri.parse(c).pathSegments.first,
              }.difference(own),
              missing: missing,
            ),
          },
      },
    );
  }
}
