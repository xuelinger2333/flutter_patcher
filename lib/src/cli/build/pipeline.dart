import 'dart:io';

import 'package:path/path.dart' as p;

import 'pins.dart';

import 'package:yaml/yaml.dart';

import '../core.dart';
import '../run_work.dart';
import '../sdk/android.dart';
import '../sdk/artifacts.dart';
import '../sdk/environment.dart';
import '../sdk/package_inputs.dart';
import '../baseline/manifest.dart';
import '../baseline/repository.dart';
import 'workspace.dart';
import 'line_endings.dart';
import 'bootstrap.dart';
import 'defines.dart';
import 'runtime_package.dart';
import 'outputs.dart';
import 'host_policy.dart';
import 'ios.dart';
import 'virtual_paths.dart';

import 'dart:convert';

/// The failure of a `flutter build` whose [output] says it cannot subset
/// icon fonts, naming the first places that build IconData at run time,
/// relative to the [project] it ran in; null for any other output.
Failure? dynamicIconFailure(
  String output, {
  required String evidence,
  String? project,
}) {
  String site(String line) {
    final match = RegExp(r'^(file:\S+?)((?::\d+)*)$').firstMatch(line);
    if (project == null || match == null) return line;
    final path = p.fromUri(Uri.parse(match[1]!));
    return p.isWithin(project, path)
        ? '${p.posix.joinAll(p.split(p.relative(path, from: project)))}'
              '${match[2]}'
        : line;
  }

  final lines = output.split('\n').map((line) => line.trim()).toList();
  final at = lines.indexWhere(
    (line) => line.contains('cannot tree shake icons fonts'),
  );
  if (at < 0) return null;
  final sites = [
    for (final line in lines.skip(at + 1).takeWhile((l) => l.startsWith('- ')))
      site(line.substring(2)),
  ];
  return Failure(
    'BUILD_STEP_FAILED',
    'flutter build cannot subset the icon fonts: code builds IconData at run '
        'time${sites.isEmpty ? '' : ' (${sites.take(3).join(', ')}'
                  '${sites.length > 3 ? ' and ${sites.length - 3} more' : ''})'}. '
        'Use constant IconData, or build the host with --no-tree-shake-icons; '
        'its patches follow it. Evidence: $evidence',
  );
}

class BuildRequest {
  final String project, output, publicKey;
  final String target;
  final String? flavor, versionCode, exportMethod;
  final HostPolicy hostPolicy;

  /// Where the host downloads patches; recorded in its host trust.
  final String? url;

  /// The user's defines, and `flutter build` options passed on to it.
  final Map<String, String> defines;
  final List<String> flutterArgs;

  /// False with `--no-tree-shake-icons` ([BuildInputs.treeShakeIcons]).
  final bool treeShakeIcons;

  /// What an Android host is packaged as; the host is the same either way.
  final AndroidPackage package;

  /// `android` or `ios`, from the host policy's ABI.
  String get platform => platformOfAbi[hostPolicy.fields['abi']]!;

