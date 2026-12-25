import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_patcher/src/cli/baseline/manifest.dart';
import 'package:flutter_patcher/src/cli/baseline/repository.dart';
import 'package:flutter_patcher/src/cli/baseline/store.dart';
import 'package:flutter_patcher/src/cli/build/host_policy.dart';
import 'package:flutter_patcher/src/cli/core.dart';
import 'package:flutter_patcher/src/cli/patch/pipeline.dart';
import 'package:flutter_patcher/src/cli/patch/resources.dart';
import 'package:flutter_patcher/src/cli/sdk/artifacts.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import 'baseline_test.dart' as base;

/// A package version: its pubspec body after `name` and `version`, and its
/// files.
class Package {
  const Package(this.name, this.version, this.files, [this.spec = '']);
  final String name, version, spec;
  final Map<String, String> files;
}

String _deps(List<String> names) =>
    'dependencies:\n${names.map((n) => '  $n: any\n').join()}';
String _plugin([List<String> dependencies = const ['flutter']]) =>
    '${_deps(dependencies)}flutter:\n  plugin:\n    platforms: {android: {}, ios: {}}\n';

const _podspec = 'ios/flutter_patcher.podspec';
const _kotlin = 'android/src/main/kotlin/Plugin.kt';

/// What a host was built from. `args`, `archive` and `posix` reach it through
/// flutter_patcher's command line only and `lints` through the application's
/// dev_dependencies; nothing of them, of `catalog` or of `sensors`' Dart code
/// is compiled into it.
final _released = [
  const Package('flutter', '0.0.0', {'lib/material.dart': 'class Widget {}'}),
  Package('flutter_patcher', '1.1.0', const {
    'lib/flutter_patcher.dart': "export 'src/api.dart';",
    'lib/src/api.dart': "import 'package:crypto/crypto.dart';\n// 1.1.0",
    'lib/src/patch_bootstrap.dart':
        "import 'package:flutter/material.dart';\nimport 'api.dart';",
    'lib/src/cli/cli.dart': "import 'package:args/args.dart';\nimport 'package:archive/archive.dart';",
    _kotlin: '// 1.1.0',
    _podspec: "s.version = '1.1.0'",
  }, _plugin(const ['flutter', 'crypto', 'args', 'archive'])),
  const Package('crypto', '3.0.6', {'lib/crypto.dart': '// 3.0.6'}),
  const Package('args', '2.6.0', {'lib/args.dart': '// 2.6.0'}),
  Package('archive', '4.0.0', const {
    'lib/archive.dart': "import 'package:posix/posix.dart';",
  }, _deps(const ['posix'])),
  const Package('posix', '6.0.0', {'lib/posix.dart': "import 'dart:ffi';"}),
  // Not flutter_patcher, though its name starts like it.
  Package('flutter_patcher_camera', '1.0.0', const {
    'lib/flutter_patcher_camera.dart': '// 1.0.0',
    _kotlin: '// 1.0.0',
  }, _plugin()),
  Package('sensors', '1.0.0', const {
    'lib/sensors.dart': '// 1.0.0',
    _kotlin: '// 1.0.0',
  }, _plugin()),
  const Package('native_db', '1.0.0', {
    'lib/native_db.dart': '// 1.0.0',
    'hook/build.dart': '// 1.0.0',
  }),
  const Package('greeter', '1.0.0', {
    'lib/greeter.dart': '// 1.0.0',
    'lib/extras.dart': '// extras 1.0.0',
  }),
  const Package('catalog', '1.0.0', {'lib/catalog.dart': '// 1.0.0'}),
  const Package('lints', '5.0.0', {'lib/lints.dart': '// 5.0.0'}),
];

/// As a 1.1.0 build computed it for [_released].
const _pinned = {
  'archive': {
    'reason': 'dependency',
    'via': ['flutter_patcher', 'archive'],
  },
  'args': {
    'reason': 'dependency',
    'via': ['flutter_patcher', 'args'],
  },
  'crypto': {
    'reason': 'dependency',
    'via': ['flutter_patcher', 'crypto'],
  },
  'flutter': {'reason': 'framework'},
  'flutter_patcher': {'reason': 'plugin'},
  'flutter_patcher_camera': {'reason': 'plugin'},
  'native_db': {'reason': 'build hook'},
  'posix': {'reason': 'ffi'},
  'sensors': {'reason': 'plugin'},
};

