import 'package:path/path.dart' as p;

import 'dart:io';

import 'package:test/test.dart';
import 'package:flutter_patcher/src/cli/cli.dart';
import 'package:flutter_patcher/src/cli/core.dart';
import 'package:flutter_patcher/src/cli/toolchain.dart';

/// Starts nothing: a patch must find a cached Flutter without it.
class NoCommands extends Commands {
  NoCommands(super.cache);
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
  }) async => throw Failure('SDK_NOT_READY', 'started $executable');
}

void main() {
  late Directory cache;
  setUp(() async {
    cache = await Directory.systemTemp.createTemp('host-sdk-');
    await writeObject(
      p.join(cache.path, 'flutter/3.47.2/.flutter-patcher-sdk.json'),
      {
        'flutter_version': '3.47.2',
        'engine_commit': 'a' * 40,
        'dart_version': '3.13.2',
        'framework_commit': 'b' * 40,
        'checkout_eol': 'lf',
      },
    );
  });
  tearDown(() => cache.delete(recursive: true));

  Future<String> select(
    String version, {
    String engine = 'a',
    List<String> options = const [],
  }) async => (await selectHostSdk(
    parser().parse(['patch', 'android', '--offline', ...options]).command!,
    cache.path,
    NoCommands(cache.path),
    version: version,
    engine: engine * 40,
  )).root;

  Matcher fails(String code) =>
      throwsA(isA<Failure>().having((f) => f.code, 'code', code));

  test('a patch takes the cached Flutter of its host', () async {
    expect(await select('3.47.2'), p.join(cache.path, 'flutter', '3.47.2'));
  });

  test(
    'never another version, engine or a chosen SDK that is neither',
    () async {
      await expectLater(select('3.47.3'), fails('SDK_NOT_READY'));
      await expectLater(select('3.47.2', engine: 'c'), fails('SDK_NOT_READY'));
      // One the user names is never passed over in silence.
      await expectLater(
        select('3.47.2', options: ['--flutter-sdk', cache.path]),
        fails('SDK_NOT_READY'),
      );
    },
  );
}
