import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_patcher/flutter_patcher.dart';
import 'package:flutter_patcher/src/bootstrap/runner.dart';
import 'package:flutter_patcher/src/bootstrap/transport.dart';
import 'package:flutter_test/flutter_test.dart';

/// An SO patch replaces a host's Dart code and keeps its native code, so
/// today's Dart code runs on the native side of every host since 1.1.0,
/// whose contract channel_1.1.0.json is. That file never changes.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Map<String, dynamic> read(String name) =>
      jsonDecode(File('test/contract/$name').readAsStringSync())
          as Map<String, dynamic>;
  final old = read('channel_1.1.0.json'), now = read('channel.json');
  Map<String, String> arguments(Map contract, String method) =>
      Map<String, String>.from(
        ((contract['methods'] as Map)[method] as Map)['args'] as Map,
      );

  /// `name: Type` of every field a description of a reply names.
  Set<String> fields(Map contract, String method) => {
    for (final m in RegExp(r'\w+: [\w<>]+(?:, \w+>+)?\??').allMatches(
      ((contract['methods'] as Map)[method] as Map)['returns'] as String,
    ))
      m.group(0)!,
  };

  test('the channel only gains optional parts', () {
    expect(now['channel'], old['channel']);
    expect(now['events'], old['events']);
    for (final list in [
      'channel_errors',
      'apply_errors',
      'boot_statuses',
      'progress_phases',
    ]) {
      expect(now[list], containsAll(old[list] as List), reason: list);
    }
    final methods = now['methods'] as Map;
    expect(methods.keys, containsAll((old['methods'] as Map).keys));
    for (final method in methods.keys.cast<String>()) {
      if (!(old['methods'] as Map).containsKey(method)) {
        expect(
          methods[method],
          containsPair('optional', true),
          reason:
              'Native code of earlier hosts has no $method: Dart code must '
              'do without it, and its contract say "optional": true.',
        );
        continue;
      }
      final before = arguments(old, method), after = arguments(now, method);
      for (final e in before.entries) {
        expect(after[e.key], e.value, reason: '$method(${e.key})');
      }
      for (final e in after.entries) {
        expect(
          before.containsKey(e.key) || e.value.contains('?'),
          isTrue,
          reason: '$method(${e.key}): earlier native code ignores it',
        );
      }
      final had = fields(old, method), has = fields(now, method);
      expect(has, containsAll(had), reason: '$method returns');
      expect(
        has.difference(had).every((field) => field.endsWith('?')),
        isTrue,
        reason: '$method returns $has: earlier native code sends only $had',
      );
    }
  });

  test('the Dart code runs on the native code of 1.1.0', () async {
    final called = <String>{};
    final wrong = <String>[];
    var installs = true;
    bool isA(Object? value, String type) => switch (type.split(' ').first) {
      'String' => value is String,
      'int' => value is int,
      'bool' => value is bool,
      'Uint8List' => value is Uint8List,
      'List<String>' => value is List && value.every((v) => v is String),
      final other when other.endsWith('?') =>
        value == null || isA(value, other.substring(0, other.length - 1)),
      final other => fail('Unknown type in the contract: $other'),
    };
    // What 1.1.0 answers, and nothing it does not have.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('flutter_patcher'), (
          call,
        ) async {
          if (!(old['methods'] as Map).containsKey(call.method)) {
            throw MissingPluginException(call.method);
          }
          called.add(call.method);
          final given = call.arguments as Map? ?? const {};
          for (final e in arguments(old, call.method).entries) {
            if (!isA(given[e.key], e.value)) {
              wrong.add('${call.method}(${e.key}: ${given[e.key]})');
            }
          }
          return switch (call.method) {
            'bootPayload' => {
              'transportVersion': 1,
              'attempt': 'attempt-1',
              'kind': 'libapp',
              'assets': {
                'a.txt': Uint8List.fromList([1]),
              },
              'fonts': <String, List<Uint8List>>{},
            },
            'backgroundPayload' => {
              'transportVersion': 1,
              'kind': 'libapp',
              'assets': <String, Uint8List>{},
              'fonts': <String, List<Uint8List>>{},
            },
            'markBooting' => true,
            'hostStrategy' => 'so',
            'patchTarget' => {
              'scope': {
                'application_id': 'com.example.app',
                'channel': 'production',
                'flavor': 'default',
                'version_code': '7',
                'abi': 'arm64-v8a',
                'fingerprint': 'ab' * 32,
                'strategy': 'so',
              },
              'signed': false,
              'acceptedSeq': 41,
            },
            'inspectPatch' => {
              'fresh': true,
              'action': 'publish',
              'seq': 42,
              'reason': null,
            },
            'applyPatchFile' =>
              installs
                  ? {
                      'ok': true,
                      'error': null,
                      'message': null,
                      'action': 'publish',
                    }
                  : {
                      'ok': false,
                      'error': 'BLACKLISTED',
                      'message': 'no',
                      'action': null,
                    },
            'currentVersion' => '42',
            'appVersionCode' => 7,
            'deviceAbi' => 'arm64-v8a',
            'lastBootDiagnostic' => {'status': 'PATCHED', 'recordedAt': 1},
            'blacklist' => [
              {'version': '40', 'reason': 'crash', 'blacklistedAt': 1},
            ],
            _ => null,
          };
        });

    // The start of a patched process, a crash of its first frame, and a
    // background engine of it.
    final installed = <String>[], logged = <Object>[];
    late Future<void> Function(Object) crash;
    late Future<void> Function() success;
    final runner = BootRunner(
      // rawPatcherCall sends the same message past the test messenger.
      call: BootstrapTransport(
        open: () => null,
        channel: const MethodChannel('flutter_patcher').invokeMethod<Object?>,
      ).call,
      assets: (assets) async => installed.addAll(assets.keys),
      fonts: (_) async {},
      observe: (failure, onSuccess) => (crash, success) = (failure, onSuccess),
      log: logged.add,
    );
    var started = false;
    await runner.run(
      original: () => started = true,
      fingerprint: 'ab' * 32,
      publicKeyBase64: '-',
    );
    await success();
    await crash(StateError('first frame'));
    await runner.background(fingerprint: 'ab' * 32, publicKeyBase64: '-');
    expect(started, isTrue);
    expect(installed, ['a.txt'], reason: '$logged');

    FlutterPatcher.debugAssumeSupported = true;
    await FlutterPatcher.init(verifyAfter: Duration.zero);
    expect(await FlutterPatcher.isAvailable, isTrue);
    final target = await FlutterPatcher.patchTarget;
    expect((target.strategy, target.acceptedSeq), ('so', 41));
    final inspection = await FlutterPatcher.inspectPatch(Uint8List(146));
    expect((inspection.fresh, inspection.seq), (true, 42));
    expect((await FlutterPatcher.applyPatchBytes([1])).ok, isTrue);
    installs = false;
    final refused = await FlutterPatcher.applyPatchBytes([1]);
    expect((refused.ok, refused.error), (false, PatchApplyError.blacklisted));
    expect(await FlutterPatcher.currentVersion, '42');
    expect(await FlutterPatcher.appVersionCode, 7);
    expect(await FlutterPatcher.deviceAbi, 'arm64-v8a');
    expect(
      (await FlutterPatcher.lastBootDiagnostic)!.status,
      PatchBootStatus.patched,
    );
    expect((await FlutterPatcher.blacklist).single.version, '40');
    await FlutterPatcher.rollback();
    await FlutterPatcher.clearBlacklist();

    expect(wrong, isEmpty, reason: 'arguments 1.1.0 does not take');
    // hostUrl is checkUpdate's, which patch_api_test.dart covers.
    expect(called, {...(old['methods'] as Map).keys}..remove('hostUrl'));
  });

  test('the bootstrap library of 1.1.0 has every function Dart looks up', () {
    final source = File('lib/src/bootstrap/transport_ffi.dart')
        .readAsStringSync()
        .replaceAll(RegExp(r'\s+'), ' ');
    expect(source, contains("DynamicLibrary.open('libpatcher_boot.so')"));
    expect(
      {
        for (final m in RegExp(
          r"lookupFunction< ?(.+?\)), .+?>\( ?'(\w+)'",
        ).allMatches(source))
          m.group(2): m.group(1),
      },
      {
        'patcher_boot_v1_available': 'Int32 Function()',
        'patcher_boot_v1_input': 'Uint64 Function(Int32)',
        'patcher_boot_v1_begin': 'Uint64 Function(Uint64)',
        'patcher_boot_v1_state': 'Int32 Function(Uint64)',
        'patcher_boot_v1_size': 'Int64 Function(Uint64)',
        'patcher_boot_v1_data': 'Pointer<Uint8> Function(Uint64)',
        'patcher_boot_v1_release': 'Int32 Function(Uint64)',
        'patcher_boot_v1_span': 'Int64 Function(Uint64, Int32)',
      },
    );
  });
}