  BuildRequest({
    required this.project,
    required this.output,
    required this.publicKey,
    required this.hostPolicy,
    this.target = 'lib/main.dart',
    this.flavor,
    this.versionCode,
    this.exportMethod,
    this.url,
    this.defines = const {},
    this.flutterArgs = const [],
    this.treeShakeIcons = true,
    this.package = AndroidPackage.apk,
  });
  Future<void> validate() async {
    require(
      target.startsWith('lib/') &&
          !target.split('/').contains('..') &&
          !target.contains('\\') &&
          await File(p.join(project, target)).exists(),
      'BUILD_CONFIG_INVALID',
      'Target must be a Dart entry under lib/.',
    );
    require(
      flavor == null || RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(flavor!),
      'BUILD_CONFIG_INVALID',
      'Invalid flavor.',
    );
    require(
      versionCode == null || RegExp(r'^[0-9]+$').hasMatch(versionCode!),
      'BUILD_CONFIG_INVALID',
      'Invalid versionCode.',
    );
    require(
      exportMethod == null ||
          (platform == 'ios' && iosExportMethods.contains(exportMethod)),
      'BUILD_CONFIG_INVALID',
      '--export-method applies to iOS builds: ${iosExportMethods.join(', ')}.',
    );
    require(
      hostPolicy.fields['fptc_key'] == publicKey &&
          hostPolicy.fields['flavor'] == (flavor ?? 'default') &&
          (versionCode == null ||
              hostPolicy.fields['version_code'] == versionCode),
      'BUILD_CONFIG_INVALID',
      'Host policy differs from build inputs.',
    );
    await rejectLinks(output);
    require(
      !await FileSystemEntity.isDirectory(output) &&
          !await File(output).exists(),
      'BUILD_CONFIG_INVALID',
      'Use a new output directory.',
    );
  }
}

class BuildPipeline {
  final Commands commands;
  final SdkIdentity sdk;
  final String managed, tool, cache, aapt;
  final Map<String, dynamic> engine;
  final BaselineRepository baselines;
  final EnvironmentBuilder environment;

  /// The artifact releases this host is built with; its release records
  /// them, so every patch of it uses the same ones.
  final Map<String, ArtifactRelease> releases;

  /// The engine release's jar, for the engine symbols an app bundle carries
  /// ([writeEngineSymbols]).
  final String? engineJar;
  BuildPipeline(
    this.commands,
    this.sdk,
    this.managed,
    this.tool,
    this.cache,
    this.aapt,
    this.engine,
    this.baselines,
    this.releases, {
    this.engineJar,
  }) : environment = EnvironmentBuilder(cache, commands);

  /// Release receipt fields naming what the host was built with.
  Map<String, Object?> get _built => {
    'artifacts': {
      for (final release in releases.values) release.kind: release.toJson(),
    },
    // What a patch may rely on at boot.
    'engine_capabilities': engine['capabilities'],
  };

  /// What [request]'s host, built in the copy [project], compiles with.
  Future<BuildInputs> inputsOf(BuildRequest request, String project) async =>
      BuildInputs.of(
        target: request.target,
        defines: request.defines,
        flutterArgs: request.flutterArgs,
        treeShakeIcons: request.treeShakeIcons,
        sdk: await sdkDefines(managed),
        flavor: request.flavor,
        buildName: await buildName(project),
        buildNumber: request.hostPolicy.fields['version_code']!,
      );

