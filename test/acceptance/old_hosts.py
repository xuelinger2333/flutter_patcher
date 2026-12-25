#!/usr/bin/env python3
"""Patches hosts built by published releases with this checkout's CLI.

    python3 test/acceptance/old_hosts.py [RELEASE ...] --work DIR
        [--sdk FLUTTER ...] [--strategy bytecode|so] [--case NAME ...]

For each RELEASE (default 1.1.0 to 1.1.4) and strategy it builds a host with
that flutter_patcher from pub.dev, the newest --sdk the release supports, and
the engine and tools that were current when it was published. Hosts stay in
DIR/hosts and are reused. A case then copies the host's project, upgrades
flutter_patcher to this checkout, changes something and runs `patch`.

Prints a line per case and exits 1 when one differs from what is expected.
Runs on Linux with a JDK and the Android SDK. The CLI's home is DIR/home, so
~/.flutter_patcher is never used; GRADLE_USER_HOME and PUB_CACHE are taken from
the environment, else kept in DIR too. No device is involved: the cases show
that a patch is made or refused, not that it runs.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

from integration import configure_android, dart_binary, flutter_launcher

REPO = Path(__file__).resolve().parents[2]
RAW = 'https://raw.githubusercontent.com/xuelinger2333/flutter_patcher_artifacts'
# The first Flutter minor version a release does not support, and the commit
# of the artifact index when it was published: a host built today with an old
# release would otherwise get today's engine and tools.
RELEASES = {
    '1.1.0': ((3, 50), '0480e8a'),
    '1.1.1': ((3, 50), '35fc53b'),
    '1.1.2': ((3, 51), 'd545873'),
    '1.1.3': ((3, 51), 'd20460a'),
    '1.1.4': ((3, 51), 'e829739'),
}

# free_pkg is a pure Dart dependency of which the host uses used() only.
FIXTURE = {
    'lib/main.dart': """import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_patcher/flutter_patcher.dart';
import 'package:free_pkg/free_pkg.dart';

void main() => runApp(const HostApp());

class HostApp extends StatelessWidget {
  const HostApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          const Text('RELEASE TEXT'),
          Text(used()),
          FutureBuilder(
            future: rootBundle.loadString('assets/note.txt'),
            builder: (context, note) => Text(note.data ?? ''),
          ),
          FutureBuilder(
            future: FlutterPatcher.currentVersion,
            builder: (context, version) => Text(version.data ?? 'none'),
          ),
        ],
      ),
    ),
  );
}
""",
    'assets/note.txt': 'release note\n',
    'packages/free_pkg/pubspec.yaml': """name: free_pkg
version: 1.0.0
environment:
  sdk: '>=3.10.0 <4.0.0'
""",
    'packages/free_pkg/lib/free_pkg.dart': "String used() => 'used';\n"
                                           "String unused() => 'never in the host';\n",
}

# Packages only flutter_patcher's command line reaches, held back in the host.
# archive brings posix, which has FFI code.
OLD_CLI_PACKAGES = {'yaml': '3.1.2', 'archive': '4.2.0', 'posix': '6.5.0'}

APP = 'package:hostapp/main.dart'


def pubspec(patcher, overrides):
    lines = ['name: hostapp', 'publish_to: none', 'version: 1.0.0+1',
             'environment:', "  sdk: '>=3.13.0 <4.0.0'",
             'dependencies:', '  flutter:', '    sdk: flutter',
             '  free_pkg:', '    path: packages/free_pkg',
             '  flutter_patcher:' + patcher]
    if overrides:
        lines += ['dependency_overrides:'] + [f'  {k}: {v}' for k, v in overrides.items()]
    lines += ['flutter:', '  uses-material-design: true', '  assets:', '    - assets/']
    return '\n'.join(lines) + '\n'


def edit(file, old, new):
    text = file.read_text()
    if old not in text:
        raise ValueError(f'{old!r} is not in {file}')
    file.write_text(text.replace(old, new))


def edit_text(project):
    edit(project / 'lib/main.dart', 'RELEASE TEXT', 'PATCHED TEXT')


def edit_asset(project):
    (project / 'assets/note.txt').write_text('patched note\n')


def use_unused_code(project):
    edit(project / 'lib/main.dart', 'Text(used())', 'Text(unused())')


def edit_native(project):
    edit_text(project)
    [activity] = project.glob('android/app/src/main/kotlin/**/MainActivity.kt')
    with activity.open('a') as stream:
        stream.write('\n// Changed since the release.\n')


def use_new_api(project):
    """The host's flutter_patcher, which stays, has no such function."""
    edit(project / 'lib/main.dart', "const Text('RELEASE TEXT')", 'Text(newInThisVersion())')