/// The package 1.1.0 generated for every host and hashed with its sources.
const _runtime = Package('dynamic_modules', '1.0.0', {
  'lib/dynamic_modules.dart':
      "import 'dart:_internal' as internal;\nimport 'dart:typed_data';\n"
      'Future<Object?> loadModule(Uint8List bytes) => internal.loadDynamicModule(bytes: bytes);\n',
  'lib/host.dart':
      "import 'package:app/main.dart' as app;\n"
      "import 'package:flutter_patcher/src/patch_bootstrap.dart';\n"
      "import 'dynamic_modules.dart';\n"
      "@pragma('vm:entry-point')\n"
      'Object retainRuntime() => [PatchBootstrap.run, loadModule];\n'
      'Future<void> main() { retainRuntime(); return Future<void>.sync(app.main); }\n',
}, 'environment:\n  sdk: ">=3.10.0 <4.0.0"\n');

const mainLibrary = 'package:app/main.dart';
const activity = 'android/app/src/main/kotlin/MainActivity.kt';
final _application = {
  'pubspec.yaml':
      'name: app\nversion: 1.0.0+1\n'
      '${_deps(['flutter', 'flutter_patcher', 'flutter_patcher_camera', 'sensors', 'native_db', 'greeter', 'catalog'])}'
      'dev_dependencies:\n  lints: any\n',
  'lib/main.dart':
      "import 'package:flutter/material.dart';\n"
      "import 'package:flutter_patcher/flutter_patcher.dart';\n"
      "import 'package:flutter_patcher_camera/flutter_patcher_camera.dart';\n"
      "import 'package:greeter/greeter.dart';\n"
      "const text = 'release';\n",
  // No library imports it: 1.1.0 records it, and it is in no host.
  'lib/idle.dart': '// idle',
  activity: '// release',
  'ios/Runner/AppDelegate.swift': '// release',
};

const _engineBytes = [1, 2, 3];
const _platform =
    'bin/cache/artifacts/engine/common/flutter_patched_sdk_product/platform_strong.dill';

String _hash(List<int> bytes) => sha256.convert(bytes).toString();
String _hashText(String text) => _hash(utf8.encode(text));

/// A host archived with the records an earlier flutter_patcher wrote, and
/// the project it was built from, which a test then changes and patches.
///
/// The records are written out here rather than by today's `build`: they must
/// stay what shipped hosts have. Only the Flutter SDK and the compile tools
/// are stand-ins ([_Tools]).
class OldHost {
  OldHost._(this._root, this.strategy, this.platform);
  final String _root, strategy, platform;
  final Map<String, String> _resolved = {};
  final Map<String, String> _hostLibraries = {};
  late final BaselineRepository _repository;
  int _written = 0, _runs = 0;

  String get project => p.join(_root, 'app');
  String get _abi => platform == 'ios' ? 'ios-arm64' : 'arm64-v8a';

  /// The host [record] built. [lacking] are package_inputs rows and receipt
  /// or application fields its records do not have.
  static Future<OldHost> build({
    String record = '1.1.0',
    String strategy = 'bytecode',
    String platform = 'android',
    Set<String> lacking = const {},
  }) async {
    final root = await Directory.systemTemp.createTemp('old-host-');
    addTearDown(() => root.delete(recursive: true));
    final host = OldHost._(root.path, strategy, platform);
    for (final entry in {
      'sdk/bin/internal/engine.version': 'a' * 40,
      'sdk/$_platform': 'platform',
      'sdk/bin/cache/flutter.version.json': jsonEncode({
        'frameworkVersion': '3.47.2',
        'channel': 'stable',
        'repositoryUrl': 'https://github.com/flutter/flutter.git',
        'frameworkRevision': 'b' * 40,
        'engineRevision': 'a' * 40,
        'dartSdkVersion': '3.13.2',
      }),
    }.entries) {
      await _write(p.join(root.path, entry.key), entry.value);
    }
    await host.restore();
    await host._archive(record, lacking);
    return host;
  }

  static Future<void> _write(String path, String text) async {
    await File(path).parent.create(recursive: true);
    await File(path).writeAsString(text);
  }

  /// Puts the project and its packages back as they were released.
  Future<void> restore() async {
    final app = Directory(project);
    if (await app.exists()) await app.delete(recursive: true);
    for (final e in _application.entries) {
      await edit(e.key, e.value);
    }
    _resolved.clear();
    for (final package in _released) {
      await resolve(package);
    }
  }