  Future<Map<String, dynamic>> build(BuildRequest request) async {
    await request.validate();
    _requireOutsideSdk(request.output);
    final work = await RunWork.create(p.join(cache, 'builds/run'));
    require(
      !work.contains(',') && !work.contains('\n'),
      'BUILD_CONFIG_INVALID',
      'Build paths cannot contain commas/newlines.',
    );
    final workspace = BuildWorkspace(work);
    var phase = 'prepare';
    final run = runner(work, () => phase);

    try {
      await _requireTools(run);
      final project = await workspace.copyPackage(
        request.project,
        application: true,
      );
      final crlf = await crlfDartSources(project);
      final inputs = await inputsOf(request, project);
      final package = await _packageName(project);
      phase = 'pub-get';
      final packages = await _pubGet(run, workspace, project);
      // A whole-tier patch carries every free package, so the host interface
      // also covers what they use of the pinned ones.
      final pins = await computePackagePins(
        packages,
        package,
        platform: request.platform,
      );
      await _requireRuntime(packages);
      await installRuntimePackage(
        packages,
        package,
        request.target.substring(4),
      );
      final platform = environment.sdkInput(sdk, managed, _platformPath);
      final baseline = p.join(work, 'baseline');
      await Directory(baseline).create();
      phase = 'analysis';
      final analysis = await _compileAnalysis(
        run,
        work,
        project,
        packages: packages,
        platform: platform,
        inputs: inputs,
      );
      final surface = await _extractSurface(run, work, analysis, package, pins);
      final iface = p.join(baseline, 'dynamic_interface.yaml');
      phase = 'interface';
      await _mergeInterface(
        run,
        work,
        analysis,
        surface,
        platform: platform,
        iface: iface,
        details: p.join(baseline, 'interface_detailed.json'),
      );
      phase = 'baseline-kernel';
      final virtual = await VirtualPackages.write(packages, [
        p.absolute(work),
        p.absolute(cache),
      ]);
      await _compileBaseline(
        run,
        project,
        baseline,
        virtual: virtual,
        platform: platform,
        iface: iface,
        inputs: inputs,
      );
      await _inspect(
        run,
        baseline,
        virtual,
        packages,
        compilerInterface: p.join(baseline, 'compiler_interface.json'),
      );
      final identity = fingerprint(
        await hashFile(p.join(baseline, 'app.dill')),
        sdk.engine,
        await hashFile(iface),
        sdk.version,
        hostPolicyHash: request.hostPolicy.digest,
      );
      // Capture user/plugin sources before injecting generated native policy.
      // The latter has its own fingerprint/APK binding, not a source-file input
      // that the unchanged application must reproduce when preparing a patch.
      final sourceInputs = await packageInputs(packages, application: package);
      final hostTrust = await writeHostTrust(
        project,
        baseline,
        request.hostPolicy,
        identity,
        url: request.url,
      );
      final target = await writeBootstrapEntry(
        workspace.resolution,
        bootstrapSource(
          package,
          request.target.substring(4),
          identity,
          request.publicKey,
        ),
      );
      phase = 'runtime-dependency';
      await addRuntimeDependency(
        project,
        workspace.resolution,
        (arguments) => run(sdk.host.flutterLauncher(managed), [
          '--suppress-analytics',
          'pub',
          ...arguments,
        ], cwd: project),
      );
      final ios = request.platform == 'ios';
      phase = ios ? 'ipa' : request.package.command;
      final trace = p.join(work, 'precompiler-trace.json'),
          hostDump = p.join(work, 'host_compiler_interface.json');
      // Kept whole, the pinned packages' calls are no longer known to have
      // one target; gen_snapshot compiles each as a check for that target
      // and a direct call.
      final extra = [
        '--extra-front-end-options=--dynamic-interface=$iface,--dump-detailed-dynamic-interface=$hostDump',
        '--extra-gen-snapshot-options=--trace-precompiler-to=$trace,'
            '--guard_single_target_calls,--lazy_dyn_module_tearoffs',
      ];
      final apk = ios
          ? await assembleIpa(
              run,
              sdk.host.flutterLauncher(managed),
              project,
              request,
              target,
              extra,
              inputs,
            )
          : await assembleAndroid(run, project, request, target, extra, inputs);
      phase = ios ? 'verify-ipa' : 'verify-${request.package.command}';
      final apkInfo = ios
          ? _bind(
              await verifyBuildIpa(
                commands,
                apk,
                project,
                baseline,
                managed,
                expectedHostTrust: hostTrust,
              ),
              request,
            )
          : await verifyPackage(apk, baseline, request, hostTrust);
      await _inspect(
        run,
        baseline,
        virtual,
        packages,
        trace: trace,
        compilerInterface: hostDump,
      );
      final kernel = await readObject(p.join(baseline, 'kernel_receipt.json'));
      // Preserve the actual host compiler's authoritative expanded interface.
      await File(hostDump).copy(p.join(baseline, 'compiler_interface.json'));
      // Patches read only package names from it; the virtual copy keeps
      // per-run work paths out of the archived baseline.
      await File(virtual.path).copy(p.join(baseline, 'package_config.json'));
      final receipt = <String, dynamic>{
        ...apkInfo,
        ...kernel,
        'schema': 1,
        'host_policy_sha256': request.hostPolicy.digest,
        'runtime_bootstrap': true,
        'module_identity': 1,
        'interface_sha256': await hashFile(iface),
        'fingerprint': identity,
        'public_key': request.publicKey,
        'package_inputs': sourceInputs,
        'pinned_packages': pins.pinned,
        'off_platform_packages': pins.offPlatform.toList()..sort(),
        'build_inputs': inputs.toJson(),
        ..._built,
        'build_host': {'os': sdk.host.os, 'arch': sdk.host.arch},
        'crlf_dart_sources': crlf,
      };
      await writeObject(p.join(baseline, 'build_receipt.json'), receipt);
      await workspace.verifyOriginals();
      final metadata = <String, dynamic>{
        'schema': 3,
        'host_policy_sha256': request.hostPolicy.digest,
        'flutter_version': sdk.version,
        'engine_commit': sdk.engine,
        'build_id': engine['build_id'],
        'runtime_bootstrap': true,
        'platform': {'path': _platformPath, 'sha256': await hashFile(platform)},
      };
      phase = 'archive';
      final archived = await baselines.save(
        baseline,
        metadata,
        flavor: request.flavor ?? 'default',
        versionCode: apkInfo['version_code'] as String,
        abi: request.hostPolicy.fields['abi']!,
      );
      require(
        archived['fingerprint'] == identity,
        'BASELINE_FINGERPRINT_MISMATCH',
        'Archived fingerprint changed.',
      );
      phase = 'publish-output';
      final report = <String, dynamic>{
        'status': 'build_archived',
        ...receipt,
        'baseline': archived,
        'device_verified': false,
      };
      await _writeOutput(
        request,
        apk,
        report,
        ios ? 'app-release.ipa' : 'app-release.${request.package.extension}',
      );
      await RunWork.finish(work);
      return {...report, 'output': p.absolute(request.output)};
    } catch (error) {
      await _recordFailure(work, phase, error);
      rethrow;
    }
  }