class Case:
    """[change] edits the upgraded project; [bytecode] and [so] say what the
    patch then is: (tier, changed), a change that may be missing ending in ?
    and * allowing any other, or a set of failure codes. None: not run."""

    def __init__(self, change, bytecode, so, held_back=True, new_api=False,
                 new_flutter=False):
        self.change, self.expected = change, {'bytecode': bytecode, 'so': so}
        self.held_back, self.new_api = held_back, new_api
        self.new_flutter = new_flutter


CASES = {
    # An SO patch carries flutter_patcher's Dart code, so an upgrade alone
    # may be a change of it.
    'upgrade-only': Case(lambda project: None, {'PATCH_NO_CHANGES'}, None),
    'text': Case(edit_text, ('lean', [APP]), (None, ['libapp.so'])),
    'asset': Case(edit_asset, ('lean', ['asset:assets/note.txt']),
                  (None, ['libapp.so?', 'asset:assets/note.txt'])),
    'unused-dependency-code': Case(use_unused_code, ('whole', [APP]), (None, ['libapp.so'])),
    'cli-packages-bumped': Case(edit_text, ('lean', [APP]),
                                (None, ['libapp.so', *(f'dependency:{name}?'
                                                       for name in OLD_CLI_PACKAGES)]),
                                held_back=False),
    'native': Case(edit_native, {'PATCH_NATIVE_CHANGE'}, {'PATCH_NATIVE_CHANGE'}),
    'new-patcher-api': Case(use_new_api, {'PATCH_COMPILE_FAILED', 'PATCH_UNSAFE'}, None,
                            new_api=True),
    # The project moved to the newest --sdk; patch finds the host's Flutter.
    'flutter-upgraded': Case(edit_text, ('lean', [APP]), (None, ['libapp.so', '*']),
                             new_flutter=True),
}


def sdk_version(sdk):
    data = json.loads((sdk / 'bin/cache/flutter.version.json').read_text())
    return data['frameworkVersion']


def locked(project):
    """Package -> version of the project's pubspec.lock."""
    versions, name = {}, None
    for line in (project / 'pubspec.lock').read_text().splitlines():
        if line.startswith('  ') and line[2] != ' ':
            name = line.strip().rstrip(':')
        elif line.startswith('    version: '):
            versions[name] = line.split('"')[1]
    return versions


def last_json(text):
    for line in reversed(text.splitlines()):
        if line.startswith('{'):
            try:
                return json.loads(line)
            except ValueError:
                pass
    return {}