  /// Pub resolves [package] from now on, in place of any other version.
  Future<void> resolve(Package package) async {
    final dir = p.join(
      _root,
      'pub-cache/hosted/${package.name}-${package.version}-${_written++}',
    );
    await _write(
      p.join(dir, 'pubspec.yaml'),
      'name: ${package.name}\nversion: ${package.version}\n${package.spec}',
    );
    for (final file in package.files.entries) {
      await _write(p.join(dir, file.key), file.value);
    }
    _resolved[package.name] = dir;
  }

  /// Pub resolves [name] no more.
  void drop(String name) => _resolved.remove(name);

  /// As the release had [name], but for [files] and its [version].
  Future<void> change(
    String name, {
    String? version,
    Map<String, String> files = const {},
  }) {
    final old = _released.singleWhere((package) => package.name == name);
    return resolve(
      Package(name, version ?? old.version, {...old.files, ...files}, old.spec),
    );
  }

  /// Upgrades flutter_patcher and nothing else: every kind of its files, its
  /// pubspec and version change.
  Future<void> upgradePatcher({
    List<String> dependencies = const ['flutter', 'crypto', 'args', 'archive'],
  }) => resolve(
    Package('flutter_patcher', '1.2.0', {
      'lib/flutter_patcher.dart':
          "export 'src/api.dart';\nexport 'src/added.dart';",
      'lib/src/api.dart': "import 'package:crypto/crypto.dart';\n// 1.2.0",
      'lib/src/added.dart': '// 1.2.0',
      'lib/src/patch_bootstrap.dart': "import 'package:flutter/material.dart';\nimport 'api.dart';\n// 1.2.0",
      'lib/src/cli/cli.dart': dependencies
          .map((name) => "import 'package:$name/$name.dart';\n")
          .join(),
      _kotlin: '// 1.2.0',
      'android/src/main/kotlin/Added.kt': '// 1.2.0',
      _podspec: "s.version = '1.2.0'",
    }, '${_plugin(dependencies)}topics: [ota]\n'),
  );

  Future<void> edit(String file, String text) =>
      _write(p.join(project, file), text);

  /// The application's pubspec names [name] as a dependency too.
  Future<void> addDependency(String name) => edit(
    'pubspec.yaml',
    _application['pubspec.yaml']!.replaceFirst(
      'dependencies:\n',
      'dependencies:\n  $name: any\n',
    ),
  );

  /// Changes the application's own code, importing [directives] too.
  Future<void> editText([String directives = '']) => edit(
    'lib/main.dart',
    '$directives\n${_application['lib/main.dart']!.replaceFirst('release', 'patch')}',
  );

  // The records of release 1.1.0, and of 1.1.4 where they differ.
  Map<String, Object?> _packageInputs(Set<String> lacking) {
    final dirs = {..._resolved, 'app': project, 'dynamic_modules': _runtimeDir};
    return {
      for (final e in dirs.entries)
        if (!lacking.contains(e.key))
          e.key: _packageRow(e.key, e.value, lacking),
    };
  }

  String get _runtimeDir => p.join(_root, 'runtime');

