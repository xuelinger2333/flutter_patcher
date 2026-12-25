import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import 'core.dart';
import 'sdk/artifacts.dart';
import 'sdk/host.dart';
import 'sdk/environment.dart';
import 'baseline/repository.dart';
import 'baseline/split.dart';
import 'baseline/store.dart';
import 'keys/keyring.dart';
import 'project.dart';

/// `doctor`: checks this machine can build and patch, and what the options
/// name. The first failed check ends the run; the report lists every check.
Future<int> doctorCommand(ArgResults args) => _Doctor(args).run();

/// One run: the report so far and what earlier checks made for later ones.
class _Doctor {
  _Doctor(this.args) : downloads = Downloads(offline: args['offline'] as bool);

  final ArgResults args;
  final Downloads downloads;
  final checks = <Map<String, dynamic>>[];
  late final report = <String, dynamic>{
    'command': 'doctor',
    'scope': 'toolchain',
    'checks': checks,
  };
  var current = 'configuration';

  late final HostIdentity host;
  late final String cache;
  late final Commands commands;
  late final ArtifactStore store;
  late final EnvironmentBuilder environment;
  late final SdkIdentity sdk;
  late final Map<String, dynamic> engine;
  late final String managed;
  RandomAccessFile? lock;

  Future<void> check(
    String id,
    Future<void> Function() action,
    String message,
  ) async {
    current = id;
    await action();
    checks.add({'id': id, 'status': 'passed', 'message': message});
  }

  void pending(String id, String message) =>
      checks.add({'id': id, 'status': 'not_run', 'message': message});

  Future<int> run() async {
    final watch = Stopwatch()..start();
    var success = false;
    try {
      await _host();
      await _toolchain();
      // build ios needs these; patch ios runs on every host without them.
      if (host.os == 'macos') await _iosToolchain();
      await _projectKeys();
      await _baselines();
      await _package();
      pending(
        'device',
        'Device execution and the update flow are not checked by doctor.',
      );
      success = true;
    } on Failure catch (error) {
      checks.add({
        'id': current,
        'status': 'failed',
        'code': error.code,
        'message': error.message,
      });
      stderr.writeln(error);
    } catch (error) {
      checks.add({
        'id': current,
        'status': 'failed',
        'code': 'DOCTOR_FAILED',
        'message': '$error',
      });
      stderr.writeln('DOCTOR_FAILED: $error');
    } finally {
      await lock?.close();
    }
    report.addAll({
      'status': success ? 'toolchain_ready' : 'failed',
      'all_checks_complete': false,
      'network_requests': downloads.requests,
      'elapsed_ms': watch.elapsedMilliseconds,
    });
    if (args['json'] == true) {
      stdout.writeln(jsonEncode(report));
    } else {
      for (final item in checks) {
        stdout.writeln('[${item['status']}] ${item['id']}: ${item['message']}');
      }
      stdout.writeln(
        success
            ? 'Toolchain ready. Project/device checks above may remain unverified.'
            : 'Doctor failed.',
      );
    }
    return success ? 0 : 1;
  }

  /// The build host and the managed cache, which it locks.
  Future<void> _host() async {
    host = requireSupportedHost();
    cache = managedCache(args['cache-dir'] as String?);
    await rejectLinks(cache);
    commands = Commands(cache);
    await check('host', () async {
      report['host'] = {'os': host.os, 'arch': host.arch};
    }, 'Build host ${host.key}');
    await check('cache_path', () async {
      // Build passes cache paths inside comma-separated compiler options, and
      // deep Gradle trees under a long cache root overrun MAX_PATH on Windows.
      require(
        !cache.contains(',') && !cache.contains('\n'),
        'CONFIG_INVALID',
        'Cache path cannot contain commas or newlines; select --cache-dir.',
      );
      require(
        !host.isWindows || cache.length <= 80,
        'CONFIG_INVALID',
        'Cache path is ${cache.length} characters, above the 80 Windows path limits allow; select a shorter --cache-dir under the project\'s .dart_tool/flutter_patcher.',
      );
    }, 'Cache path usable');

    await Directory(cache).create(recursive: true);
    await rejectLinks(p.join(cache, 'doctor.lock'));
    lock = await File(p.join(cache, 'doctor.lock')).open(mode: FileMode.append);
    await lock!.lock(FileLock.blockingExclusive);
  }