  static const _platformPath =
      'bin/cache/artifacts/engine/common/flutter_patched_sdk_product/platform_strong.dill';

  /// The entry [installRuntimePackage] generates; it starts the application.
  static const _hostEntry = 'package:dynamic_modules/host.dart';

  Future<void> _requireTools(StepRunner run) async {
    final usage = await run(sdk.dart, [tool, '--help']);
    require(
      [
        'inspect-build',
        'compile-baseline',
        'extract-surface',
        'merge-interface',
        '--out-details',
      ].every(usage.contains),
      'TOOLS_VERSION_UNSUPPORTED',
      'CI tools with build inspection are required.',
    );
  }

  Future<String> _packageName(String project) async =>
      (loadYaml(await File(p.join(project, 'pubspec.yaml')).readAsString())
              as Map)['name']
          as String;

  /// Resolves the copy [project]; returns its package configuration.
  Future<String> _pubGet(
    StepRunner run,
    BuildWorkspace workspace,
    String project,
  ) async {
    await run(sdk.host.flutterLauncher(managed), [
      '--suppress-analytics',
      'pub',
      'get',
      '--enforce-lockfile',
    ], cwd: project);
    return p.join(workspace.resolution, '.dart_tool/package_config.json');
  }

  /// The application must depend on a flutter_patcher that loads modules.
  Future<void> _requireRuntime(String packages) async {
    final config = await readObject(packages);
    final plugins = (config['packages'] as List).where(
      (r) => r['name'] == 'flutter_patcher',
    );
    require(
      plugins.length == 1,
      'BUILD_BOOTSTRAP_UNAVAILABLE',
      'The application must depend on flutter_patcher to build a bytecode release.',
    );
    final pluginRoot = File(packages).uri
        .resolve(plugins.single['rootUri'] as String)
        .toFilePath();
    require(
      await File(p.join(pluginRoot, 'lib/src/patch_bootstrap.dart')).exists(),
      'BUILD_BOOTSTRAP_UNAVAILABLE',
      'The flutter_patcher dependency has no PatchBootstrap; use a version with bytecode support.',
    );
  }

