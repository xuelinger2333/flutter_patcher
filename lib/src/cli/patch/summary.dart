import 'dart:io';

/// What `patch` tells a person: the patch, why it is that large, and what to
/// do next. Scripts read the JSON [result] this is made from.
Future<String> patchSummary(Map<String, Object?> result) async {
  final file = result['file'] as String?;
  final scope = result['scope'] as Map;
  final flavor = scope['flavor'] == 'default' ? '' : ' ${scope['flavor']}';
  final host =
      '${result['platform'] == 'ios' ? 'iOS' : 'Android'}$flavor '
      'build ${scope['version_code']}';
  if (result['status'] == 'withdrawal_created') {
    return [
      'Withdrawal created for $host: devices that apply it drop their patch.',
      ..._ending(file, result),
    ].join('\n');
  }
  final bytes = file == null
      ? result['bytes'] as int
      : await File(file).length();
  final resources = result['resource_bytes'] as int? ?? 0;
  return [
    'Patch created: ${size(bytes)} for $host',
    if (resources > 0)
      '  Assets and fonts take ${size(resources)} of it before compression.',
    if ((result['upgrade'] as Map?)?['message'] case final String why)
      '  Why this size: $why',
    ..._ending(file, result),
  ].join('\n');
}

List<String> _ending(String? file, Map<String, Object?> result) => [
  if (file == null) ...[
    '  Not ready to deliver: ${result['notice']}',
    '  Output: ${result['output']}',
  ] else ...[
    '  File: $file',
    'Next: `flutter_patcher serve` tries it on a phone, '
        '`flutter_patcher publish` releases it.',
  ],
];

/// [bytes] as a person reads them.
String size(int bytes) => bytes < 1024 * 1024
    ? '${(bytes / 1024).toStringAsFixed(1)} KB'
    : '${(bytes / 1048576).toStringAsFixed(1)} MB';

/// Why a patch carries [packages]: it changes the dependencies [changed], or
/// uses code of [missing] that the host does not have.
String carriedReason(
  Set<String> packages, {
  Set<String> changed = const {},
  Set<String> missing = const {},
}) {
  String list(Iterable<String> names) {
    final sorted = names.toList()..sort();
    return sorted.length > 3
        ? '${sorted.take(3).join(', ')} and ${sorted.length - 3} more'
        : sorted.join(', ');
  }

  final cause = changed.isNotEmpty
      ? '${list(changed)} changed since the release'
      : 'the patch uses code of '
            '${missing.isEmpty ? 'its dependencies' : list(missing)} that the '
            'installed app does not have';
  return packages.isEmpty
      ? '$cause.'
      : '$cause, so it carries ${packages.length} '
            '${packages.length == 1 ? 'package' : 'packages'}: '
            '${list(packages)}.';
}
