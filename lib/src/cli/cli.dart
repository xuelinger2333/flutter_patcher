import 'dart:io';

import 'package:args/args.dart';

import 'core.dart';
import 'baseline/command.dart';
import 'build/command.dart';
import 'build/defines.dart' show forwardedOptions, unknownBuildOption;
import 'build/ios.dart' show iosExportMethods;
import 'doctor_command.dart';
import 'init_command.dart';
import 'patch_command.dart';
import 'keys/command.dart';
import 'publish/command.dart';
import 'serve/command.dart';
import 'version.dart';

const releaseBase =
    'https://github.com/xuelinger2333/flutter_patcher_artifacts/releases/download';
const releaseIndex =
    'https://raw.githubusercontent.com/xuelinger2333/flutter_patcher_artifacts/main/index.json';

/// The options build, patch and doctor share. An option [own] does not name
/// is taken as before, for scripts that pass it, but not listed in the help.
ArgParser environmentOptions(Set<String> own) => ArgParser()
  ..addFlag('help', abbr: 'h', negatable: false)
  ..addFlag(
    'json',
    negatable: false,
    hide: !own.contains('json'),
    help: 'Print JSON, also to a terminal.',
  )
  ..addFlag(
    'offline',
    negatable: false,
    help: 'Use verified local caches only.',
  )
  ..addOption(
    'flutter-sdk',
    help: 'Select the Flutter SDK; defaults to Flutter on PATH.',
  )
  ..addOption(
    'cache-dir',
    help: 'Managed directory under ~/.flutter_patcher or .dart_tool/flutter_patcher.',
  )
  ..addOption(
    'artifacts-url',
    defaultsTo: releaseBase,
    hide: true,
    help: 'Maintainer/test override for the release download base.',
  )
  ..addOption(
    'index-url',
    defaultsTo: releaseIndex,
    hide: true,
    help: 'Maintainer/test override for the artifact release index.',
  )
  ..addOption(
    'public-key',
    hide: !own.contains('public-key'),
    help: 'Signing public key file to check.',
  )
  ..addOption(
    'baseline-store',
    help:
        'Where baselines are kept: file://, s3:// or HTTPS; defaults to '
        'baseline_store in flutter_patcher.yaml.',
  )
  ..addOption(
    'baseline',
    hide: !own.contains('baseline'),
    help: 'Extracted baseline (compile or release object) to check in full.',
  )
  ..addOption(
    'version-code',
    help: 'Build number; defaults to the one in pubspec.yaml.',
  )
  ..addOption('flavor', help: 'Flavor; defaults to "default".')
  ..addOption(
    'apk',
    hide: !own.contains('apk'),
    help: 'APK or app bundle (.aab) whose engine to check.',
  );

/// The define options of `flutter build`, which build and patch take too.
void _defineOptions(ArgParser parser, String help) => parser
  ..addMultiOption(
    'dart-define',
    abbr: 'D',
    splitCommas: false,
    valueHelp: 'KEY=VALUE',
    help: help,
  )
  ..addMultiOption(
    'dart-define-from-file',
    splitCommas: false,
    valueHelp: 'file.json|.env',
    help: 'A JSON or .env file of defines; --dart-define wins over it.',
  );

ArgParser parser() {
  final patch = environmentOptions(const {'json'})
    ..addFlag(
      'withdraw',
      negatable: false,
      help:
          'Write a withdrawal of the host instead of a patch: devices that '
          'apply it drop their patch and run the installed version.',
    )
    ..addOption(
      'project',
      help: 'Application directory; default the current one.',
    )
    ..addOption(
      'target',
      defaultsTo: 'lib/main.dart',
      help: 'Entry file; must be the one the host was built with.',
    )
    ..addOption('out', help: 'New directory for the patch and its report.')
    ..addOption(
      'fingerprint',
      hide: true,
      help: 'Optional; must match the release.',
    )
    ..addMultiOption(
      'assets',
      help: 'Asset keys to override; omitted selects changed assets.',
    )
    ..addFlag(
      'source-positions',
      negatable: false,
      help:
          'Stack traces of patched code show line numbers; the patch is '
          'larger. Bytecode hosts only: an SO patch always has them.',
    );
  _defineOptions(
    patch,
    'A define this patch changes or adds; every other define is the '
    'host\'s.',
  );
  final build = environmentOptions(const {})
    ..addOption(
      'host-policy',
      help:
          'Advanced: a host policy file instead of the one built from the '
          'project, its keys and the options below.',
    )
    ..addOption(
      'strategy',
      allowed: ['bytecode', 'so'],
      help: 'Android host kind; default bytecode. iOS hosts are bytecode.',
    )
    ..addOption('channel', help: 'Publication channel; default production.')
    ..addOption(
      'application-id',
      help: 'When the Gradle or Xcode project does not name exactly one.',
    )
    ..addOption(
      'project',
      help: 'Application source directory; builds use an isolated copy.',
    )
    ..addOption(
      'target',
      defaultsTo: 'lib/main.dart',
      help: 'Entry file of the app.',
    )
    ..addOption('out', help: 'New APK, AAB or IPA and report output directory.')
    ..addOption(
      'export-method',
      allowed: iosExportMethods,
      help: 'iOS only: passed to flutter build ipa (default app-store).',
    );
  _defineOptions(
    build,
    'A compile-time constant, as for flutter build; a patch may change it.',
  );
  build.addFlag(
    'tree-shake-icons',
    defaultsTo: true,
    help:
        'With --no-tree-shake-icons the host carries its icon fonts whole, '
        'so its code may build IconData at run time (code points from a '
        'server); the host is larger. Its patches follow it.',
  );
  forwardedOptions(build);
  final doctor =
      environmentOptions(const {'json', 'public-key', 'baseline', 'apk'})
        ..addOption(
          'project',
          help: 'Optional application directory whose patch key is checked.',
        );
  return ArgParser()
    ..addFlag('help', abbr: 'h', negatable: false)
    ..addFlag('version', negatable: false)
    ..addCommand('doctor', doctor)
    ..addCommand('build', build)
    ..addCommand('patch', patch)
    ..addCommand('publish', publishOptions())
    ..addCommand('serve', serveOptions())
    ..addCommand('baseline', baselineOptions())
    ..addCommand('init', initOptions())
    ..addCommand('keys', keysOptions());
}