  /// The selected Flutter SDK, its engine and tools, and the managed SDK.
  Future<void> _toolchain() async {
    final base = Uri.parse(args['artifacts-url'] as String);
    final index = Uri.parse(args['index-url'] as String);
    Downloads.validateUri(base);
    Downloads.validateUri(index);
    store = ArtifactStore(cache, base, index, downloads);
    await check('flutter_sdk', () async {
      final selected = await Directory(
        findFlutter(args['flutter-sdk'] as String?),
      ).resolveSymbolicLinks();
      sdk = await identify(selected, commands);
      require(
        selected != p.join(cache, 'flutter', sdk.version),
        'CONFIG_INVALID',
        'Select your stock SDK, not the managed SDK that doctor modifies.',
      );
      report['sdk'] = {...sdk.toJson(), 'path': selected};
    }, 'Selected SDK identity verified');
    await check(
      'supported_version',
      () => store.selectCurrent(sdk.version),
      'Flutter version is supported',
    );
    late Map<String, dynamic> toolsManifest;
    await check('engine_artifacts', () async {
      engine = await store.obtain('engine', sdk);
    }, 'Engine, gen_snapshot and embedding size/hash/format verified');
    await check('tools_artifacts', () async {
      toolsManifest = await store.obtain('tools', sdk);
    }, 'Unified dill size/hash/format and Dart version verified');
    report['engine_build_id'] = engine['build_id'];
    report['tools_builder_commit'] = toolsManifest['builder_repo_commit'];
    environment = EnvironmentBuilder(
      cache,
      commands,
      offline: downloads.offline,
    );
    await check('parallel_sdk', () async {
      managed = await environment.prepare(sdk, store, android: engine);
    }, 'Managed SDK and local Maven mirror prepared');
    report['managed_sdk'] = managed;
    report['maven_mirror'] = p.join(
      cache,
      'mirrors',
      sdk.version,
      engine['build_id'] as String,
    );
    final tool = store.file(
      sdk,
      'tools',
      'flutter_patcher_tools-${sdk.version}.dill',
    );
    await check('tool_smoke', () async {
      final usage = await commands.run(sdk.dart, [tool, '--help']);
      final bytecode = await commands.run(sdk.dart, [
        tool,
        'bytecode',
        '--help',
      ]);
      require(
        usage.contains('gen-protocol-interface') &&
            usage.contains('gen-platform-privates') &&
            bytecode.contains('--[no-]tfa') &&
            bytecode.contains('--[no-]aot-only'),
        'TOOLS_ARTIFACT_MISSING',
        'Required tool subcommands/compiler flags are missing.',
      );
    }, 'Downloaded tool and bytecode help run without source packages');
    await check(
      'engine_pair',
      () => environment.pairSmoke(sdk, managed),
      'Downloaded gen_snapshot compiled a minimal arm64 AOT ELF',
    );
  }

  /// The iOS engine, Xcode and what signing needs.
  Future<void> _iosToolchain() async {
    late Map<String, dynamic> iosEngine;
    await check('ios_engine_artifacts', () async {
      iosEngine = await store.obtain('engine-ios', sdk);
    }, 'iOS framework and gen_snapshot size/hash/format verified');
    report['ios_engine_build_id'] = iosEngine['build_id'];
    await check(
      'ios_sdk',
      () => environment.prepare(sdk, store, ios: iosEngine),
      'Managed SDK carries the patched iOS engine',
    );
    await check('xcode', () async {
      final version = await commands.runResult('xcodebuild', [
        '-version',
      ], code: 'XCODE_MISSING');
      require(
        version.exitCode == 0,
        'XCODE_MISSING',
        'Install Xcode and select it with xcode-select or DEVELOPER_DIR.',
      );
      final iphoneos = await commands.runResult('xcrun', [
        '--sdk',
        'iphoneos',
        '--show-sdk-path',
      ], code: 'XCODE_MISSING');
      require(
        iphoneos.exitCode == 0,
        'XCODE_MISSING',
        'Xcode has no iOS platform; install it under Xcode > Settings > Components.',
      );
      report['xcode'] = version.stdout.trim().split('\n').first;
    }, 'Xcode with the iOS SDK selected');
    // Missing optional tools are warnings: SwiftPM can replace CocoaPods,
    // and signing may come from a CI keychain unlocked at build time.
    Future<void> advise(
      String id,
      String executable,
      List<String> arguments,
      String? Function(String out) passed,
      String warning,
    ) async {
      String? message;
      try {
        final result = await commands.runResult(executable, arguments);
        if (result.exitCode == 0) message = passed(result.stdout.trim());
      } on Failure {
        // Not installed.
      }
      checks.add({
        'id': id,
        'status': message == null ? 'warning' : 'passed',
        'message': message ?? warning,
      });
    }

    await advise(
      'cocoapods',
      'pod',
      ['--version'],
      (out) => 'CocoaPods $out',
      'CocoaPods not found; Flutter needs it unless Swift Package Manager is enabled.',
    );
    await advise(
      'signing_identity',
      'security',
      ['find-identity', '-v', '-p', 'codesigning'],
      (out) => out.contains(' 0 valid identities found')
          ? null
          : 'Code signing identity available',
      'No code signing identity in the keychain; build ios needs one for its export method.',
    );
    final project = args['project'] as String?;
    if (project != null) {
      await check('bundle_version', () async {
        final plist = p.join(project, 'ios/Runner/Info.plist');
        final value = await commands.runResult('plutil', [
          '-extract',
          'CFBundleVersion',
          'raw',
          '-o',
          '-',
          plist,
        ], code: 'BUILD_CONFIG_INVALID');
        final version = value.stdout.trim();
        require(
          value.exitCode == 0 &&
              (version == r'$(FLUTTER_BUILD_NUMBER)' ||
                  RegExp(r'^[1-9][0-9]*$').hasMatch(version)),
          'BUILD_CONFIG_INVALID',
          'ios/Runner/Info.plist CFBundleVersion must be \$(FLUTTER_BUILD_NUMBER) or a positive integer; it is the host policy version_code.',
        );
      }, 'CFBundleVersion is the integer build number');
    }
  }

