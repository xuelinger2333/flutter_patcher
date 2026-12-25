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
