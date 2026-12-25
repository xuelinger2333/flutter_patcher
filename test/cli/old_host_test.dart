import 'package:flutter_patcher/src/cli/core.dart';
import 'package:test/test.dart';

import 'old_host_fixture.dart';

Matcher refuses(String code) =>
    throwsA(isA<Failure>().having((f) => f.code, 'code', code));

/// The patch's own changes are [changed], carried in [tier] (null for SO).
Matcher patches(String? tier, List<String> changed) => allOf(
  containsPair('status', 'patch_created'),
  tier == null ? isNot(contains('tier')) : containsPair('tier', tier),
  containsPair('changed', unorderedEquals(changed)),
);

List<Object?> warnings(Map<String, Object?> report) => [
  for (final row in report['warnings'] as List? ?? const [])
    (row as Map)['code'],
];

/// Patches of hosts built by earlier releases, from a project that has
/// since upgraded flutter_patcher.
void main() {
  group('upgrading only flutter_patcher', () {
    for (final record in ['1.1.0', '1.1.4']) {
      test(
        'leaves a $record bytecode host a lean patch of the app\'s changes',
        () async {
          final host = await OldHost.build(record: record);
          await host.upgradePatcher();
          await host.editText();
          expect(await host.patch(), patches('lean', [mainLibrary]));
        },
      );
    }

    test('is no change by itself', () async {
      final host = await OldHost.build();
      await host.upgradePatcher();
      await expectLater(host.patch(), refuses('PATCH_NO_CHANGES'));
    });

    test('leaves an iOS host patchable, its podspec included', () async {
      final host = await OldHost.build(platform: 'ios');
      await host.upgradePatcher();
      await host.editText();
      expect(await host.patch(), patches('lean', [mainLibrary]));
    });

    test('leaves an SO host patchable', () async {
      final host = await OldHost.build(strategy: 'so');
      await host.upgradePatcher();
      await host.editText();
      expect(await host.patch(), patches(null, ['libapp.so']));
    });

    test('stays out of a whole patch a changed dependency needs', () async {
      final host = await OldHost.build();
      await host.upgradePatcher();
      await host.change('greeter', files: {'lib/greeter.dart': '// fixed'});
      final report = await host.patch();
      expect(report, patches('whole', ['package:greeter/greeter.dart']));
      expect((report['upgrade'] as Map)['carried_packages'], [
        'app',
        'catalog',
        'greeter',
      ]);
    });
  });

  group('packages the host never compiled', () {
    test(
      'of the command line and dev_dependencies come, go and change',
      () async {
        final host = await OldHost.build();
        // archive goes, and posix with it; yaml_edit comes.
        await host.upgradePatcher(
          dependencies: ['flutter', 'crypto', 'args', 'yaml_edit'],
        );
        await host.change('args', version: '2.7.0');
        host
          ..drop('archive')
          ..drop('posix');
        await host.resolve(
          const Package('yaml_edit', '2.2.0', {'lib/yaml_edit.dart': '//'}),
        );
        await host.change('lints', version: '6.0.0');
        await host.resolve(
          const Package('mocks', '1.0.0', {'lib/mocks.dart': '//'}),
        );
        await expectLater(host.patch(), refuses('PATCH_NO_CHANGES'));
        await host.editText();
        expect(await host.patch(), patches('lean', [mainLibrary]));
      },
    );

    test(
      'an unused dependency\'s new version needs the whole tier once used',
      () async {
        final host = await OldHost.build();
        await host.change('catalog', version: '2.0.0');
        await host.editText();
        expect(await host.patch(), patches('lean', [mainLibrary]));
        await host.editText("import 'package:catalog/catalog.dart';");
        expect(await host.patch(), containsPair('tier', 'whole'));
      },
    );

    test('a pinned one is refused however the app names it', () async {
      final host = await OldHost.build();
      await host.change('args', version: '2.7.0');
      for (final directive in [
        "import 'package:args/args.dart';",
        'export "package:args/args.dart" show ArgParser;',
        "import 'package:flutter/material.dart'\n"
            "    if (dart.library.io) 'package:args/args.dart';",
      ]) {
        await host.editText(directive);
        await expectLater(
          host.patch(),
          refuses('PATCH_PINNED_PACKAGE_CHANGED'),
          reason: directive,
        );
      }
      // Through a library of the app that is itself new.
      await host.editText("import 'options.dart';");
      await host.edit('lib/options.dart', "import 'package:args/args.dart';");
      await expectLater(host.patch(), refuses('PATCH_PINNED_PACKAGE_CHANGED'));
    });

    test('a pinned one is refused when only carried packages use it', () async {
      final host = await OldHost.build();
      await host.change('args', version: '2.7.0');
      await host.change(
        'catalog',
        version: '2.0.0',
        files: {'lib/catalog.dart': "import 'package:args/args.dart';"},
      );
      await host.change(
        'greeter',
        version: '2.0.0',
        files: {'lib/greeter.dart': "import 'package:catalog/catalog.dart';"},
      );
      await expectLater(host.patch(), refuses('PATCH_PINNED_PACKAGE_CHANGED'));
    });
  });

  group('beside an upgrade it is still refused', () {
    test('to change the application\'s native code', () async {
      for (final strategy in ['bytecode', 'so']) {
        final host = await OldHost.build(strategy: strategy);
        await host.upgradePatcher();
        await host.edit(activity, '// changed');
        await expectLater(
          host.patch(),
          refuses('PATCH_NATIVE_CHANGE'),
          reason: strategy,
        );
      }
    });

    test('to change a native package, its Dart code used or not', () async {
      const kotlin = 'android/src/main/kotlin/Plugin.kt';
      final changes = <String, Future<void> Function(OldHost)>{
        'the version of a plugin': (h) =>
            h.change('flutter_patcher_camera', version: '1.0.1'),
        'a plugin\'s native file': (h) =>
            h.change('flutter_patcher_camera', files: {kotlin: '// changed'}),
        'the version of a plugin only its native code runs of': (h) =>
            h.change('sensors', version: '1.0.1'),
        'the native file of such a plugin': (h) =>
            h.change('sensors', files: {kotlin: '// changed'}),
        'a build hook': (h) =>
            h.change('native_db', files: {'hook/build.dart': '// changed'}),
        'a plugin gone': (h) async => h.drop('sensors'),
      };
      // An SO patch carries every plugin's Dart code.
      final dart = {
        'a plugin\'s Dart code': (OldHost h) => h.change(
          'flutter_patcher_camera',
          files: {'lib/flutter_patcher_camera.dart': '// changed'},
        ),
      };
      for (final strategy in ['bytecode', 'so']) {
        final host = await OldHost.build(strategy: strategy);
        for (final change in {
          ...changes,
          if (strategy == 'bytecode') ...dart,
        }.entries) {
          await host.restore();
          await host.upgradePatcher();
          await change.value(host);
          await host.editText();
          await expectLater(
            host.patch(),
            refuses('PATCH_NATIVE_CHANGE'),
            reason: '$strategy: ${change.key}',
          );
        }
      }
    });

    test('to add a native package', () async {
      final host = await OldHost.build();
      for (final (added, directive) in [
        // The new APK's native code, whether Dart code uses it or not.
        (
          const Package('torch', '1.0.0', {
            'lib/torch.dart': '//',
          }, 'flutter:\n  plugin:\n    platforms: {android: {}}\n'),
          '',
        ),
        (
          const Package('torch', '1.0.0', {
            'lib/torch.dart': '//',
            'hook/build.dart': '//',
          }),
          '',
        ),
        (
          const Package('torch', '1.0.0', {
            'lib/torch.dart': "import 'dart:ffi';",
          }),
          "import 'package:torch/torch.dart';",
        ),
      ]) {
        await host.restore();
        await host.upgradePatcher();
        await host.addDependency('torch');
        await host.resolve(added);
        await host.editText(directive);
        await expectLater(
          host.patch(),
          refuses('PATCH_NATIVE_CHANGE'),
          reason: '${added.files} ${added.spec}',
        );
      }
    });

    test('to change a pinned package the app uses', () async {
      final host = await OldHost.build();
      await host.upgradePatcher();
      await host.change(
        'crypto',
        version: '3.0.7',
        files: {'lib/crypto.dart': '// 3.0.7'},
      );
      // Only flutter_patcher uses it, and the host keeps both.
      await expectLater(host.patch(), refuses('PATCH_NO_CHANGES'));
      await host.editText("import 'package:crypto/crypto.dart';");
      await expectLater(host.patch(), refuses('PATCH_PINNED_PACKAGE_CHANGED'));
    });
  });

  // The compile runs beside the asset bundle and usually ends first.
  test('code this host cannot have is a compile failure', () async {
    final host = await OldHost.build();
    await host.editText('final broken = notInThisHost;');
    await expectLater(host.patch(), refuses('PATCH_COMPILE_FAILED'));
  });

  test('a record the host lacks never reads as unchanged', () async {
    // Every library of the app no host has counts as new.
    var host = await OldHost.build(lacking: {'dart_files'});
    await host.editText();
    expect(
      await host.patch(),
      patches('lean', [mainLibrary, 'package:app/idle.dart']),
    );
    // Without the pins, what the whole tier may carry is unknown.
    host = await OldHost.build(lacking: {'pinned_packages'});
    await host.change('greeter', files: {'lib/greeter.dart': '// fixed'});
    await expectLater(host.patch(), refuses('PATCH_BASELINE_INCOMPATIBLE'));
    // A plugin the records do not name may not be in the host.
    host = await OldHost.build(lacking: {'sensors'});
    await host.editText();
    await expectLater(host.patch(), refuses('PATCH_NATIVE_CHANGE'));
  });

  group('--source-positions', () {
    const code = 'PATCH_SOURCE_POSITIONS_UNSUPPORTED';

    test('warns when the host\'s tools have none, and still patches', () async {
      final host = await OldHost.build();
      await host.editText();
      final report = await host.patch(
        sourcePositions: true,
        toolsHavePositions: false,
      );
      expect(report, patches('lean', [mainLibrary]));
      expect(warnings(report), [code]);
    });

    test('is silent with tools that have them, or when not asked', () async {
      final host = await OldHost.build();
      await host.editText();
      expect(warnings(await host.patch(sourcePositions: true)), isEmpty);
      expect(warnings(await host.patch(toolsHavePositions: false)), isEmpty);
    });
  });
}
