import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../core.dart';
import 'android.dart';
import 'artifacts.dart';
import 'host.dart';

String findFlutter(String? requested) {
  if (requested != null) return p.absolute(requested);
  for (final directory in (Platform.environment['PATH'] ?? '').split(
    Platform.isWindows ? ';' : ':',
  )) {
    final binary = File(
      p.join(directory, Platform.isWindows ? 'flutter.bat' : 'flutter'),
    );
    if (binary.existsSync()) {
      return p.dirname(p.dirname(binary.resolveSymbolicLinksSync()));
    }
  }
  throw Failure(
    'FLUTTER_NOT_FOUND',
    'Flutter is not on PATH. Select it with --flutter-sdk.',
  );
}

Future<SdkIdentity> identify(
  String root,
  Commands commands, {
  HostIdentity? host,
}) async {
  host ??= HostIdentity.current();
  require(
    await File(p.join(root, 'bin/cache/flutter_tools.snapshot')).exists() &&
        await File(host.dartBinary(root)).exists(),
    'SDK_NOT_READY',
    'Selected Flutter SDK must already be initialized; doctor will not bootstrap it in place.',
  );
  await checkSdkReady(root, commands);
  final sdk = await _describe(root, commands, host);
  require(
    (await File(
          p.join(root, 'bin/internal/engine.version'),
        ).readAsString()).trim() ==
        sdk.engine,
    'FLUTTER_VERSION_INVALID',
    'Selected SDK engine.version differs from flutter --version.',
  );
  return sdk;
}

/// What the Flutter SDK at [root] says it is.
Future<SdkIdentity> _describe(
  String root,
  Commands commands,
  HostIdentity host,
) async {
  final result = await commands.run(host.flutterLauncher(root), [
    '--suppress-analytics',
    '--version',
    '--machine',
  ], code: 'FLUTTER_VERSION_INVALID');
  Map<String, dynamic> version;
  try {
    version = jsonDecode(result) as Map<String, dynamic>;
  } catch (_) {
    throw Failure(
      'FLUTTER_VERSION_INVALID',
      'Flutter did not return machine-readable version information.',
    );
  }
  final v = version['frameworkVersion'], engine = version['engineRevision'];
  final framework = version['frameworkRevision'];
  final dart = (version['dartSdkVersion'] as String? ?? '').split(' ').first;
  require(
    v is String &&
        versionPattern.hasMatch(v) &&
        engine is String &&
        hex40.hasMatch(engine) &&
        framework is String &&
        hex40.hasMatch(framework) &&
        versionPattern.hasMatch(dart),
    'FLUTTER_VERSION_INVALID',
    'Invalid Flutter/Dart/engine version information.',
  );
  return SdkIdentity(root, v, engine, dart, framework, host: host);
}

