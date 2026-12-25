import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core.dart';

/// Rewrite URI literals only in directives, leaving runtime strings untouched.
String rewriteImports(
  String source,
  Map<String, String> names, {
  Map<String, String> relativeUriRewrites = const {},
}) {
  var directive = false, previous = 0;
  final out = StringBuffer();
  var i = 0;
  bool identifier(String c) => RegExp(r'[A-Za-z_0-9$]').hasMatch(c);
  while (i < source.length) {
    if (source.startsWith('//', i)) {
      final end = source.indexOf('\n', i);
      i = end < 0 ? source.length : end;
      continue;
    }
    if (source.startsWith('/*', i)) {
      var depth = 1;
      i += 2;
      while (i < source.length && depth > 0) {
        if (source.startsWith('/*', i)) {
          depth++;
          i += 2;
        } else if (source.startsWith('*/', i)) {
          depth--;
          i += 2;
        } else {
          i++;
        }
      }
      continue;
    }
    // Metadata on a directive (`@Deprecated('x') library;`): its name and
    // arguments are not the start of the declarations.
    if (source[i] == '@' && !directive) {
      i++;
      while (i < source.length && (identifier(source[i]) || source[i] == '.')) {
        i++;
      }
      var j = i;
      while (j < source.length && ' \t\r\n'.contains(source[j])) {
        j++;
      }
      if (j < source.length && source[j] == '(') {
        var depth = 0;
        String? quote;
        for (i = j; i < source.length; i++) {
          final c = source[i];
          if (quote != null) {
            if (c == '\\') {
              i++;
            } else if (c == quote) {
              quote = null;
            }
          } else if (c == "'" || c == '"') {
            quote = c;
          } else if (c == '(') {
            depth++;
          } else if (c == ')' && --depth == 0) {
            i++;
            break;
          }
        }
      }
      continue;
    }
    final start = i;
    final raw =
        source[i] == 'r' &&
        i + 1 < source.length &&
        ["'", '"'].contains(source[i + 1]);
    if (raw) i++;
    if (!["'", '"'].contains(source[i])) {
      if (identifier(source[i])) {
        i++;
        while (i < source.length && identifier(source[i])) {
          i++;
        }
        final word = source.substring(start, i);
        if (['import', 'export', 'part', 'library'].contains(word)) {
          directive = true;
        } else if (!directive) {
          // Directives precede declarations. Do not lex interpolation or
          // runtime expressions in the body of the library.
          break;
        }
      } else {
        if (source[i] == ';') directive = false;
        i++;
      }
      continue;
    }
    // A URI may be written as adjacent literals ('package:a' '/b.dart'),
    // which the language concatenates; rewrite the run as one literal.
    final parts = <String>[];
    String readLiteral(bool isRaw) {
      final delimiter = source.startsWith(source[i] * 3, i)
          ? source[i] * 3
          : source[i];
      i += delimiter.length;
      final begin = i;
      while (i < source.length && !source.startsWith(delimiter, i)) {
        if (!isRaw && source[i] == '\\') {
          i += 2;
        } else {
          i++;
        }
      }
      require(
        i < source.length,
        'PATCH_SOURCE_INVALID',
        'Unterminated source string',
      );
      final end = i;
      i += delimiter.length;
      return source.substring(begin, end);
    }

    parts.add(readLiteral(raw));
    while (directive) {
      var j = i;
      while (j < source.length && ' \t\r\n'.contains(source[j])) {
        j++;
      }
      final nextRaw =
          j + 1 < source.length &&
          source[j] == 'r' &&
          ["'", '"'].contains(source[j + 1]);
      if (!nextRaw && (j >= source.length || !["'", '"'].contains(source[j]))) {
        break;
      }
      i = nextRaw ? j + 1 : j;
      parts.add(readLiteral(nextRaw));
    }
    if (!directive) continue;
    final content = parts.join();
    require(
      !content.contains('\\') && !content.contains(r'$'),
      'PATCH_SOURCE_INVALID',
      'Escaped/interpolated directive URIs are unsupported',
    );
    final uri = Uri.tryParse(content);
    String? replacement = relativeUriRewrites[content];
    if (replacement == null &&
        uri?.scheme == 'package' &&
        uri!.pathSegments.isNotEmpty &&
        names.containsKey(uri.pathSegments.first)) {
      replacement = content.replaceFirst(
        'package:${uri.pathSegments.first}/',
        'package:${names[uri.pathSegments.first]}/',
      );
    }
    if (replacement == null) continue;
    out.write(source.substring(previous, start));
    out.write("'$replacement'");
    previous = i;
  }
  out.write(source.substring(previous));
  return out.toString();
}

