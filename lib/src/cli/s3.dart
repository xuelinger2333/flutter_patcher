import 'core.dart';

/// Runs `aws s3api` on the bucket of [store], with the AWS CLI's own
/// credentials: secrets never enter arguments. Throws [unavailable] when the
/// CLI cannot run; the caller judges the result of one that did.
Future<CommandResult> s3api(
  Commands commands,
  Uri store,
  String operation,
  List<String> args, {
  required Failure unavailable,
  String executable = 'aws',
}) async {
  final endpoint = commands.environment['FLUTTER_PATCHER_S3_ENDPOINT'];
  if (endpoint != null) Downloads.validateUri(Uri.parse(endpoint));
  try {
    return await commands.runResult(
      executable,
      [
        if (endpoint != null) ...['--endpoint-url', endpoint],
        's3api',
        operation,
        '--bucket',
        store.host,
        ...args,
      ],
      extraEnvironment: {'AWS_PAGER': ''},
    );
  } catch (_) {
    throw unavailable;
  }
}

/// Whether [result] says the object does not exist.
bool s3Missing(CommandResult result) =>
    result.exitCode != 0 &&
    RegExp(r'\((NoSuchKey|404)\)').hasMatch(result.stderr);