/// Refuse SDK states that cause the Flutter launcher to rebuild itself.
Future<void> checkSdkReady(String root, Commands commands) async {
  Future<String> read(String relative) async {
    final file = File(p.join(root, relative));
    require(
      await file.exists(),
      'SDK_NOT_READY',
      'SDK cache missing: $relative',
    );
    return (await file.readAsString()).trim();
  }

  require(
    !await File(p.join(root, 'bin/internal/bootstrap.sh')).exists(),
    'SDK_NOT_READY',
    'Custom SDK bootstrap scripts are not supported.',
  );
  final framework = (await commands.run('git', [
    '-C',
    root,
    'rev-parse',
    'HEAD',
  ], code: 'SDK_NOT_READY')).trim();
  final engine = await read('bin/internal/engine.version');
  // flutter.bat writes the compile key quoted ("<revision>:"); the POSIX
  // launcher writes it bare. Stock Windows launchers (3.38 through 3.47 at
  // least) compute the revision with a literal `$git rev-parse HEAD`, so the
  // key they write and later compare is always ":"; that stamp is what keeps
  // that launcher from rebuilding, so it is accepted only when the launcher
  // really carries that bug.
  final toolsStamp = (await read('bin/cache/flutter_tools.stamp'))
      .replaceAll('"', '');
  final launcher = File(p.join(root, 'bin/internal/shared.bat'));
  final launcherRevisionBroken =
      await launcher.exists() &&
      (await launcher.readAsString()).contains(r'$git rev-parse HEAD');
  require(
    (toolsStamp == '$framework:' ||
            (launcherRevisionBroken && toolsStamp == ':')) &&
        await read('bin/cache/engine.stamp') == engine &&
        await read('bin/cache/engine-dart-sdk.stamp') == engine &&
        (await read('bin/cache/engine.realm')).isEmpty,
    'SDK_NOT_READY',
    'Selected SDK caches are stale; initialize your stock SDK before running doctor.',
  );
  final pubspec = File(p.join(root, 'packages/flutter_tools/pubspec.yaml'));
  final lockfile = File(p.join(root, 'packages/flutter_tools/pubspec.lock'));
  require(
    await pubspec.exists() &&
        await lockfile.exists() &&
        !(await pubspec.lastModified()).isAfter(await lockfile.lastModified()),
    'SDK_NOT_READY',
    'Selected SDK Flutter tool dependencies are stale.',
  );
}

/// The file URL of the git repository at [root] when it holds [commit] as
/// the tag [version], so the managed SDK can be cloned from it; else null.
Future<String?> _holds(String root, String commit, String version) async {
  try {
    final tag = await Process.run('git', [
      '-C',
      root,
      'rev-parse',
      '--verify',
      '--quiet',
      'refs/tags/$version^{commit}',
    ]);
    return tag.exitCode == 0 && (tag.stdout as String).trim() == commit
        ? Uri.directory(root).toString()
        : null;
  } on ProcessException {
    return null;
  }
}

class EnvironmentBuilder {
  final String cache;
  final Commands commands;
  final bool offline;
  EnvironmentBuilder(this.cache, this.commands, {this.offline = false});

  /// Clones the managed SDK once per Flutter revision, then installs the
  /// verified patched engine for each requested target platform.
  Future<String> prepare(
    SdkIdentity sdk,
    ArtifactStore store, {
    Map<String, dynamic>? android,
    Map<String, dynamic>? ios,
  }) async {
    final target = p.join(cache, 'flutter', sdk.version);
    await rejectLinks(target);
    final marker = p.join(target, '.flutter-patcher-sdk.json');
    var ready = false;
    if (await File(marker).exists()) {
      final state = await readObject(marker);
      ready =
          state['framework_commit'] == sdk.framework &&
          state['engine_commit'] == sdk.engine &&
          (!sdk.host.isWindows || state['checkout_eol'] == 'lf');
    }
    if (!ready) {
      require(
        !offline,
        'SDK_NOT_READY',
        'The managed SDK is not cached for offline use.',
      );
      final local = await _holds(sdk.root, sdk.framework, sdk.version);
      await _install(sdk.version, sdk.engine, sdk.host, sdk: sdk, local: local);
    }
    final commit = (await commands.run('git', [
      '-C',
      target,
      'rev-parse',
      'HEAD',
    ])).trim();
    require(
      commit == sdk.framework,
      'SDK_PREPARE_FAILED',
      'Managed SDK checkout changed.',
    );
    if (android != null) {
      await _precache(sdk, target, 'android');
      await _installExecutable(
        store.file(sdk, 'engine', sdk.host.genSnapshotArtifact),
        p.join(target, sdk.host.genSnapshotInstall),
        sdk.host,
      );
      await mirror(sdk, store, android);
    }
    if (ios != null) {
      await _precache(sdk, target, 'ios');
      await installIos(sdk, store, ios, target);
    }
    // Compiling only Dart (an iOS patch) needs just the host-independent tools.
    if (android == null && ios == null) {
      await _precache(sdk, target, 'universal');
    }
    return target;
  }