/// How each command is used and what it is for, as the help shows them.
const commands = {
  'init': ('init', 'Prepare a project once: its configuration and patch key.'),
  'build': (
    'build android|appbundle|ios [options]',
    'Build the app to release; phones with it can take patches.',
  ),
  'patch': (
    'patch android|ios [options]',
    'Make a patch for a released app from the current code.',
  ),
  'serve': ('serve', 'Offer the newest patches to a connected phone to try.'),
  'publish': (
    'publish [options]',
    'Write a patch to the configured store, or withdraw one.',
  ),
  'keys': (
    'keys export|import|status [options]',
    'Move the signing key to another computer or CI.',
  ),
  'doctor': (
    'doctor [options]',
    'Check that this computer can build and patch.',
  ),
  'baseline': (
    'baseline [options]',
    'Advanced: save, fetch or verify the records patches are made from.',
  ),
};

final commandList = [
  'Usage: flutter_patcher <command> [options]',
  '',
  for (final MapEntry(key: name, value: (_, purpose)) in commands.entries)
    'flutter_patcher ${name.padRight(10)}$purpose',
  '',
  'flutter_patcher <command> --help lists the options of a command.',
].join('\n');

/// [arguments] parsed by [parser]. A `--` is no argument: build takes
/// every option it passes on to `flutter build` itself. An option build does
/// not take fails with why ([unknownBuildOption]).
ArgResults parseArguments(ArgParser parser, List<String> arguments) {
  try {
    return parser.parse([
      for (final argument in arguments)
        if (argument != '--') argument,
    ]);
  } on ArgParserException catch (error) {
    final name = error.argumentName;
    if (error.commands.firstOrNull == 'build' &&
        name != null &&
        error.message.startsWith('Could not find an option')) {
      throw Failure('BUILD_CONFIG_INVALID', unknownBuildOption(name));
    }
    rethrow;
  }
}

Future<int> runCli(List<String> arguments) async {
  final args = parser();
  ArgResults parsed;
  try {
    parsed = parseArguments(args, arguments);
    require(
      parsed.rest.isEmpty,
      'USAGE_ERROR',
      'Unexpected positional arguments.',
    );
    if (parsed['version'] == true) {
      stdout.writeln('flutter_patcher $packageVersion');
      return 0;
    }
    if (parsed['help'] == true || parsed.command == null) {
      stdout.writeln(commandList);
      return 0;
    }
    if (parsed.command!['help'] == true) {
      final (usage, purpose) = commands[parsed.command!.name]!;
      stdout.writeln(
        '$purpose\n\nUsage: flutter_patcher $usage\n\n'
        '${args.commands[parsed.command!.name]!.usage}',
      );
      return 0;
    }
    if (parsed.command!.name == 'build') {
      return await buildCommand(parsed.command!);
    }
    if (parsed.command!.name == 'keys') {
      try {
        return await keysCommand(parsed.command!);
      } on IOException {
        throw Failure(
          'KEYS_IO_ERROR',
          'Key initialization failed; check output permissions and required local tools.',
        );
      }
    }
    if (parsed.command!.name == 'init') {
      try {
        return await initCommand(parsed.command!);
      } on IOException {
        throw Failure(
          'KEYS_IO_ERROR',
          'Initialization failed; check the permissions of the project and '
              'of ~/.flutter_patcher.',
        );
      }
    }
    if (parsed.command!.name == 'patch') {
      return await patchCommand(parsed.command!);
    }
    if (parsed.command!.name == 'serve') {
      return await serveCommand(parsed.command!);
    }
    if (parsed.command!.name == 'publish') {
      try {
        return await publishCommand(parsed.command!);
      } on Failure {
        rethrow;
      } catch (_) {
        throw Failure(
          'PUBLISH_FAILED',
          'Publication failed; check the configuration and the store.',
        );
      }
    }
    require(
      parsed.rest.isEmpty && parsed.command!.rest.isEmpty,
      'USAGE_ERROR',
      'Unexpected positional arguments.',
    );
    if (parsed.command!.name == 'baseline') {
      return await baselineCommand(parsed.command!);
    }
    return await doctorCommand(parsed.command!);
  } on FormatException catch (error) {
    stderr.writeln('USAGE_ERROR: ${error.message}');
    return 2;
  } on Failure catch (error) {
    stderr.writeln(error);
    return 2;
  }
}