class Matrix:
    def __init__(self, args):
        self.args = args
        self.work = args.work.resolve()
        self.hosts, self.runs = self.work / 'hosts', self.work / 'runs'
        home = self.work / 'home'
        for directory in (self.hosts, self.runs, home):
            directory.mkdir(parents=True, exist_ok=True)
        self.env = {**os.environ, 'HOME': str(home), 'CI': 'true',
                    'FLUTTER_SUPPRESS_ANALYTICS': 'true'}
        self.path = self.env.get('PATH', '')
        self.env.setdefault('GRADLE_USER_HOME', str(self.work / 'gradle'))
        self.env.setdefault('PUB_CACHE', str(self.work / 'pub-cache'))
        # git keeps the caller's settings (safe.directory) under the new home.
        config = Path.home() / '.gitconfig'
        if config.exists():
            self.env.setdefault('GIT_CONFIG_GLOBAL', str(config))

    def run(self, command, cwd, log):
        """The command's exit code and output; [log] keeps both."""
        started = time.time()
        result = subprocess.run([str(c) for c in command], cwd=cwd, env=self.env, text=True,
                                encoding='utf-8', stdin=subprocess.DEVNULL, capture_output=True)
        log.write_text(f'$ {" ".join(map(str, command))}\n{result.stdout}\n{result.stderr}\n'
                       f'exit {result.returncode} after {time.time() - started:.0f} s\n')
        return result

    def must(self, command, cwd, log):
        result = self.run(command, cwd, log)
        if result.returncode:
            raise RuntimeError(f'{command[0]} failed; see {log}')
        return result

    def pub_get(self, sdk, project, log):
        self.must([flutter_launcher(sdk), 'pub', 'get'], project, log)

    def cli(self, sdk, project, arguments, log, select=True):
        return self.run([dart_binary(sdk), 'run', 'flutter_patcher', *arguments,
                         *(['--flutter-sdk', sdk] if select else [])], project, log)

    def sdk_for(self, release):
        limit = RELEASES.get(release, ((99, 0), None))[0]
        found = [(tuple(int(n) for n in sdk_version(sdk).split('.')), sdk) for sdk in self.args.sdk]
        found = [row for row in found if row[0][:2] < limit]
        if not found:
            raise ValueError(f'No --sdk is a Flutter version {release} supports')
        return max(found)[1]

    def host(self, release, strategy):
        """The project the host was built from, with its baseline."""
        sdk = self.sdk_for(release)
        version, index = sdk_version(sdk), RELEASES.get(release, (None, 'main'))[1]
        project = self.hosts / f'{release}-{strategy}-{version}'
        spec = pubspec(' ' + release, OLD_CLI_PACKAGES)
        key = hashlib.sha256(json.dumps([FIXTURE, spec, index]).encode()).hexdigest()
        marker = project / 'host.json'
        if marker.exists() and json.loads(marker.read_text())['key'] == key:
            return project, sdk
        print(f'     building the {strategy} host of {release} on Flutter {version}', flush=True)
        if project.exists():
            shutil.rmtree(project)
        log = self.hosts / f'{project.name}.log'
        self.must([flutter_launcher(sdk), 'create', '--platforms=android', '--no-pub',
                   '--project-name', 'hostapp', project], self.hosts, log)
        shutil.rmtree(project / 'test')
        configure_android(project)
        for name, text in FIXTURE.items():
            (project / name).parent.mkdir(parents=True, exist_ok=True)
            (project / name).write_text(text)
        (project / 'pubspec.yaml').write_text(spec)
        self.pub_get(sdk, project, log)
        result = self.cli(sdk, project, ['build', 'android', '--strategy', strategy,
                                         '--index-url', f'{RAW}/{index}/index.json'], log)
        report = last_json(result.stdout)
        if result.returncode or report.get('strategy') != strategy:
            raise RuntimeError(f'The host was not built; see {log}')
        marker.write_text(json.dumps({'key': key, 'index': index, 'build': report}, indent=2))
        return project, sdk

    def checkout(self, new_api):
        """This checkout, or a copy of it with a function no release has."""
        if not new_api:
            return REPO
        copy = self.work / 'checkout-new-api'
        if copy.exists():
            shutil.rmtree(copy)
        shutil.copytree(REPO, copy, ignore=shutil.ignore_patterns('.git', '.dart_tool', 'build'))
        # build/ is also a directory of the CLI's sources.
        shutil.copytree(REPO / 'lib', copy / 'lib', dirs_exist_ok=True)
        with (copy / 'lib/flutter_patcher.dart').open('a') as stream:
            stream.write("\nString newInThisVersion() => 'new';\n")
        return copy

    def patch(self, release, strategy, name):
        case = CASES[name]
        host, sdk = self.host(release, strategy)
        if case.new_flutter:
            sdk = max(self.args.sdk, key=lambda s: tuple(map(int, sdk_version(s).split('.'))))
            self.env['PATH'] = f'{sdk / "bin"}{os.pathsep}{self.path}'
        project = self.runs / f'{host.name}-{name}'
        if project.exists():
            shutil.rmtree(project)
        shutil.copytree(host, project, ignore=shutil.ignore_patterns('.dart_tool', 'build', 'host.json'))
        (project / 'pubspec.yaml').write_text(
            pubspec(f'\n    path: {self.checkout(case.new_api)}',
                    OLD_CLI_PACKAGES if case.held_back else {}))
        case.change(project)
        log = self.runs / f'{project.name}.log'
        self.pub_get(sdk, project, log)
        if not case.held_back:
            self.must([flutter_launcher(sdk), 'pub', 'upgrade', *OLD_CLI_PACKAGES], project, log)
            versions = locked(project)
            same = [k for k, v in OLD_CLI_PACKAGES.items() if versions.get(k) == v]
            if same:
                raise RuntimeError(f'{", ".join(same)} did not change; the case tests nothing')
        result = self.cli(sdk, project, ['patch', 'android', *self.args.patch_option], log,
                          not case.new_flutter)
        if result.returncode == 0:
            report = last_json(result.stdout)
            actual = report.get('tier'), report.get('changed')
        else:
            actual = last_json(result.stderr).get('code') or f'exit {result.returncode}'
        expected = case.expected[strategy]
        ok = matches(actual, expected)
        if ok:
            shutil.rmtree(project)
        return ok, expected, actual, log