  /// The Flutter [version] with [engine] that built a host, as the managed
  /// SDK: a stock clone but for the engine files laid over it, which compiling
  /// Dart does not use. Downloaded when this computer has none, so a project
  /// may move to a newer Flutter while its released apps still take patches.
  Future<SdkIdentity> managedSdk(
    String version,
    String engine, {
    HostIdentity? host,
  }) async {
    final on = host ?? HostIdentity.current();
    final target = p.join(cache, 'flutter', version);
    await rejectLinks(target);
    final marker = p.join(target, '.flutter-patcher-sdk.json');
    Future<SdkIdentity?> installed() async {
      if (!await File(marker).exists()) return null;
      final state = await readObject(marker);
      return state['engine_commit'] == engine &&
              (!on.isWindows || state['checkout_eol'] == 'lf')
          ? SdkIdentity(
              target,
              version,
              engine,
              state['dart_version'] as String,
              state['framework_commit'] as String,
              host: on,
            )
          : null;
    }

    if (await installed() case final sdk?) return sdk;
    require(
      !offline,
      'SDK_NOT_READY',
      'The released app was built with Flutter $version, which is not on this '
          'computer; run once online, or pass --flutter-sdk.',
    );
    stderr.writeln(
      'The released app was built with Flutter $version; downloading it once '
      'to $target. Your own Flutter stays as it is.',
    );
    await _install(version, engine, on);
    return (await installed())!;
  }

  /// Clones Flutter [version] into the cache, from the repository [local] when
  /// it is given, and checks it is [sdk], or at least has [engine].
  Future<void> _install(
    String version,
    String engine,
    HostIdentity host, {
    SdkIdentity? sdk,
    String? local,
  }) async {
    final target = p.join(cache, 'flutter', version);
    if (await Directory(target).exists()) await quarantine(target);
    await Directory(p.dirname(target)).create(recursive: true);
    final staging = temporaryName(target);
    // The framework checkout has paths beyond MAX_PATH under dev/; Windows
    // git needs core.longpaths (fvm sets the same option on its clones).
    final longPaths = host.isWindows
        ? ['-c', 'core.longpaths=true']
        : <String>[];
    // app.dill embeds framework source text and offsets, so a CRLF checkout
    // (Git for Windows ships core.autocrlf=true, and Flutter marks *.dart as
    // text) gives a different fingerprint than the same SDK on Linux. Pin LF
    // in the clone's own config, before checkout and for later git commands.
    final lineEndings = host.isWindows
        ? ['--config', 'core.autocrlf=false', '--config', 'core.eol=lf']
        : <String>[];
    // The selected SDK's own repository usually holds this exact commit
    // and tag: cloning it needs no network and gives the same files as
    // GitHub, which can be slow to reach. GitHub stays the fallback.
    const github = 'https://github.com/flutter/flutter.git';
    try {
      for (final source in [?local, github]) {
        final cloned = await commands.runResult('git', [
          ...longPaths,
          'clone',
          ...lineEndings,
          '--depth',
          '1',
          '--branch',
          version,
          source,
          staging,
        ], code: 'SDK_PREPARE_FAILED');
        if (cloned.exitCode == 0) break;
        if (await Directory(staging).exists()) {
          await Directory(staging).deleteRetry(recursive: true);
        }
        require(
          source != github,
          'SDK_PREPARE_FAILED',
          'Cannot clone Flutter $version: ${cloned.stderr}',
        );
      }
      await commands.run('git', [
        '-C',
        staging,
        'remote',
        'set-url',
        'origin',
        github,
      ], code: 'SDK_PREPARE_FAILED');
    } catch (_) {
      // A failed or timed-out clone leaves nothing behind in the cache.
      if (await Directory(staging).exists()) {
        await Directory(staging).deleteRetry(recursive: true);
      }
      rethrow;
    }
    if (host.isWindows) {
      await commands.run('git', [
        '-C',
        staging,
        'config',
        'core.longpaths',
        'true',
      ], code: 'SDK_PREPARE_FAILED');
    }
    final commit = (await commands.run('git', [
      '-C',
      staging,
      'rev-parse',
      'HEAD',
    ])).trim();
    require(
      sdk == null || commit == sdk.framework,
      'SDK_PREPARE_FAILED',
      'Flutter version tag differs from the selected SDK revision.',
    );
    // Bootstrap the tool and Dart SDK; platform artifacts follow per target.
    await commands.run(host.flutterLauncher(staging), [
      '--suppress-analytics',
      '--version',
    ], code: 'SDK_PREPARE_FAILED');
    require(
      (await File(
            p.join(staging, 'bin/internal/engine.version'),
          ).readAsString()).trim() ==
          engine,
      'SDK_PREPARE_FAILED',
      'Managed SDK engine revision differs.',
    );
    await writeObject(p.join(staging, '.flutter-patcher-sdk.json'), {
      ...(sdk ?? await _describe(staging, commands, host)).toJson(),
      'checkout_eol': 'lf',
      'precached': <String>[],
    });
    await Directory(staging).renameRetry(target);
  }

