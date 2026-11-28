import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../core.dart';

/// Flutter/Gradle may rewrite local.properties and generated plugin metadata.
/// Run them only against copies, including recursively copied path dependencies.
class BuildWorkspace {
  final String root;
  final Map<String, String> copies = {}, originalHashes = {};
  int bytes = 0;

  /// The copy of the directory pub resolves the application from, which
  /// holds pubspec.lock and .dart_tool: the application's own, or the root of
  /// its pub workspace.
  late final String resolution;

  /// The original of [resolution] when the application is a workspace member.
  String? _workspace;
  BuildWorkspace(this.root);

  /// Not build inputs: VCS, caches, outputs, per-user IDE state (Xcode
  /// rewrites xcuserdata while the project is open), CocoaPods output that
  /// Flutter regenerates (ios/.symlinks and Pods hold symbolic links) and
  /// Flutter's per-platform `ephemeral` directories (desktop ones hold
  /// .plugin_symlinks; all are rewritten on pub get and build).
  static const excluded = {
    '.git',
    '.dart_tool',
    '.gradle',
    'build',
    '.idea',
    'xcuserdata',
    '.symlinks',
    'Pods',
    'ephemeral',
    '.DS_Store',
  };

  /// Where Flutter, Gradle and CocoaPods put each excluded name; elsewhere
  /// (e.g. lib/features/build/) the name is an ordinary source directory.
  static const _placed = {
    'build': {'', 'android', 'android/app', 'ios', 'macos', 'linux', 'windows'},
    'Pods': {'ios', 'macos'},
    '.symlinks': {'ios', 'macos'},
    'ephemeral': {
      'ios/Flutter',
      'macos/Flutter',
      'linux/flutter',
      'windows/flutter',
    },
  };

  /// Whether [relative] (a POSIX path from the package root) is excluded.
  static bool skipped(String relative) {
    final name = p.posix.basename(relative);
    if (!excluded.contains(name)) return false;
    final placed = _placed[name];
    if (placed == null) return true;
    final parent = p.posix.dirname(relative);
    return placed.contains(parent == '.' ? '' : parent);
  }

  static Future<bool> _member(String package) async {
    final pubspec = File(p.join(package, 'pubspec.yaml'));
    return await pubspec.exists() &&
        (loadYaml(await pubspec.readAsString()) as Map)['resolution'] ==
            'workspace';
  }

  /// The directory pub resolves [package] from: the root of its workspace
  /// (the nearest package above a member, until one that is no member), or
  /// [package] itself.
  static Future<String> resolutionRoot(String package) async {
    var at = package;
    while (await _member(at)) {
      do {
        require(
          p.dirname(at) != at,
          'BUILD_PROJECT_INVALID',
          'No pub workspace root above $package.',
        );
        at = p.dirname(at);
      } while (!await File(p.join(at, 'pubspec.yaml')).exists());
    }
    return at;
  }

  bool _inPlace(String path) =>
      _workspace != null &&
      (p.equals(_workspace!, path) || p.isWithin(_workspace!, path));