  /// Compiles the application with the platform linked in, for the tools to
  /// read what it uses; returns the kernel file.
  Future<String> _compileAnalysis(
    StepRunner run,
    String work,
    String project, {
    required String packages,
    required String platform,
    required BuildInputs inputs,
  }) async {
    final analysis = p.join(work, 'analysis.dill');
    final frontend = environment.sdkInput(
      sdk,
      managed,
      sdk.host.toolchain('frontend_server_aot.dart.snapshot'),
    );
    await run(sdk.dartAotRuntime, [
      frontend,
      '--sdk-root',
      '${p.dirname(platform)}/',
      '--target',
      'flutter',
      '--no-aot',
      '--no-tfa',
      '--link-platform',
      ...defineArgs(inputs.compileDefines),
      '--packages',
      packages,
      '--output-dill',
      analysis,
      _hostEntry,
    ], cwd: project);
    return analysis;
  }

  /// What the application uses of its packages and what the module protocol
  /// needs, as partial interfaces.
  Future<({String refs, String trimRefs, String protocol})> _extractSurface(
    StepRunner run,
    String work,
    String analysis,
    String package,
    PackagePins pins,
  ) async {
    // The patch runtime itself is no patch API.
    final whole = pins.pinned.keys.toSet().difference({
      ...pins.offPlatform,
      'flutter_patcher',
      'dynamic_modules',
    });
    final refs = p.join(work, 'referenced.yaml'),
        trimRefs = p.join(work, 'referenced-trim.yaml'),
        protocol = p.join(work, 'protocol.yaml');
    await run(sdk.dart, [
      tool,
      'extract-surface',
      '--dill',
      analysis,
      '--own',
      package,
      if (pins.free.isNotEmpty) ...[
        '--scan',
        (pins.free.toList()..sort()).join(','),
      ],
      '--pinned',
      (whole.toList()..sort()).join(','),
      '--out-iface',
      refs,
      '--out-trim-iface',
      trimRefs,
    ]);
    await run(sdk.dart, [
      tool,
      'gen-protocol-interface',
      '--dill',
      analysis,
      '--out',
      protocol,
    ]);
    return (refs: refs, trimRefs: trimRefs, protocol: protocol);
  }

  /// Writes the host interface [iface], and in [details] why each entry is
  /// in it.
  Future<void> _mergeInterface(
    StepRunner run,
    String work,
    String analysis,
    ({String refs, String trimRefs, String protocol}) surface, {
    required String platform,
    required String iface,
    required String details,
  }) async {
    final privates = p.join(work, 'platform-privates.yaml');
    await run(sdk.dart, [
      tool,
      'gen-platform-privates',
      '--platform',
      platform,
      '--out',
      privates,
    ]);
    await run(sdk.dart, [
      tool,
      'merge-interface',
      '--dill',
      analysis,
      '--iface',
      surface.refs,
      '--trim-iface',
      surface.trimRefs,
      '--protocol',
      surface.protocol,
      '--mode',
      'whole',
      '--platform-privates',
      privates,
      '--out-iface',
      iface,
      '--out-trim-iface',
      p.join(work, 'trim_interface.yaml'),
      '--out-details',
      details,
    ]);
  }

  /// Compiles the kernel patches are compiled against into [baseline].
  Future<void> _compileBaseline(
    StepRunner run,
    String project,
    String baseline, {
    required VirtualPackages virtual,
    required String platform,
    required String iface,
    required BuildInputs inputs,
  }) async {
    await run(sdk.dart, [
      tool,
      'compile-baseline',
      '--platform',
      platform,
      '--target',
      'flutter',
      '--no-aot',
      '--no-tfa',
      '--no-link-platform',
      ...defineArgs(inputs.compileDefines),
      ...virtual.compilerArgs,
      '--packages',
      virtual.packagesUri,
      '--dynamic-interface',
      iface,
      '--dump-detailed-dynamic-interface',
      p.join(baseline, 'compiler_interface.json'),
      '--output',
      p.join(baseline, 'app.dill'),
      _hostEntry,
    ], cwd: project);
  }