Future<Map<String, dynamic>> packageRoots(String config) async {
  final data = await readObject(config);
  return {
    for (final row in data['packages'] as List)
      row['name'] as String: File(config).absolute.uri
          .resolve(
            '${(row['rootUri'] as String).replaceFirst(RegExp(r'/+$'), '')}/',
          )
          .resolve(row['packageUri'] as String? ?? 'lib/'),
  };
}

/// The packages that the Dart files of package [name] import or export. Reads
/// more than the compiler would (a comment, a file nothing uses), never less.
Future<Set<String>> importedPackages(
  Map<String, dynamic> roots,
  String name,
) async {
  final root = Directory.fromUri(roots[name] as Uri);
  if (!await root.exists()) return const {};
  final directive = RegExp(r'\b(?:import|export)\b[^;]*;');
  final package = RegExp(r'package:(\w+)');
  final found = <String>{};
  await for (final file in root.list(recursive: true, followLinks: false)) {
    if (file is! File || !file.path.endsWith('.dart')) continue;
    final text = utf8.decode(await file.readAsBytes(), allowMalformed: true);
    for (final match in directive.allMatches(text)) {
      found.addAll(package.allMatches(match[0]!).map((m) => m[1]!));
    }
  }
  return found;
}

Future<Map<String, Object?>> remapSources(
  String config,
  String destination,
  Set<String> own,
  int seq,
) async {
  final data = await readObject(config);
  final roots = await packageRoots(config);
  final names = {for (final name in own) name: 'patch.$seq.$name'};
  final rows = <Object>[];
  for (final raw in data['packages'] as List) {
    final row = Map<String, dynamic>.from(raw as Map),
        name = row['name'] as String;
    final source = Directory.fromUri(roots[name] as Uri);
    if (!own.contains(name)) {
      row['rootUri'] = source.uri.toString();
      row['packageUri'] = '';
      rows.add(row);
      continue;
    }
    final target = p.join(destination, name);
    await Directory(target).create(recursive: true);
    // A package of assets alone, such as cupertino_icons, has no lib/.
    final entities = await source.exists()
        ? source.list(recursive: true, followLinks: false)
        : const Stream<FileSystemEntity>.empty();
    await for (final entity in entities) {
      final output = p.join(target, p.relative(entity.path, from: source.path));
      if (entity is Link) {
        throw Failure('PATCH_SOURCE_INVALID', 'Symlink in module sources');
      }
      if (entity is! File) continue;
      await File(output).parent.create(recursive: true);
      if (entity.path.endsWith('.dart')) {
        await File(output)
            .writeAsString(rewriteImports(await entity.readAsString(), names));
      } else {
        await entity.copy(output);
      }
    }
    rows.add({
      ...row,
      'name': names[name],
      'rootUri': Directory(target).absolute.uri.toString(),
      'packageUri': '',
    });
  }
  final result = p.join(destination, 'package_config.json');
  await writeObject(result, {'configVersion': 2, 'packages': rows});
  return {'packages': result, 'names': names};
}

String patchEntry(
  String package,
  String target,
  int seq,
  String fingerprint,
  String tier,
) =>
    'import ${jsonEncode('package:$package/$target').replaceAll(r'$', r'\$')} as app;\n'
    '@pragma("vm:entry-point")\n@pragma("dyn-module:entry-point")\n'
    'Object? dynamicModuleEntrypoint() => <Object?>[1,$seq,"$fingerprint","$tier",app.main,null];\n';

/// The libraries of [config]'s packages that read each of the defines
/// [keys]: those that name the key in a string literal and call
/// `fromEnvironment` or `hasEnvironment`, which is how a define reaches
/// code, also when a constant holds its name.
Future<Map<String, List<String>>> defineReaders(
  String config,
  List<String> keys,
) async {
  final readers = {for (final key in keys) key: <String>[]};
  if (keys.isEmpty) return readers;
  final reads = RegExp('(from|has)Environment');
  final roots = await packageRoots(config);
  for (final name in roots.keys.toList()..sort()) {
    final root = Directory.fromUri(roots[name] as Uri);
    if (!await root.exists()) continue;
    final files = await root
        .list(recursive: true, followLinks: false)
        .where((e) => e is File && e.path.endsWith('.dart'))
        .toList();
    for (final file in files..sort((a, b) => a.path.compareTo(b.path))) {
      final String text;
      try {
        text = await (file as File).readAsString();
      } on FileSystemException {
        continue; // Not UTF-8 text: no Dart library.
      }
      if (!reads.hasMatch(text)) continue;
      final relative = p
          .relative(file.path, from: root.path)
          .replaceAll('\\', '/');
      for (final key in keys) {
        if (text.contains("'$key'") || text.contains('"$key"')) {
          readers[key]!.add('package:$name/$relative');
        }
      }
    }
  }
  return readers;
}