  /// Downloads stock platform artifacts once; the patched files are then
  /// laid over them. SDKs cached before this record had only Android.
  Future<void> _precache(
    SdkIdentity sdk,
    String target,
    String platform,
  ) async {
    final marker = p.join(target, '.flutter-patcher-sdk.json');
    final state = await readObject(marker);
    final done =
        (state['precached'] as List?)?.cast<String>() ?? const ['android'];
    if (done.contains(platform)) return;
    require(
      !offline,
      'SDK_NOT_READY',
      'The managed SDK has no $platform artifacts cached for offline use.',
    );
    await commands.run(sdk.host.flutterLauncher(target), [
      '--suppress-analytics',
      'precache',
      '--$platform',
      // Explicit, or precache adds every platform enabled by default.
      if (platform == 'universal') ...['--no-android', '--no-ios'],
    ], code: 'SDK_PREPARE_FAILED');
    await writeObject(marker, {
      ...state,
      'precached': [...done, platform],
    });
  }

  Future<void> _installExecutable(
    String source,
    String installed,
    HostIdentity host,
  ) async {
    await rejectLinks(installed);
    await Directory(p.dirname(installed)).create(recursive: true);
    if (!await File(installed).exists() ||
        await hashFile(installed) != await hashFile(source)) {
      final stage = temporaryName(installed);
      await File(source).copy(stage);
      await markExecutable(commands, stage, host: host);
      await File(stage).renameRetry(installed);
    }
    await markExecutable(commands, installed, host: host);
    require(
      await hashFile(installed) == await hashFile(source),
      'ENGINE_ARTIFACT_MISMATCH',
      'Installed gen_snapshot mismatch.',
    );
  }