  Future<String> copyPackage(
    String original, {
    bool application = false,
  }) async {
    original = p.normalize(p.absolute(original));
    if (copies.containsKey(original)) return copies[original]!;
    require(
      await File(p.join(original, 'pubspec.yaml')).exists(),
      'BUILD_PROJECT_INVALID',
      'Missing package pubspec.',
    );
    // A workspace is copied as its root: the root manifest, the shared
    // lockfile and every member keep their places, and the application is
    // built from its own place in the copy.
    final top = application ? await resolutionRoot(original) : original;
    final whole = p.join(
      root,
      application ? 'project' : 'dependencies/${copies.length}',
    );
    final destination = p.normalize(
      p.join(whole, p.relative(original, from: top)),
    );
    copies[top] = whole;
    copies[original] = destination;
    if (application) {
      resolution = whole;
      if (top != original) _workspace = top;
    }
    // The manifests pub reads: the package's, and each workspace member's.
    final manifests = {top: whole};
    // A package is copied whole: what its build scripts reach by a relative
    // path is in the copy. A nested package (an example app, a build tool)
    // leaves out its own outputs, named from its own root [base].
    Future<void> copy(String from, String to, String base) async {
      await rejectLinks(from);
      await Directory(to).create(recursive: true);
      await for (final entry in Directory(from).list(followLinks: false)) {
        final relative = p
            .relative(entry.path, from: base)
            .replaceAll('\\', '/');
        if (skipped(relative)) continue;
        if (entry is Directory) {
          rejectCaseVariant(
            p.basename(entry.path),
            excluded.where(
              (name) => skipped(p.posix.join(p.posix.dirname(relative), name)),
            ),
            'BUILD_PROJECT_INVALID',
          );
        }
        final target = p.join(to, p.basename(entry.path));
        if (entry is Directory) {
          final nested = await File(p.join(entry.path, 'pubspec.yaml'))
              .exists();
          if (_workspace == top && await _member(entry.path)) {
            manifests[entry.path] = target;
          }
          await copy(entry.path, target, nested ? entry.path : base);
        } else if (entry is File) {
          bytes += await entry.length();
          require(
            bytes <= 2 * 1024 * 1024 * 1024,
            'BUILD_PROJECT_INVALID',
            'Source copy exceeds 2 GiB.',
          );
          originalHashes[entry.path] = await hashFile(entry.path);
          await entry.copy(target);
        } else {
          throw Failure(
            'BUILD_PROJECT_INVALID',
            'Symbolic links in source packages are unsupported: ${entry.path}',
          );
        }
      }
    }

    await copy(top, whole, top);
    for (final manifest in manifests.entries) {
      for (final name in ['pubspec.yaml', 'pubspec_overrides.yaml']) {
        final pubspec = File(p.join(manifest.value, name));
        if (!await pubspec.exists()) continue;
        final data = jsonDecode(
          jsonEncode(loadYaml(await pubspec.readAsString())),
        ) as Map<String, dynamic>;
        var changed = false;
        for (final section in [
          'dependencies',
          'dev_dependencies',
          'dependency_overrides',
        ]) {
          final deps = data[section];
          if (deps is! Map) continue;
          for (final value in deps.values) {
            if (value is Map && value['path'] is String) {
              final dependency = p.normalize(
                p.join(manifest.key, value['path'] as String),
              );
              // Inside the workspace it is in the copy, at the same place.
              if (_inPlace(dependency)) continue;
              value['path'] = await copyPackage(dependency);
              changed = true;
            }
          }
        }
        if (changed) await pubspec.writeAsString('${jsonEncode(data)}\n');
      }
    }
    if (application) {
      for (final entry in copies.entries) {
        final lock = File(p.join(entry.value, 'pubspec.lock'));
        if (!await lock.exists()) continue;
        final data =
            jsonDecode(jsonEncode(loadYaml(await lock.readAsString()))) as Map;
        var changed = false;
        for (final row in (data['packages'] as Map).values) {
          if (row['source'] != 'path') continue;
          final description = row['description'] as Map;
          final path = p.normalize(
            p.absolute(p.join(entry.key, description['path'] as String)),
          );
          if (_inPlace(path)) continue;
          final mapped = copies[path];
          require(
            mapped != null,
            'BUILD_PROJECT_INVALID',
            'Locked path dependency was not copied',
          );
          description['path'] = mapped;
          description['relative'] = false;
          changed = true;
        }
        if (changed) await lock.writeAsString('${jsonEncode(data)}\n');
      }
    }
    return destination;
  }

  Future<void> verifyOriginals() async {
    for (final entry in originalHashes.entries) {
      require(
        await File(entry.key).exists() &&
            await hashFile(entry.key) == entry.value,
        'BUILD_INPUT_CHANGED',
        'Source input changed during build: ${entry.key}',
      );
    }
  }
}

