import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import 'core.dart';
import 'sdk/host.dart';
import 'sdk/environment.dart';
import 'baseline/manifest.dart' show verifyPlatform;
import 'baseline/repository.dart';
import 'baseline/store.dart';
import 'build/defines.dart';
import 'build/host_policy.dart';
import 'keys/keyring.dart';
import 'project.dart';
import 'publish/seal.dart';
import '../patch_file.dart';
import 'patch/outputs.dart';
import 'patch/package.dart' show newModuleId;
import 'patch/pipeline.dart';
import 'patch/summary.dart';
import 'toolchain.dart';

/// `patch`: the patch layer makes a draft from the source and the host's
/// baseline, never touching a key; this command then seals it as the file
/// devices take, signing it when the host trusts a key this machine has.
/// With `--withdraw` it seals a withdrawal of the host instead.
Future<int> patchCommand(ArgResults args) async {
  RandomAccessFile? lock;
  try {
    require(
      args.rest.length == 1 &&
          const ['android', 'ios'].contains(args.rest.single),
      'USAGE_ERROR',
      'Use patch android or patch ios',
    );
    // iOS patches compile Dart only, so every supported host makes them.
    final platform = args.rest.single;

    requireSupportedHost(target: platform);
    final withdraw = args['withdraw'] == true;
    require(
      !withdraw ||
          !(args.wasParsed('target') ||
              args.wasParsed('assets') ||
              args.wasParsed('source-positions') ||
              args.wasParsed('dart-define') ||
              args.wasParsed('dart-define-from-file')),
      'USAGE_ERROR',
      'patch --withdraw compiles nothing; drop --target, --assets, '
          '--source-positions and the defines.',
    );
    final defines = await readDefines(
      args.multiOption('dart-define-from-file'),
      args.multiOption('dart-define'),
      'PATCH_CONFIG_INVALID',
    );

    final cache = managedCache(args['cache-dir'] as String?);
    await rejectLinks(cache);
    await Directory(cache).create(recursive: true);
    final commands = Commands(cache);
    final offline = args['offline'] == true;
    final project = p.absolute(
      args['project'] as String? ?? Directory.current.path,
    );
    final config = await ProjectConfig.load(project);
    final flavor = args['flavor'] as String? ?? 'default';
    // The host this patch is for: by default the build this project builds.
    final versionCode =
        args['version-code'] as String? ?? await buildNumber(project);
    final abi = platform == 'ios' ? 'ios-arm64' : 'arm64-v8a';
    lock = await lockCache(cache);
    final baselines = BaselineRepository(
      p.join(cache, 'baselines'),
      offline
          ? null
          : BaselineStore.open(
              Uri.parse(
                args['baseline-store'] as String? ?? config.baselineStore,
              ),
              commands,
            ),
    );
    final resolved = await baselines.resolve(
      flavor,
      versionCode,
      abi: abi,
      expectedFingerprint: args['fingerprint'] as String?,
    );
    final output = p.absolute(
      args['out'] as String? ??
          p.join(
            patchOutputsRoot(project),
            DateTime.now().microsecondsSinceEpoch.toString(),
          ),
    );
    if (withdraw) {
      final policy = await hostPolicyOf(resolved);
      final result = await writeWithdrawal(output, {
        'status': 'withdrawal_created',
        'scope': hostScope(policy, resolved.fingerprint),
        'patch_key': policy.patchKey,
        'platform': platform,
        'abi': abi,
        'strategy': resolved.strategy,
        'fingerprint': resolved.fingerprint,
      }, config);
      await _report(args, result);
      return 0;
    }
    final sdk = await selectHostSdk(
      args,
      cache,
      commands,
      version: resolved.compile['flutter_version'] as String,
      engine: resolved.compile['engine_commit'] as String,
    );
    trace('identify sdk');
    final request = PatchRequest(
      project: project,
      fingerprint: args['fingerprint'] as String?,
      flavor: flavor,

      output: output,

      // The compiler needs a module identity, not a publication sequence.
      moduleId: newModuleId(),
      minBuild: int.tryParse(versionCode) ?? -1,

      target: args.wasParsed('target') ? args['target'] as String : null,
      defines: defines,
      assets: (args['assets'] as List).cast<String>(),
      platform: platform,
      offline: offline,
      sourcePositions: args['source-positions'] == true,
      relock: p.isWithin(cache, sdk.root),
    );
    await request.validate();
    // A patch uses the releases its host was built with, never newer ones,
    // but for a tools release the index replaces.
    final store = openArtifacts(args, cache, Downloads(offline: offline));
    await store.selectBuilt(builtWith(resolved), sdk.version);
    // The Android engine serves only SO rebuilds; an iOS patch needs none.
    final engine = platform == 'android'
        ? await store.obtain('engine', sdk)
        : null;
    await store.obtain('tools', sdk);
    trace('artifacts');
    final managed = await EnvironmentBuilder(
      cache,
      commands,
      offline: offline,
    ).prepare(sdk, store, android: engine);
    if (resolved.strategy != 'so') {
      await verifyPlatform(resolved.compile, sdk.root);
    }
    trace('managed sdk');
    final result =
        await PatchPipeline(
          commands,
          sdk,
          managed,
          store.tools(sdk),
          cache,
          baselines,
          engine: engine,
        ).patch(
          request,
          resolved,
          seal: (dir, report) => sealOutput(dir, report, config),
        );
    for (final warning in result['warnings'] as List? ?? const []) {
      stderr.writeln('WARNING: ${warning['code']}: ${warning['message']}');
    }
    await _report(args, located(result));
    return 0;
  } catch (error) {
    final failure = error is Failure
        ? error
        : unexpectedFailure('PATCH_FAILED', 'Patch', error);
    stderr.writeln(
      _forPerson(args, stderr)
          ? '$failure'
          : jsonEncode({
              'command': 'patch',
              'status': 'failed',
              'code': failure.code,
              'message': failure.message,
              if (failure is PatchFailure) 'details': failure.details,
            }),
    );
    return 2;
  } finally {
    if (lock != null) {
      await lock.unlock();
      await lock.close();
    }
  }
}