  /// Lays the verified patched iOS engine over the stock ios-release
  /// artifacts. The framework is replaced whole; a stamp beside it records
  /// which build is installed, and the device binary is re-hashed each run.
  Future<void> installIos(
    SdkIdentity sdk,
    ArtifactStore store,
    Map<String, dynamic> ios,
    String target,
  ) async {
    final release = p.join(target, 'bin/cache/artifacts/engine/ios-release');
    await _installExecutable(
      store.file(sdk, 'engine-ios', iosGenSnapshot),
      p.join(release, 'gen_snapshot_arm64'),
      sdk.host,
    );
    final record =
        ((ios['files'] as List).cast<Map>().singleWhere(
                      (row) => row['role'] == 'framework',
                    )['contents']
                    as List)
                .single
            as Map;
    final framework = p.join(release, 'Flutter.xcframework');
    final binary = p.join(release, iosFrameworkBinary);
    final stamp = p.join(release, '.flutter-patcher-framework');
    await rejectLinks(framework);
    if (await File(stamp).exists() &&
        await File(stamp).readAsString() == ios['build_id'] &&
        await File(binary).exists() &&
        await hashFile(binary) == record['sha256']) {
      return;
    }
    final archive = ZipDecoder().decodeBytes(
      await File(store.file(sdk, 'engine-ios', iosFrameworkZip)).readAsBytes(),
    );
    checkFrameworkArchive(archive, record);
    final staging = temporaryName(framework);
    for (final entry in archive.files) {
      final path = p.joinAll([staging, ...entry.name.split('/').skip(1)]);
      if (!entry.isFile) {
        await Directory(path).create(recursive: true);
        continue;
      }
      await Directory(p.dirname(path)).create(recursive: true);
      await File(path).writeAsBytes(entry.content);
    }
    await markExecutable(
      commands,
      p.join(staging, 'ios-arm64/Flutter.framework/Flutter'),
      host: sdk.host,
    );
    if (await File(stamp).exists()) await File(stamp).delete();
    if (await Directory(framework).exists()) {
      await Directory(framework).deleteRetry(recursive: true);
    }
    await Directory(staging).renameRetry(framework);
    require(
      await hashFile(binary) == record['sha256'],
      'ENGINE_ARTIFACT_MISMATCH',
      'Installed Flutter.xcframework mismatch.',
    );
    await File(stamp).writeAsString(ios['build_id'] as String);
  }

  Future<String> mirror(
    SdkIdentity sdk,
    ArtifactStore store,
    Map<String, dynamic> engine,
  ) async {
    final root = p.join(
      cache,
      'mirrors',
      sdk.version,
      engine['build_id'] as String,
    );
    await rejectLinks(root);
    for (final row in (engine['files'] as List).where(
      (row) => row['role'] != 'gen_snapshot',
    )) {
      final coordinate = (row['maven'] as String).split(':');
      final name = coordinate[1], version = coordinate[2];
      final folder = p.join(
        root,
        'download.flutter.io/io/flutter',
        name,
        version,
      );
      await rejectLinks(folder);
      await Directory(folder).create(recursive: true);
      final jar = p.join(folder, '$name-$version.jar');
      await rejectLinks(jar);
      await File(store.file(sdk, 'engine', row['name'] as String)).copy(jar);
      final pom = p.join(folder, '$name-$version.pom');
      await rejectLinks(pom);
      if (row['role'] == 'embedding') {
        await embeddingPom(pom, version, Downloads(offline: offline));
        continue;
      }
      await File(pom).writeAsString(
        '<project xmlns="http://maven.apache.org/POM/4.0.0"><modelVersion>4.0.0</modelVersion>'
        '<groupId>io.flutter</groupId><artifactId>$name</artifactId><version>$version</version>'
        '<packaging>jar</packaging></project>\n',
      );
    }
    return root;
  }

  String sdkInput(SdkIdentity sdk, String managed, String relative) {
    final selected = p.join(sdk.root, relative);
    return File(selected).existsSync() ? selected : p.join(managed, relative);
  }