  /// Writes the kernel receipt and class records of [baseline]'s kernel; with
  /// the host build's [trace], what that build kept.
  Future<void> _inspect(
    StepRunner run,
    String baseline,
    VirtualPackages virtual,
    String packages, {
    String? trace,
    required String compilerInterface,
  }) async {
    await run(sdk.dart, [
      tool,
      'inspect-build',
      ...virtual.compilerArgs,
      '--dill',
      p.join(baseline, 'app.dill'),
      '--packages',
      packages,
      '--out',
      baseline,
      if (trace != null) ...['--trace', trace],
      '--compiler-interface',
      compilerInterface,
    ]);
  }

  /// SO host: the app built with the managed engine behind the generated
  /// entry that hands a patch's resources to the engine, its host policy
  /// packaged, archived as one release object. No kernel or interface.
  Future<Map<String, dynamic>> buildSo(BuildRequest request) async {
    await request.validate();
    final policy = request.hostPolicy;
    require(
      policy.fields['strategy'] == 'so',
      'BUILD_CONFIG_INVALID',
      'Host policy strategy is not so.',
    );
    _requireOutsideSdk(request.output);
    final work = await RunWork.create(p.join(cache, 'builds/run'));
    final workspace = BuildWorkspace(work);
    var phase = 'prepare';
    final run = runner(work, () => phase);
    try {
      final project = await workspace.copyPackage(
        request.project,
        application: true,
      );
      final crlf = await crlfDartSources(project);
      final inputs = await inputsOf(request, project);
      final package = await _packageName(project);
      phase = 'pub-get';
      final packages = await _pubGet(run, workspace, project);
      require(
        ((await readObject(packages))['packages'] as List).any(
          (r) => r['name'] == 'flutter_patcher',
        ),
        'BUILD_BOOTSTRAP_UNAVAILABLE',
        'The application must depend on flutter_patcher to build an SO release.',
      );
      final release = p.join(work, 'release');
      await Directory(release).create();
      final identity = soFingerprint(
        sdk.version,
        sdk.engine,
        engine['build_id'] as String,
        policy.digest,
      );
      // As for a bytecode host: package inputs include the runtime package,
      // read before the generated entry is written into it.
      await installRuntimePackage(
        packages,
        package,
        request.target.substring(4),
      );
      final sourceInputs = await packageInputs(packages, application: package);
      final hostTrust = await writeHostTrust(
        project,
        release,
        policy,
        identity,
        url: request.url,
      );
      final target = await writeBootstrapEntry(
        workspace.resolution,
        bootstrapSource(
          package,
          request.target.substring(4),
          identity,
          request.publicKey,
          modules: false,
        ),
      );
      phase = request.package.command;
      final apk = await assembleAndroid(
        run,
        project,
        request,
        target,
        const [],
        inputs,
      );
      phase = 'verify-${request.package.command}';
      final apkInfo = await verifyPackage(apk, release, request, hostTrust);
      final virtual = await VirtualPackages.write(packages, [
        p.absolute(work),
        p.absolute(cache),
      ]);
      await File(virtual.path).copy(p.join(release, 'package_config.json'));
      final receipt = <String, dynamic>{
        ...apkInfo,
        'public_key': request.publicKey,
        'package_inputs': sourceInputs,
        'build_inputs': inputs.toJson(),
        ..._built,
        'build_host': {'os': sdk.host.os, 'arch': sdk.host.arch},
        'crlf_dart_sources': crlf,
      };
      await workspace.verifyOriginals();
      phase = 'archive';
      final archived = await baselines.saveSo(
        release,
        receipt,
        policy,
        flutterVersion: sdk.version,
        engineCommit: sdk.engine,
        buildId: engine['build_id'] as String,
      );
      require(
        archived['fingerprint'] == identity,
        'BASELINE_FINGERPRINT_MISMATCH',
        'Archived fingerprint changed.',
      );
      phase = 'publish-output';
      final report = <String, dynamic>{
        'status': 'build_archived',
        'strategy': 'so',
        ...receipt,
        'fingerprint': identity,
        'baseline': archived,
        'device_verified': false,
      };
      await _writeOutput(
        request,
        apk,
        report,
        'app-release.${request.package.extension}',
      );
      await RunWork.finish(work);
      return {...report, 'output': p.absolute(request.output)};
    } catch (error) {
      await _recordFailure(work, phase, error);
      rethrow;
    }
  }