  Future<void> _projectKeys() async {
    final project = args['project'] as String?;
    final config = project == null
        ? null
        : await ProjectConfig.load(p.absolute(project));
    final patchKey = config?.patchKey;
    if (patchKey == null) {
      pending(
        'project_keys',
        project == null
            ? 'No project supplied; its keys are not checked.'
            : 'The project names no patch key; run init to create one.',
      );
    } else {
      await check('project_keys', () async {
        report['keys'] = {
          'patch': await Keyring(
            patchKey,
            command: config!.signingCommand,
          ).describe(),
        };
      }, 'Patch key configured; keys says where its private key comes from');
    }
  }

  /// The baseline store, an extracted baseline, and one release in the store.
  Future<void> _baselines() async {
    final uri = args['baseline-store'] as String?;
    if (uri == null) {
      pending('baseline_store', 'No baseline store supplied.');
    } else {
      await check(
        'baseline_store',
        () => BaselineStore.open(
          Uri.parse(uri),
          commands,
          offline: downloads.offline,
        ).probe(),
        'Configured baseline store is reachable; write authorization is checked during save',
      );
    }
    final baseline = args['baseline'] as String?;
    if (baseline == null) {
      pending('baseline_files', 'No extracted baseline supplied.');
    } else {
      await check(
        'baseline_files',
        () async {
          final m = await verifyBaselineDir(baseline, sdkRoot: sdk.root);
          // A release object names its compile identity; a compile object has
          // no build_id, which belongs to the release.
          final identity = m['kind'] == 'release' ? m['compile'] as Map : m;
          require(
            identity['runtime_bootstrap'] != false,
            'BASELINE_NOT_RELEASE',
            'Pipeline validation baseline is not a runtime-enabled release.',
          );
          require(
            identity['flutter_version'] == sdk.version &&
                identity['engine_commit'] == sdk.engine &&
                (m['kind'] == 'compile' || m['build_id'] == engine['build_id']),
            'BASELINE_FINGERPRINT_MISMATCH',
            'Baseline differs from selected Flutter/engine build.',
          );
        },
        'Baseline manifest, files, interface detail, fingerprint and SDK/engine binding verified',
      );
    }
    final versionCode = args['version-code'] as String?,
        flavor = args['flavor'] as String?;
    if (versionCode == null || flavor == null || uri == null) {
      pending(
        'release_baseline',
        'Supply baseline store, --version-code and --flavor to verify release binding.',
      );
    } else {
      await check(
        'release_baseline',
        () async {
          require(
            RegExp(r'^\d+$').hasMatch(versionCode) &&
                RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(flavor),
            'CONFIG_INVALID',
            'Invalid versionCode/flavor.',
          );
          final repository = BaselineRepository(
            p.join(cache, 'baselines'),
            BaselineStore.open(
              Uri.parse(uri),
              commands,
              offline: downloads.offline,
            ),
          );
          final data = await repository.verifyRelease(
            flavor,
            versionCode,
            sdkRoot: sdk.root,
          );
          require(
            data['flutter_version'] == sdk.version &&
                data['engine_commit'] == sdk.engine &&
                data['build_id'] == engine['build_id'],
            'BASELINE_FINGERPRINT_MISMATCH',
            'Release baseline differs from selected engine build.',
          );
        },
        'Release baseline is bound to a verified baseline and selected engine build',
      );
    }
  }

  Future<void> _package() async {
    final apk = args['apk'] as String?;
    if (apk == null) {
      pending(
        'apk_engine',
        'No APK or app bundle supplied; pass --apk to check the engine inside a '
            'build.',
      );
    } else {
      await check(
        'apk_engine',
        () => verifyAndroidEngine(apk, engine),
        'The APK or app bundle arm64 engine hash matches the selected engine '
            'manifest',
      );
    }
  }
}