  Map<String, Object?> _packageRow(
    String name,
    String dir,
    Set<String> lacking,
  ) {
    final yaml =
        loadYaml(File(p.join(dir, 'pubspec.yaml')).readAsStringSync()) as Map;
    final flutter = yaml['flutter'];
    final native = flutter is Map && flutter['plugin'] != null;
    Map<String, String> hashes(String top, String from) => {
      if (Directory(p.join(dir, top)).existsSync())
        for (final path in [
          for (final f in Directory(
            p.join(dir, top),
          ).listSync(recursive: true).whereType<File>())
            f.path,
        ]..sort())
          p.relative(path, from: p.join(dir, from)).replaceAll(r'\', '/'):
              _hash(File(path).readAsBytesSync()),
    };
    return {
      'pubspec_sha256': _hashText(jsonEncode(yaml)),
      'version': '${yaml['version']}',
      'native': native,
      'native_files': {
        if (native || name == 'app') ...{
          ...hashes('android', ''),
          ...hashes('ios', ''),
        },
        ...hashes('hook', ''),
      },
      if (name == 'app' && !lacking.contains('dart_files'))
        'dart_files': hashes('lib', 'lib'),
    };
  }

  Future<void> _archive(String record, Set<String> lacking) async {
    final input = p.join(_root, 'build');
    await base.buildFixture(input);
    for (final e in {
      ..._runtime.files,
      'pubspec.yaml': 'name: dynamic_modules\nversion: 1.0.0\n${_runtime.spec}',
    }.entries) {
      await _write(p.join(_runtimeDir, e.key), e.value);
    }
    final config = p.join(input, 'package_config.json');
    await _writeConfig(config, project, runtime: _runtimeDir);
    final program = await _Program.read(config);
    for (final library in program.reach(const [
      'package:dynamic_modules/host.dart',
    ])) {
      _hostLibraries[library] = _hash(program.bytes(library)!);
    }
    await writeObject(p.join(input, 'source_hashes.json'), {
      'schema': 1,
      'files': _hostLibraries,
    });
    await File(p.join(input, 'libapp.so')).writeAsBytes(program.libapp());

    final policy = HostPolicy({
      'schema': '2',
      'application_id': 'com.example.app',
      'version_code': '1',
      'channel': 'production',
      'flavor': 'default',
      'abi': _abi,
      'strategy': strategy,
      'fptc_key': base.testPublicKey,
    });
    await File(p.join(input, 'host_policy.json'))
        .writeAsString(policy.canonical);
    final metadata = {
      ...base.metadata(),
      'schema': 3,
      'host_policy_sha256': policy.digest,
      'platform': {'path': _platform, 'sha256': _hashText('platform')},
    };
    final receipt = <String, dynamic>{
      'version_code': '1',
      'public_key': base.testPublicKey,
      'host_policy_sha256': policy.digest,
      'module_identity': 1,
      'fingerprint': fingerprint(
        await hashFile(p.join(input, 'app.dill')),
        metadata['engine_commit'] as String,
        await hashFile(p.join(input, 'dynamic_interface.yaml')),
        metadata['flutter_version'] as String,
        hostPolicyHash: policy.digest,
      ),
      'package_inputs': _packageInputs(lacking),
      if (!lacking.contains('pinned_packages')) 'pinned_packages': _pinned,
      'resources': resourceReceipt(
        Archive()
          ..addFile(_assetManifest('assets/flutter_assets/'))
          ..addFile(_fontManifest('assets/flutter_assets/')),
      ),
      'artifacts': {
        for (final kind in ['engine', 'tools'])
          kind: {'tag': '$kind-3.47.2-00000000', 'manifest_sha256': 'f' * 64},
      },
      'engine_capabilities': ['asset_overlay', 'isolate_entry'],
      if (record != '1.1.0') ...{
        'off_platform_packages': <String>[],
        'build_inputs': {
          'schema': 1,
          'target': 'lib/main.dart',
          'dart_defines': <String, String>{},
          'builtin_defines': {
            'FLUTTER_BUILD_NAME': '1.0.0',
            'FLUTTER_BUILD_NUMBER': '1',
            'FLUTTER_VERSION': '3.47.2',
            'FLUTTER_CHANNEL': 'stable',
            'FLUTTER_GIT_URL': 'https://github.com/flutter/flutter.git',
            'FLUTTER_FRAMEWORK_REVISION': 'b' * 10,
            'FLUTTER_ENGINE_REVISION': 'a' * 10,
            'FLUTTER_DART_VERSION': '3.13.2',
          },
          'flutter_args': <String>[],
        },
      },
    };
    await Directory(p.join(_root, 'store')).create();
    _repository = BaselineRepository(
      p.join(_root, 'cache/baselines'),
      FileBaselineStore(p.join(_root, 'store')),
    );
    if (strategy == 'so') {
      await _repository.saveSo(
        input,
        {
          ...receipt,
          'application_id': 'com.example.app',
          'libapp_sha256': await hashFile(p.join(input, 'libapp.so')),
          'apk_sha256': 'e' * 64,
          'build_host': {'os': 'linux', 'arch': 'x64'},
          'crlf_dart_sources': <String>[],
        },
        policy,
        flutterVersion: metadata['flutter_version'] as String,
        engineCommit: metadata['engine_commit'] as String,
        buildId: metadata['build_id'] as String,
      );
      return;
    }
    await base.writeReceipt(input, versionCode: '1', overrides: receipt);
    await _repository.save(
      input,
      metadata,
      flavor: 'default',
      versionCode: '1',
      abi: _abi,
    );
  }

  Future<void> _writeConfig(String path, String app, {String? runtime}) =>
      writeObject(path, {
        'configVersion': 2,
        'packages': [
          for (final e in {
            ..._resolved,
            'app': app,
            'dynamic_modules': ?runtime,
          }.entries)
            {
              'name': e.key,
              'rootUri': Directory(e.value).uri.toString(),
              'packageUri': 'lib/',
            },
        ],
      });

  /// Runs the patch pipeline on the project as it is now, with tools that do
  /// or do not list source_positions, and returns its report.
  Future<Map<String, Object?>> patch({
    bool sourcePositions = false,
    bool toolsHavePositions = true,
  }) async {
    final sdk = SdkIdentity(
      p.join(_root, 'sdk'),
      '3.47.2',
      'a' * 40,
      '3.13.2',
      'b' * 40,
    );
    final cache = p.join(_root, 'cache');
    final tools = _Tools(cache, this, positions: toolsHavePositions);
    final report =
        await PatchPipeline(
          tools,
          sdk,
          sdk.root,
          'tools.dill',
          cache,
          _repository,
          engine: {
            'build_id': base.metadata()['build_id'],
            'files': [
              {
                'role': 'engine',
                'contents': [
                  {'size': _engineBytes.length, 'sha256': _hash(_engineBytes)},
                ],
              },
            ],
          },
        ).patch(
          PatchRequest(
            project: project,
            output: p.join(_root, 'out-${_runs++}'),
            moduleId: 7,
            minBuild: 1,
            platform: platform,
            sourcePositions: sourcePositions,
          ),
          await _repository.resolve(
            'default',
            '1',
            abi: _abi,
            sdkRoot: sdk.root,
          ),
          seal: (dir, report) async => const {},
        );
    // No patch may ship code written for a library the host has otherwise:
    // the difference would show only on devices.
    expect(tools.stale, isEmpty, reason: 'the host has these otherwise');
    return report;
  }
}

ArchiveFile _assetManifest(String prefix) {
  final bytes = AssetCodec.encode(const {});
  return ArchiveFile('${prefix}AssetManifest.bin', bytes.length, bytes);
}

ArchiveFile _fontManifest(String prefix) =>
    ArchiveFile('${prefix}FontManifest.json', 2, utf8.encode('[]'));

/// The libraries of a package config, and what they import.
class _Program {
  _Program(this._roots);
  final Map<String, String> _roots;

