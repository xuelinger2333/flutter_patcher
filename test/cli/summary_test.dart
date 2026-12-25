import 'package:test/test.dart';
import 'package:flutter_patcher/src/cli/patch/summary.dart';

Map<String, Object?> result(Map<String, Object?> more) => {
  'status': 'patch_created',
  'platform': 'android',
  'scope': {'flavor': 'default', 'version_code': '7'},
  'output': '/out',
  'bytes': 3 * 1024 * 1024,
  ...more,
};

void main() {
  test(
    'a patch without a file says so and never offers to publish it',
    () async {
      final text = await patchSummary(
        result({'file': null, 'notice': 'Import the key.'}),
      );
      expect(text, contains('Not ready to deliver: Import the key.'));
      expect(text, isNot(contains('publish')));
    },
  );

  test('a large patch says why in words, not in tiers', () async {
    final why = carriedReason(
      {'dio', 'http_parser', 'mime', 'async'},
      missing: {'dio'},
    );
    final text = await patchSummary(
      result({
        'file': null,
        'notice': 'n',
        'upgrade': {'message': why},
      }),
    );
    expect(text, contains('3.0 MB for Android build 7'));
    expect(
      text,
      contains(
        'uses code of dio that the installed app does not have, so it carries '
        '4 packages: async, dio, http_parser and 1 more.',
      ),
    );
    expect(text, isNot(matches(RegExp('lean|whole|tier'))));
    expect(
      carriedReason({'dio'}, changed: {'dio'}),
      'dio changed since the release, so it carries 1 package: dio.',
    );
  });
}
