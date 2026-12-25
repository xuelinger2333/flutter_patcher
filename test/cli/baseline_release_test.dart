import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:flutter_patcher/src/cli/core.dart';
import 'package:flutter_patcher/src/cli/baseline/archive.dart';
import 'package:flutter_patcher/src/cli/baseline/repository.dart';
import 'package:flutter_patcher/src/cli/baseline/store.dart';
import 'package:flutter_patcher/src/cli/build/defines.dart';

import 'baseline_test.dart' as base;
import 'release_fixture.dart';

const _inputs = {
  'schema': 1,
  'target': 'lib/main_paid.dart',
  'dart_defines': {'API': 'prod'},
  'builtin_defines': {'FLUTTER_BUILD_NUMBER': '42'},
  'flutter_args': ['-Pk=v'],
};

void main() {
  final f = ReleaseFixture();
  late Directory temp;
  late String input, storePath;
  late FileBaselineStore store;
  late BaselineRepository repository;
  setUp(() async {
    await f.setUp();
    temp = f.temp;
    input = f.input;
    storePath = f.storePath;
    store = f.store;
    repository = f.repository;
  });
  tearDown(f.tearDown);
  final save = f.save, policyBuild = f.policyBuild;
  final stored = f.stored;

  group('schema 5 compile and release objects', () {
    test(
      'a rebuild differing only in volatile evidence is the same release',
      () async {
        final first = await save('42');
        expect(first['release_status'], 'created');
        final before = await stored();
        await base.writeReceipt(
          input,
          overrides: {
            'apk_sha256': 'e' * 64,
            'build_host': {'os': 'linux', 'arch': 'x64'},
            'crlf_dart_sources': ['package:app/main.dart'],
          },
        );
        final second = await save('42');
        expect(second['release_status'], 'existing');
        expect(second['compile']['status'], 'existing');
        expect(second['attestation'], {
          'object': 'apk-${'e' * 64}.json',
          'status': 'created',
        });
        final after = await stored();
        expect(after.length, before.length + 1);
        for (final name in before.keys) {
          expect(after[name], before[name], reason: name);
        }
        final attestation = await readObject(
          p.join(storePath, 'apk-${'e' * 64}.json'),
        );
        expect(
          attestation['release_manifest_sha256'],
          first['release']['manifest_sha256'],
        );
        expect(attestation['build_host'], {'os': 'linux', 'arch': 'x64'});
      },
    );

    test('a patch reads the build inputs its host recorded', () async {
      await base.writeReceipt(input, overrides: {'build_inputs': _inputs});
      await save('42');
      final fresh = BaselineRepository(p.join(temp.path, 'fresh'), store);
      final host = BuildInputs.read(
        (await fresh.resolve('prod', '42')).receipt,
        flavor: 'prod',
        target: 'lib/main.dart',
      );
      expect(host.recorded, isTrue);
      expect(host.toJson(), _inputs);
      // Other inputs are another release: its patches would inherit them.
      await base.writeReceipt(
        input,
        overrides: {
          'build_inputs': {
            ..._inputs,
            'dart_defines': {'API': 'staging'},
          },
        },
      );
      await expectLater(save('42'), fails('BASELINE_RELEASE_CONFLICT'));
    });

    test('a host built before build inputs were recorded has none', () async {
      await save('42');
      final resolved = await repository.resolve('prod', '42');
      expect(resolved.receipt.containsKey('build_inputs'), isFalse);
      final host = BuildInputs.read(
        resolved.receipt,
        flavor: 'prod',
        target: 'lib/main.dart',
      );
      expect(host.recorded, isFalse);
      expect(host.compileDefines['FLUTTER_APP_FLAVOR'], 'prod');
    });

    test('a native-only new versionCode shares one compile object', () async {
      final first = await save('42');
      await File(p.join(input, 'libapp.so')).writeAsString('native change');
      await base.writeReceipt(
        input,
        versionCode: '43',
        overrides: {
          'apk_sha256': 'e' * 64,
          'package_inputs': {
            'app': {
              'native': true,
              'native_files': {'android/x.kt': 'f' * 64},
            },
          },
        },
      );
      final second = await save('43');
      expect(second['fingerprint'], first['fingerprint']);
      expect(second['compile']['status'], 'existing');
      final names = (await stored()).keys;
      expect(names.where((n) => n.startsWith('compile-')).length, 1);
      expect(names.where((n) => n.startsWith('release-')).toSet(), {
        'release-prod-42-arm64-v8a.tar.gz',
        'release-prod-43-arm64-v8a.tar.gz',
      });
    });

    test('a different public key needs a new versionCode', () async {
      await save('42');
      await base.writeReceipt(
        input,
        overrides: {'public_key': base64Encode(List.filled(32, 2))},
      );
      await expectLater(
        save('42'),
        throwsA(
          isA<Failure>()
              .having((e) => e.code, 'code', 'BASELINE_RELEASE_CONFLICT')
              .having(
                (e) => e.message,
                'message',
                contains('receipt.public_key'),
              ),
        ),
      );
      await base.writeReceipt(
        input,
        versionCode: '43',
        overrides: {
          'public_key': base64Encode(List.filled(32, 2)),
          'apk_sha256': 'e' * 64,
        },
      );
      expect((await save('43'))['release_status'], 'created');
    });

    test(
      'compile-file drift under one fingerprint writes no release',
      () async {
        await save('42');
        await writeObject(p.join(input, 'allocate_finalized.json'), {
          'schema': 1,
          'classes': <String>[],
        });
        await base.writeReceipt(
          input,
          versionCode: '43',
          overrides: {'apk_sha256': 'e' * 64},
        );
        await expectLater(
          save('43'),
          throwsA(
            isA<Failure>()
                .having((e) => e.code, 'code', 'BASELINE_CONTENT_CONFLICT')
                .having(
                  (e) => e.message,
                  'message',
                  contains('files.allocate_finalized.json'),
                ),
          ),
        );
        expect(
          await File(p.join(storePath, 'release-prod-43-arm64-v8a.tar.gz'))
              .exists(),
          false,
        );
      },
    );

    test(
      'the receipt and host policy must match the archived release',
      () async {
        await expectLater(
          save('41'),
          throwsA(
            isA<Failure>().having(
              (e) => e.message,
              'message',
              contains('versionCode differs'),
            ),
          ),
        );
        final metadata = await policyBuild(change: {'flavor': 'other'});
        await expectLater(
          save('42', metadata: metadata),
          throwsA(
            isA<Failure>().having(
              (e) => e.message,
              'message',
              contains('Host policy differs from the archived release'),
            ),
          ),
        );
        final good = await policyBuild();
        final saved = await save('42', metadata: good);
        expect(saved['release_status'], 'created');
        final resolved = await BaselineRepository(
          p.join(temp.path, 'fresh'),
          store,
        ).resolve('prod', '42');
        expect(
          resolved.compile['host_policy_sha256'],
          good['host_policy_sha256'],
        );
        expect(
          await stored(),
          isNot(contains('release-prod-41-arm64-v8a.tar.gz')),
        );
      },
    );

    test('a release naming another compile manifest is invalid', () async {
      final saved = await save('42');
      final copy = p.join(temp.path, 'tampered');
      await Directory(copy).create();
      final cached = saved['release']['cache'] as String;
      for (final f in Directory(cached).listSync().whereType<File>()) {
        await f.copy(p.join(copy, p.basename(f.path)));
      }
      final manifest = await readObject(p.join(copy, 'release.manifest.json'));
      (manifest['compile'] as Map)['manifest_sha256'] = 'f' * 64;
      await writeObject(p.join(copy, 'release.manifest.json'), manifest);
      final object = p.join(storePath, 'release-prod-42-arm64-v8a.tar.gz');
      await File(object).delete();
      await BaselineArchive().pack(copy, object);
      await expectLater(
        BaselineRepository(
          p.join(temp.path, 'fresh'),
          store,
        ).resolve('prod', '42'),
        fails('BASELINE_INVALID'),
      );
    });

    test('resolution works offline from the cache', () async {
      final saved = await save('42');
      final offline = BaselineRepository(repository.cache, null);
      final resolved = await offline.resolve('prod', '42');
      expect(resolved.compileRoot, saved['compile']['cache']);
      expect(resolved.releaseRoot, saved['release']['cache']);
      expect(resolved.releaseSha, saved['release']['manifest_sha256']);
      await expectLater(
        offline.resolve('prod', '42', expectedFingerprint: 'a' * 64),
        fails('BASELINE_FINGERPRINT_MISMATCH'),
      );
      await expectLater(
        offline.resolve('prod', '7'),
        fails('BASELINE_NOT_FOUND'),
      );
    });
  });
}