  static Future<_Program> read(String config) async => _Program({
    for (final row in (await readObject(config))['packages'] as List)
      row['name'] as String: p.join(
        Uri.parse(row['rootUri'] as String).toFilePath(),
        'lib',
      ),
  });

  List<int>? bytes(String library) {
    final parts = Uri.parse(library).pathSegments;
    final root = _roots[parts.first];
    final file = root == null
        ? null
        : File(p.joinAll([root, ...parts.skip(1)]));
    return file != null && file.existsSync() ? file.readAsBytesSync() : null;
  }

  static final _directive = RegExp(
    r'^\s*(?:import|export)\s([^;]*);',
    multiLine: true,
  );
  static final _uri = RegExp('[\'"]([^\'"]+)[\'"]');

  /// The package: libraries reached from [entries], through those [into]
  /// accepts.
  Set<String> reach(
    Iterable<String> entries, [
    bool Function(String library)? into,
  ]) {
    final found = <String>{...entries}, queue = [...entries];
    while (queue.isNotEmpty) {
      final library = queue.removeLast();
      if (into != null && !into(library)) continue;
      final source = bytes(library);
      if (source == null) continue;
      for (final directive in _directive.allMatches(utf8.decode(source))) {
        for (final uri in _uri.allMatches(directive.group(1)!)) {
          final to = Uri.parse(library).resolve(uri.group(1)!).toString();
          if (to.startsWith('package:') && found.add(to)) queue.add(to);
        }
      }
    }
    return found;
  }

  /// An SO host's code: every library its entry reaches.
  List<int> libapp() => [
    for (final library in reach([
      'package:flutter_patcher/src/patch_bootstrap.dart',
      mainLibrary,
    ]).toList()..sort())
      ...utf8.encode('$library ${_hash(bytes(library) ?? const [])}\n'),
  ];
}

/// Stands in for Flutter, aapt and the compile tools. As the real tools do,
/// a module also carries each library it reaches that the host lacks, and is
/// linked against the host for the rest.
class _Tools extends Commands {
  _Tools(super.cache, this.host, {required this.positions});
  final OldHost host;
  final bool positions;