/// A person reads a terminal; anything else, or `--json`, gets JSON.
bool _forPerson(ArgResults args, Stdout out) =>
    args['json'] != true && stdioType(out) == StdioType.terminal;

Future<void> _report(ArgResults args, Map<String, Object?> result) async =>
    stdout.writeln(
      _forPerson(args, stdout)
          ? await patchSummary(result)
          : jsonEncode({'command': 'patch', ...result}),
    );

/// Seals the draft in [dir], or the withdrawal [report] is, numbered now, as
/// `<dir>/<fileName>`, signing it when the host trusts a key. A host that
/// trusts a key this machine lacks gets no file here: publish makes it on a
/// machine that has the key.
Future<Map<String, Object?>> sealOutput(
  String dir,
  Map<String, Object?> report,
  ProjectConfig config,
) async {
  final key = report['patch_key'] as String;
  final scope = Map<String, String>.from(report['scope'] as Map);
  final ring = key == '-' ? null : Keyring(key, command: config.signingCommand);
  if (ring != null && await ring.describe() == 'none') {
    return {
      'file': null,
      'notice':
          'This host accepts only files signed by its patch key, which this '
          'machine does not have: `flutter_patcher keys import` it here and '
          'patch again, or run `flutter_patcher publish --patch` with this '
          'output where it is.',
    };
  }
  final seq = sequenceNow();
  final bytes = await sealOutputFile(
    dir,
    scope['fingerprint']!,
    withdrawal: report['status'] == 'withdrawal_created',
    signer: await ring?.signer(),
    seq: seq,
  );
  final name = patchFileName(scope);
  await File(p.join(dir, name)).writeAsBytes(bytes, flush: true);
  return {
    'file': name,
    'seq': seq,
    'sealed_at': DateTime.fromMillisecondsSinceEpoch(
      seq * 1000,
      isUtc: true,
    ).toIso8601String(),
    'signed': ring != null,
  };
}

/// Writes the withdrawal [report] describes as the new output [output].
Future<Map<String, Object?>> writeWithdrawal(
  String output,
  Map<String, Object?> report,
  ProjectConfig config,
) async {
  await rejectLinks(output);
  require(
    await FileSystemEntity.type(output, followLinks: false) ==
        FileSystemEntityType.notFound,
    'PATCH_CONFIG_INVALID',
    '$output already exists',
  );
  final pending = temporaryName(output);
  await Directory(pending).create(recursive: true);
  await writeObject(p.join(pending, 'patch.json'), report);
  final sealed = await sealOutput(pending, report, config);
  await Directory(pending).renameRetry(output);
  return located({...report, 'output': output, ...sealed});
}

/// [result] with its file named by its full path.
Map<String, Object?> located(Map<String, Object?> result) => {
  ...result,
  if (result['file'] case final String name)
    'file': p.join(result['output'] as String, name),
};