  void _requireOutsideSdk(String output) => require(
    !p.equals(p.absolute(output), p.absolute(sdk.root)) &&
        !p.isWithin(p.absolute(sdk.root), p.absolute(output)),
    'BUILD_CONFIG_INVALID',
    'Output cannot be inside the selected SDK.',
  );

  /// Runs one build step, logged under [work] as `<n>-<phase>.log`.
  StepRunner runner(String work, String Function() phase) {
    var index = 0;
    return (executable, args, {cwd, env}) async {
      // A real app's first Gradle or Xcode build (dependency downloads) can
      // take far longer than a cached one.
      final result = await commands.runResult(
        executable,
        args,
        cwd: cwd,
        extraEnvironment: env,
        timeout: const Duration(hours: 2),
        logPath: p.join(work, '${index++}-${phase()}.log'),
      );
      if (result.exitCode != 0) {
        final icons = dynamicIconFailure(
          '${result.stdout}\n${result.stderr}',
          evidence: work,
          project: cwd,
        );
        throw icons ?? stepFailure('BUILD_STEP_FAILED', phase(), result, work);
      }
      return result.stdout;
    };
  }

  /// Writes host_policy.json into [policyDir] and the packaged host trust
  /// into the build copy [project] (an APK asset, or an iOS Info.plist key);
  /// returns the trust text. [url], where the host downloads patches, sits
  /// beside the policy: it is not part of the policy or its fingerprint.
  Future<String> writeHostTrust(
    String project,
    String policyDir,
    HostPolicy policy,
    String identity, {
    String? url,
  }) async {
    await File(p.join(policyDir, 'host_policy.json'))
        .writeAsString(policy.canonical);
    final trust = jsonEncode({
      'policy': policy.canonical,
      'fingerprint': identity,
      'policy_sha256': policy.digest,
      'url': ?url,
    });
    if (platformOfAbi[policy.fields['abi']] == 'ios') {
      await embedIosHostTrust(commands, project, trust);
      return trust;
    }
    final asset = File(
      p.join(
        project,
        'android/app/src/main/assets/flutter_patcher/host-trust.json',
      ),
    );
    require(
      !await asset.exists(),
      'BUILD_CONFIG_INVALID',
      'Host trust asset is reserved for generated build inputs.',
    );
    await asset.parent.create(recursive: true);
    await asset.writeAsString(trust);
    return trust;
  }