  /// Libraries a module uses of the host that differ from the host's.
  final Set<String> stale = {};

  @override
  Future<CommandResult> runResult(
    String executable,
    List<String> args, {
    String? cwd,
    List<int>? inputBytes,
    String code = 'TOOL_FAILED',
    Duration timeout = const Duration(minutes: 15),
    Map<String, String>? extraEnvironment,
    String? logPath,
  }) async {
    String after(String option) => args[args.indexOf(option) + 1];
    final String output;
    if (args.contains('--help')) {
      output =
          'compile-patch --request <json>   (optional filesystem_scheme'
          '${positions ? ', source_positions' : ''})\n';
    } else if (args.contains('compile-patch')) {
      output = jsonEncode(await _compile(await readObject(after('--request'))));
    } else if (args.contains('get')) {
      output = '';
      await host._writeConfig(
        p.join(cwd!, '.dart_tool/package_config.json'),
        cwd,
      );
    } else if (args.contains('bundle')) {
      output = '';
      // flutter build compiles the whole app: the module is ready first.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await _bundle(after('--asset-dir'));
    } else if (args.contains('apk')) {
      output = '';
      await _apk(cwd!);
    } else if (args.contains('config')) {
      final android = p.join(host._root, 'android-sdk');
      for (final name in ['aapt', 'aapt.exe']) {
        await OldHost._write(p.join(android, 'build-tools/36.0.0', name), '');
      }
      output = jsonEncode({'android-sdk': android});
    } else if (args.contains('badging')) {
      output = "package: name='com.example.app' versionCode='1'";
    } else {
      fail('Unexpected command: $executable ${args.join(' ')}');
    }
    return CommandResult(0, output, '');
  }

  Future<Map<String, Object?>> _compile(Map<String, dynamic> request) async {
    final config = p.join(host._root, 'compile.json');
    await host._writeConfig(config, host.project);
    final program = await _Program.read(config);
    final own = (request['original_own'] as List).cast<String>();
    bool carried(String library) =>
        own.contains(Uri.parse(library).pathSegments.first) ||
        !host._hostLibraries.containsKey(library);
    for (final library in program.reach(const [mainLibrary], carried)) {
      if (!carried(library) &&
          !library.startsWith('package:flutter_patcher/') &&
          host._hostLibraries[library] !=
              _hash(program.bytes(library) ?? const [])) {
        stale.add(library);
      }
    }
    final broken = utf8
        .decode(program.bytes(mainLibrary)!)
        .contains('notInThisHost');
    await File(request['out'] as String).writeAsString('module');
    return {
      'status': broken ? 'compile_failed' : 'compiled',
      'checks': <String, Object>{},
      'fonts': <Object>[],
      'dynamic_fonts': <Object>[],
    };
  }

  Future<void> _bundle(String dir) async {
    await Directory(dir).create(recursive: true);
    for (final file in [_assetManifest(''), _fontManifest('')]) {
      await File(p.join(dir, file.name)).writeAsBytes(file.content);
    }
  }

  Future<void> _apk(String project) async {
    final program = await _Program.read(
      p.join(project, '.dart_tool/package_config.json'),
    );
    final trust = await File(
      p.join(
        project,
        'android/app/src/main/assets/flutter_patcher/host-trust.json',
      ),
    ).readAsBytes();
    final code = program.libapp();
    final apk = Archive()
      ..addFile(_assetManifest('assets/flutter_assets/'))
      ..addFile(_fontManifest('assets/flutter_assets/'))
      ..addFile(
        ArchiveFile(
          'assets/flutter_patcher/host-trust.json',
          trust.length,
          trust,
        ),
      )
      ..addFile(
        ArchiveFile(
          'lib/arm64-v8a/libflutter.so',
          _engineBytes.length,
          _engineBytes,
        ),
      )
      ..addFile(ArchiveFile('lib/arm64-v8a/libapp.so', code.length, code));
    final output = File(
      p.join(project, 'build/app/outputs/flutter-apk/app-release.apk'),
    );
    await output.parent.create(recursive: true);
    await output.writeAsBytes(ZipEncoder().encode(apk));
  }
}
