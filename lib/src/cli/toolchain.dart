import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import 'core.dart';
import 'sdk/artifacts.dart';
import 'sdk/environment.dart';

// What build, patch and doctor each start with.

/// Waits until no other command uses the managed [cache], and holds it. The
/// name of the file is shared with every earlier version.
Future<RandomAccessFile> lockCache(String cache) =>
    lockFile(p.join(cache, 'doctor.lock'));

/// The stock Flutter SDK `--flutter-sdk` or PATH selects.
Future<SdkIdentity> selectSdk(
  ArgResults args,
  String cache,
  Commands commands,
) async {
  final sdk = await identify(
    await Directory(findFlutter(args['flutter-sdk'] as String?))
        .resolveSymbolicLinks(),
    commands,
  );
  require(
    sdk.root != p.join(cache, 'flutter', sdk.version),
    'CONFIG_INVALID',
    'Select your stock Flutter SDK, not the copy flutter_patcher manages.',
  );
  return sdk;
}

/// The Flutter a patch of a host compiles with: always the [version] with
/// [engine] that built the host. The one `--flutter-sdk` names must be it;
/// one on PATH is used when it is, and a managed copy otherwise.
Future<SdkIdentity> selectHostSdk(
  ArgResults args,
  String cache,
  Commands commands, {
  required String version,
  required String engine,
}) async {
  final chosen = args['flutter-sdk'] != null;
  try {
    final sdk = await selectSdk(args, cache, commands);
    if (sdk.version == version && sdk.engine == engine) return sdk;
    require(
      !chosen,
      'PATCH_BASELINE_INCOMPATIBLE',
      'The released app was built with Flutter $version, not ${sdk.version}; '
          'drop --flutter-sdk to use the right one.',
    );
  } on Failure {
    if (chosen) rethrow;
  }
  return EnvironmentBuilder(
    cache,
    commands,
    offline: args['offline'] == true,
  ).managedSdk(version, engine);
}

ArtifactStore openArtifacts(
  ArgResults args,
  String cache,
  Downloads downloads,
) => ArtifactStore(
  cache,
  Uri.parse(args['artifacts-url'] as String),
  Uri.parse(args['index-url'] as String),
  downloads,
);