  /// `flutter build apk` or `flutter build appbundle`, as [request] is
  /// packaged, with the managed engine mirror; returns the package path.
  Future<String> assembleAndroid(
    StepRunner run,
    String project,
    BuildRequest request,
    String target,
    List<String> extra,
    BuildInputs inputs,
  ) async {
    final gradle = p.join(cache, 'gradle');
    await Directory(gradle).create(recursive: true);
    await retireFlutterGradleCache(gradle);
    await installInitScript(gradle);
    final symbols = request.package == AndroidPackage.appbundle
        ? await writeEngineSymbols(
            engineJar!,
            p.join(gradle, 'flutter_patcher'),
          )
        : null;
    final mirror = p.join(
      cache,
      'mirrors',
      sdk.version,
      engine['build_id'] as String,
    );
    await run(
      sdk.host.flutterLauncher(managed),
      [
        '--suppress-analytics',
        'build',
        request.package.command,
        '--release',
        // Not --no-pub: only the pub step regenerates the native plugin
        // registrants for release, which leaves out dev_dependency plugins
        // (e.g. integration_test); a stale debug registrant references them
        // and the release compile fails. pub get --enforce-lockfile already
        // ran (and a bytecode host's addRuntimeDependency), so this check
        // resolves nothing.
        '--target-platform',
        'android-arm64',
        // Deferred components would split libapp.so; a host has one, as an
        // APK does.
        if (request.package == AndroidPackage.appbundle)
          '--no-deferred-components',
        '--target',
        target,
        if (request.flavor != null) ...['--flavor', request.flavor!],
        if (!inputs.recorded && request.versionCode != null) ...[
          '--build-number',
          request.versionCode!,
        ],
        ...await inputs.flutterOptions(project),
        ...extra,
      ],
      cwd: project,
      env: {
        ...inputs.flutterEnvironment,
        'FLUTTER_STORAGE_BASE_URL': Uri.directory(mirror).toString(),
        'GRADLE_USER_HOME': gradle,
        'FLUTTER_PATCHER_ENGINE_SYMBOLS': ?symbols,
      },
    );
    return request.package.output(project, request.flavor);
  }

  /// Verifies the package, extracts libapp.so into [dir] and binds it to
  /// the request.
  Future<Map<String, dynamic>> verifyPackage(
    String apk,
    String dir,
    BuildRequest request,
    String? hostTrust,
  ) async {
    return _bind(
      await verifyBuildPackage(
        apk,
        dir,
        aapt,
        commands,
        engine,
        expectedHostTrust: hostTrust,
      ),
      request,
    );
  }

  /// The built package must be exactly what the immutable host policy names.
  Map<String, dynamic> _bind(
    Map<String, dynamic> apkInfo,
    BuildRequest request,
  ) {
    final ios = request.platform == 'ios';
    final code = ios ? 'BUILD_IPA_INVALID' : 'BUILD_APK_INVALID';
    require(
      apkInfo['application_id'] ==
              request.hostPolicy.fields['application_id'] &&
          apkInfo['version_code'] == request.hostPolicy.fields['version_code'],
      code,
      'Actual ${ios ? 'app' : request.package.noun} differs from immutable '
      'host policy.',
    );
    if (request.versionCode != null) {
      require(
        apkInfo['version_code'] == request.versionCode,
        code,
        'Actual ${ios ? 'CFBundleVersion' : 'versionCode'} differs.',
      );
    }
    return apkInfo;
  }

  Future<void> _writeOutput(
    BuildRequest request,
    String apk,
    Map<String, dynamic> report,
    String name,
  ) async {
    final staging = temporaryName(p.absolute(request.output));
    await Directory(staging).create(recursive: true);
    await File(apk).copy(p.join(staging, name));
    await writeObject(p.join(staging, 'build.json'), report);
    require(
      !await Directory(request.output).exists(),
      'BUILD_CONFIG_INVALID',
      'Output appeared during build.',
    );
    await Directory(staging).renameRetry(p.absolute(request.output));
  }

  Future<void> _recordFailure(String work, String phase, Object error) =>
      writeObject(p.join(work, 'failure.json'), {
        'phase': phase,
        'error': error is Failure ? error.code : error.runtimeType.toString(),
        if (error is Failure) 'message': error.message,
      });
}

typedef StepRunner = Future<String> Function(
  String executable,
  List<String> args, {
  String? cwd,
  Map<String, String>? env,
});