Future<void> retireFlutterGradleCache(String home) async {
  await rejectLinks(home);
  final modules = p.join(home, 'caches/modules-2');
  final paths = [p.join(modules, 'files-2.1/io.flutter')];
  if (await Directory(modules).exists()) {
    await for (final entry in Directory(modules).list(followLinks: false)) {
      if (entry is Directory &&
          p.basename(entry.path).startsWith('metadata-')) {
        paths.add(p.join(entry.path, 'descriptors/io.flutter'));
      }
    }
  }
  for (final path in paths) {
    await rejectLinks(path);
    if (await Directory(path).exists()) {
      await Directory(path).renameRetry(temporaryName('$path.retired'));
    }
  }
}

/// The Gradle init script of every build that uses [installInitScript]'s
/// Gradle home.
///
/// The Flutter Gradle plugin gives the app all of Flutter's ABIs whatever
/// `--target-platform` says, so a plugin's native libraries (this one's
/// included) would land beside an engine built for arm64-v8a only, and
/// devices of the other ABIs would install the app and crash. `finalizeDsl`
/// runs after the plugin and the app's own build file.
///
/// An app bundle gets engine symbols (`FLUTTER_PATCHER_ENGINE_SYMBOLS`,
/// [writeEngineSymbols]) where AGP puts the symbols it extracts: AGP cannot
/// extract them from the engine release's stripped libflutter.so, and
/// `flutter build appbundle` fails without them.
const initScript = '''
// Written by flutter_patcher: a host carries arm64-v8a native code only, and
// an app bundle engine symbols.
gradle.beforeProject { project ->
    project.pluginManager.withPlugin('com.android.application') {
        def components = project.extensions.getByName('androidComponents')
        components.finalizeDsl { android ->
            android.defaultConfig.ndk.abiFilters.clear()
            android.defaultConfig.ndk.abiFilters.add('arm64-v8a')
            android.productFlavors.each { it.ndk.abiFilters.clear() }
            android.buildTypes.each { it.ndk.abiFilters.clear() }
        }
        def symbols = System.getenv('FLUTTER_PATCHER_ENGINE_SYMBOLS')
        if (symbols != null) {
            components.onVariants(components.selector().all()) { variant ->
                variant.bundleConfig.addMetadataFile(
                    'com.android.tools.build.debugsymbols/arm64-v8a',
                    project.layout.file(project.provider { new File(symbols) }))
            }
        }
    }
}
''';

/// Writes `libflutter.so.sym` into [directory] and returns its path.
/// `flutter build appbundle` only checks that an app bundle has a file of that
/// name; the engine release ships no symbol table, so the stripped
/// libflutter.so of the engine [jar] stands in: it is the bundle's own
/// library, with the same build ID, and only its exported symbols.
Future<String> writeEngineSymbols(String jar, String directory) async {
  final path = p.join(directory, 'libflutter.so.sym');
  await rejectLinks(path);
  final library = ZipDecoder()
      .decodeBytes(await File(jar).readAsBytes())
      .findFile('lib/arm64-v8a/libflutter.so');
  require(
    library != null,
    'ENGINE_INJECTION_FAILED',
    'The engine jar has no arm64 libflutter.so: $jar',
  );
  await Directory(directory).create(recursive: true);
  await File(path).writeAsBytes(library!.content);
  return path;
}

/// Puts [initScript] into the Gradle home [home].
Future<void> installInitScript(String home) async {
  final file = File(p.join(home, 'init.d', 'flutter_patcher.gradle'));
  await rejectLinks(file.path);
  if (await file.exists() && await file.readAsString() == initScript) {
    return;
  }
  await file.parent.create(recursive: true);
  final staging = File(temporaryName(file.path));
  await staging.writeAsString(initScript, flush: true);
  await staging.renameRetry(file.path);
}