  Future<void> pairSmoke(SdkIdentity sdk, String managed) async {
    final work = p.join(
      cache,
      'verification',
      '${sdk.version}-${DateTime.now().microsecondsSinceEpoch}',
    );
    await Directory(work).create(recursive: true);
    await File(p.join(work, 'main.dart'))
        .writeAsString("void main() { print('PAIR_OK'); }\n");
    await writeObject(p.join(work, 'package_config.json'), {
      'configVersion': 2,
      'packages': [],
    });
    final platform = sdkInput(
      sdk,
      managed,
      'bin/cache/artifacts/engine/common/flutter_patched_sdk_product/platform_strong.dill',
    );
    final frontend = sdkInput(
      sdk,
      managed,
      sdk.host.toolchain('frontend_server_aot.dart.snapshot'),
    );
    await commands.run(sdk.dartAotRuntime, [
      frontend,
      '--sdk-root',
      '${p.dirname(platform)}/',
      '--target',
      'flutter',
      '--target-os',
      'android',
      '--aot',
      '--tfa',
      '--packages',
      p.join(work, 'package_config.json'),
      '--output-dill',
      p.join(work, 'main.dill'),
      p.join(work, 'main.dart'),
    ], code: 'ENGINE_ARTIFACT_MISMATCH');
    final snapshot = p.join(managed, sdk.host.genSnapshotInstall);
    final elf = p.join(work, 'libapp.so');
    await commands.run(snapshot, [
      '--snapshot_kind=app-aot-elf',
      '--elf=$elf',
      p.join(work, 'main.dill'),
    ], code: 'ENGINE_ARTIFACT_MISMATCH');
    final bytes = await File(elf).readAsBytes();
    require(
      bytes.length > 20 &&
          bytes.take(4).join(',') == '127,69,76,70' &&
          bytes[18] == 183 &&
          bytes[19] == 0,
      'ENGINE_ARTIFACT_MISMATCH',
      'gen_snapshot did not produce arm64 AOT ELF.',
    );
  }
}

/// Preserve upstream transitive dependencies; an empty POM breaks Kotlin hosts.
Future<void> embeddingPom(
  String path,
  String version,
  Downloads downloads,
) async {
  bool valid(String text) =>
      !text.contains('<!DOCTYPE') &&
      text.contains('<artifactId>flutter_embedding_release</artifactId>') &&
      text.contains('<groupId>io.flutter</groupId>') &&
      text.contains('<version>$version</version>') &&
      text.contains('<dependencies>') &&
      text.contains('<dependency>');
  await rejectLinks(path);
  final receipt = '$path.sha256';
  await rejectLinks(receipt);
  if (await File(path).exists() &&
      await File(receipt).exists() &&
      (await File(receipt).readAsString()).trim() == await hashFile(path) &&
      valid(await File(path).readAsString())) {
    return;
  }
  final staged = temporaryName(path);
  await downloads.fetch(
    Uri.parse(
      'https://storage.googleapis.com/download.flutter.io/io/flutter/'
      'flutter_embedding_release/$version/flutter_embedding_release-$version.pom',
    ),
    staged,
    missingCode: 'EMBEDDING_POM_UNAVAILABLE',
    maxBytes: 1024 * 1024,
  );
  require(
    valid(await File(staged).readAsString()),
    'ARTIFACT_INVALID',
    'Invalid upstream embedding POM.',
  );
  if (await File(path).exists()) {
    await File(path).renameRetry(temporaryName('$path.retired'));
  }
  await File(staged).renameRetry(path);
  await File(receipt).writeAsString('${await hashFile(path)}\n');
}

/// Checks that the Android package at [path] carries the engine [engine]
/// names; returns its files by their APK paths ([readAndroidPackage]).
Future<Archive> verifyAndroidEngine(
  String path,
  Map<String, dynamic> engine,
) async {
  final package = AndroidPackage.of(path);
  require(
    await File(path).exists(),
    'ENGINE_INJECTION_FAILED',
    '${package.noun} does not exist: $path',
  );
  final expected =
      ((engine['files'] as List).singleWhere(
                (row) => row['role'] == 'engine',
              )['contents']
              as List)
          .single;
  final archive = await readAndroidPackage(path);
  final entries = archive.files
      .where((entry) => entry.name == 'lib/arm64-v8a/libflutter.so')
      .toList();
  require(
    entries.length == 1 &&
        entries.single.content.length == expected['size'] &&
        sha256.convert(entries.single.content).toString() == expected['sha256'],
    'ENGINE_INJECTION_FAILED',
    'The ${package.noun}\'s arm64 libflutter.so differs from the engine '
        'manifest.',
  );
  return archive;
}
