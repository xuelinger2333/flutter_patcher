import 'dart:io';

import 'package:flutter_patcher/src/cli/build/pins.dart';
import 'package:flutter_patcher/src/cli/core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Writes [packages] (name -> pubspec body) and returns their package config.
Future<String> _write(Map<String, String> packages) async {
  final root = (await Directory.systemTemp.createTemp('pins-')).path;
  addTearDown(() => Directory(root).delete(recursive: true));
  final rows = [];
  for (final e in packages.entries) {
    final dir = p.join(root, e.key);
    await Directory(p.join(dir, 'lib')).create(recursive: true);
    await File(p.join(dir, 'pubspec.yaml'))
        .writeAsString('name: ${e.key}\n${e.value}');
    if (e.key.startsWith('ffi_')) {
      await File(p.join(dir, 'lib', 'b.dart'))
          .writeAsString("import 'dart:ffi';\n");
    }
    rows.add({
      'name': e.key,
      'rootUri': Directory(dir).uri.toString(),
      'packageUri': 'lib/',
    });
  }
  final config = p.join(root, 'package_config.json');
  await writeObject(config, {'configVersion': 2, 'packages': rows});
  return config;
}

String _plugin(String platforms, [String dependencies = '']) =>
    '${dependencies}flutter:\n  plugin:\n    platforms: $platforms\n';

void main() {
  test(
    'native capability pins its forward closure; the rest stays free',
    () async {
      final config = await _write({
        'app': 'dependencies:\n  plugin_a: any\n  ffi_b: any\n  free_c: any\n',
        'plugin_a': _plugin('{}', 'dependencies:\n  http: any\n'),
        'ffi_b': '',
        'http': 'dependencies:\n  crypto: any\n',
        'crypto': '',
        'free_c': 'dependencies:\n  crypto: any\n  util_d: any\n',
        'util_d': '',
        'dev_only': '',
      });
      final pins = await computePackagePins(config, 'app');
      expect(pins.pinned.keys, ['crypto', 'ffi_b', 'http', 'plugin_a']);
      expect(pins.pinned['plugin_a'], {'reason': 'plugin'});
      expect(pins.pinned['ffi_b'], {'reason': 'ffi'});
      // A pure-Dart package is pinned because a plugin reaches it.
      expect(pins.pinned['crypto'], {
        'reason': 'dependency',
        'via': ['plugin_a', 'http', 'crypto'],
      });
      expect(pins.free, {'free_c', 'util_d'});
      expect(pins.offPlatform, isEmpty);
    },
  );
  test(
    'a plugin without the platform, and what only it reaches, is off it',
    () async {
      final config = await _write({
        'app': 'dependencies:\n  files: any\n  legacy: any\n',
        // A federated plugin: the app-facing package names every platform's.
        'files': _plugin(
          '{android: {default_package: files_android}, '
              'windows: {default_package: files_windows}}',
          'dependencies:\n  files_android: any\n  files_windows: any\n',
        ),
        'files_android': _plugin(
          '{android: {}}',
          'dependencies:\n  shared: any\n',
        ),
        'files_windows': _plugin(
          '{windows: {}}',
          'dependencies:\n  ffi_win: any\n  shared: any\n',
        ),
        'ffi_win': 'dependencies:\n  win_only: any\n',
        'win_only': '',
        'shared': '',
        // A plugin that names no platforms runs on all of them.
        'legacy': 'flutter:\n  plugin:\n    androidPackage: a.b\n',
      });
      final android = await computePackagePins(
        config,
        'app',
        platform: 'android',
      );
      expect(android.offPlatform, {'files_windows', 'ffi_win', 'win_only'});
      expect(android.pinned.keys, containsAll(android.offPlatform));
      final ios = await computePackagePins(config, 'app', platform: 'ios');
      expect(ios.offPlatform, {
        'files',
        'files_android',
        'files_windows',
        'ffi_win',
        'win_only',
        'shared',
      });
    },
  );
}
