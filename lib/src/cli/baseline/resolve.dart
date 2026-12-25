import 'dart:io';

import 'package:path/path.dart' as p;

import '../core.dart';
import 'manifest.dart';
import 'repository.dart';
import 'split.dart';

/// One release slot resolved to the directories patch compilation reads.
class ResolvedRelease {
  final String flavor, versionCode, abi, fingerprint, compileRoot, releaseRoot;

  /// Compile manifest, or an SO release's identity.
  final Map<String, dynamic> compile;

  /// release.manifest.json.
  final Map<String, dynamic> release;

  /// release_receipt.json.
  final Map<String, dynamic> receipt;
  ResolvedRelease({
    required this.flavor,
    required this.versionCode,
    required this.abi,
    required this.fingerprint,
    required this.compileRoot,
    required this.releaseRoot,
    required this.compile,
    required this.release,
    required this.receipt,
  });
  String get strategy => (release['strategy'] as String?) ?? 'bytecode';
  String get slot => releaseSlot(flavor, versionCode, abi);
  String get buildId => release['build_id'] as String;
  String get releaseSha => manifestDigest(release);
  Map<String, dynamic> get target => releaseTarget(release);
  Map<String, dynamic> get report => {
    'flavor': flavor,
    'version_code': versionCode,
    'abi': abi,
    'format': 'release',
    'release_manifest_sha256': releaseSha,
  };
}

extension ReleaseResolution on BaselineRepository {
  /// The archived release of a slot, verified against the store when one is
  /// configured.
  Future<ResolvedRelease> resolve(
    String flavor,
    String versionCode, {
    String abi = 'arm64-v8a',
    String? expectedFingerprint,
    String? sdkRoot,
  }) async {
    final slot = releaseSlot(flavor, versionCode, abi);
    final resolved = await _release(flavor, versionCode, abi, sdkRoot);
    if (resolved == null) {
      throw Failure(
        'BASELINE_NOT_FOUND',
        'No archived release-$slot; check --flavor/--version-code.',
      );
    }
    require(
      expectedFingerprint == null ||
          resolved.fingerprint == expectedFingerprint,
      'BASELINE_FINGERPRINT_MISMATCH',
      'release-$slot was built from fingerprint ${resolved.fingerprint}, not the requested one.',
    );
    return resolved;
  }

  Future<ResolvedRelease?> _release(
    String flavor,
    String versionCode,
    String abi,
    String? sdkRoot,
  ) async {
    final root = await fetchReleaseObject(flavor, versionCode, abi);
    if (root == null) return null;
    final own = await verifyReleaseObject(root);
    if (own['strategy'] == 'so') {
      final identity = Map<String, dynamic>.from(own['identity'] as Map);
      if (sdkRoot != null) {
        require(
          identity['engine_commit'] ==
              (await File(
                p.join(sdkRoot, 'bin/internal/engine.version'),
              ).readAsString()).trim(),
          'BASELINE_INVALID',
          'Selected SDK engine differs.',
        );
      }
      return ResolvedRelease(
        flavor: flavor,
        versionCode: versionCode,
        abi: abi,
        fingerprint: identity['fingerprint'] as String,
        compileRoot: root,
        releaseRoot: root,
        compile: identity,
        release: own,
        receipt: await baselineObject(p.join(root, 'release_receipt.json')),
      );
    }
    final ref = own['compile'] as Map;
    final fp = ref['fingerprint'] as String;
    final compileRoot = await fetchCompile(
      fp,
      sdkRoot: sdkRoot,
      manifestSha: ref['manifest_sha256'] as String,
    );
    final compile = await verifyCompile(
      compileRoot,
      expected: fp,
      sdkRoot: sdkRoot,
    );
    return ResolvedRelease(
      flavor: flavor,
      versionCode: versionCode,
      abi: abi,
      fingerprint: fp,
      compileRoot: compileRoot,
      releaseRoot: root,
      compile: compile,
      release: await verifyReleaseObject(
        root,
        compile: compile,
        compileRoot: compileRoot,
      ),
      receipt: await baselineObject(p.join(root, 'release_receipt.json')),
    );
  }

  /// The release binding of a slot.
  Future<Map<String, dynamic>> verifyRelease(
    String flavor,
    String versionCode, {
    String abi = 'arm64-v8a',
    String? sdkRoot,
  }) async {
    final r = await resolve(flavor, versionCode, abi: abi, sdkRoot: sdkRoot);
    require(
      r.compile['runtime_bootstrap'] != false,
      'BASELINE_NOT_RELEASE',
      'Pipeline validation baseline has no runtime bootstrap and is not a release.',
    );
    return {
      'schema': 5,
      'fingerprint': r.fingerprint,
      'flutter_version': r.compile['flutter_version'],
      'engine_commit': r.compile['engine_commit'],
      'build_id': r.buildId,
      'libapp_sha256': r.receipt['libapp_sha256'],
      if (r.strategy == 'so')
        'strategy': 'so'
      else
        'runtime_bootstrap': r.compile['runtime_bootstrap'],
      if (r.compile.containsKey('host_policy_sha256'))
        'host_policy_sha256': r.compile['host_policy_sha256'],
      'release': 'release-${r.slot}.tar.gz',
      'release_manifest_sha256': r.releaseSha,
      if (r.strategy != 'so')
        'compile_manifest_sha256': manifestDigest(r.compile),
    };
  }

  /// Re-verifies resolved directories, e.g. after a long compilation.
  Future<void> recheck(ResolvedRelease r, {String? sdkRoot}) async {
    final compile = r.strategy == 'so'
        ? null
        : await verifyCompile(
            r.compileRoot,
            expected: r.fingerprint,
            sdkRoot: sdkRoot,
          );
    final release = await verifyReleaseObject(
      r.releaseRoot,
      compile: compile,
      compileRoot: r.compileRoot,
    );
    valid(
      canonical(release) == canonical(r.release),
      'Release baseline changed while in use.',
    );
  }
}