def matches(actual, expected):
    if isinstance(expected, set) or not isinstance(actual, tuple):
        return actual in expected
    changed = set(actual[1] or [])
    return (actual[0] == expected[0] and
            {c for c in expected[1] if c[-1] not in '?*'} <= changed and
            ('*' in expected[1] or changed <= {c.rstrip('?') for c in expected[1]}))


def text(value):
    if isinstance(value, set):
        return ' or '.join(sorted(value))
    if isinstance(value, tuple):
        return ' '.join([value[0] or 'patch', *(value[1] or [])])
    return str(value)


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('releases', nargs='*', metavar='RELEASE')
    parser.add_argument('--work', type=Path, required=True)
    parser.add_argument('--sdk', type=Path, action='append', metavar='FLUTTER',
                        help='a stock Flutter SDK; default the one on PATH')
    parser.add_argument('--patch-option', action='append', default=[], metavar='OPTION',
                        help='passed on to patch, such as --index-url=URL of an index '
                             'that is not published yet')
    parser.add_argument('--strategy', action='append', choices=['bytecode', 'so'])
    parser.add_argument('--case', action='append', choices=list(CASES))
    args = parser.parse_args()
    if args.sdk is None:
        launcher = shutil.which('flutter')
        if launcher is None:
            parser.error('Pass --sdk: no flutter is on PATH')
        args.sdk = [Path(launcher).resolve().parents[1]]
    args.sdk = [sdk.resolve() for sdk in args.sdk]
    if REPO == args.work.resolve() or args.work.resolve() in REPO.parents:
        parser.error('--work must not hold this checkout')
    matrix, failed, ran = Matrix(args), 0, 0
    for release in args.releases or list(RELEASES):
        for strategy in args.strategy or ['bytecode', 'so']:
            for name, case in CASES.items():
                if args.case and name not in args.case or case.expected[strategy] is None:
                    continue
                ran += 1
                try:
                    ok, expected, actual, log = matrix.patch(release, strategy, name)
                except (RuntimeError, ValueError, OSError) as error:
                    ok, expected, actual, log = False, case.expected[strategy], error, None
                failed += not ok
                print(f'{"ok  " if ok else "FAIL"} {release} {strategy:8} {name:22} '
                      f'expected {text(expected)}; got {text(actual)}'
                      + ('' if ok or log is None else f' ({log})'), flush=True)
    print(f'{ran - failed} of {ran} cases as expected')
    return 1 if failed or not ran else 0


if __name__ == '__main__':
    sys.exit(main())
