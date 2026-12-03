#!/usr/bin/env python3
import os
from pathlib import Path
import subprocess
import sys
import tempfile

SOURCE = Path(sys.argv[1]).read_text()
ASSIGNMENT = 'installed="/Applications/MacEase Dev.app"'
assert SOURCE.count(ASSIGNMENT) == 1
STUBS = {
    'ditto': '''if [[ $FAIL == copy ]]; then mkdir -p "$2"; echo partial > "$2/marker"; exit 23; fi
cp -R "$1" "$2"''',
    'codesign': '''case " $* " in
    *" --verify "*) [[ $FAIL != deep ]];;
    *) if [[ ${@: -1} == *.appex ]]; then [[ $FAIL != extension ]]; else [[ $FAIL != app ]]; fi;;
esac''',
    'security': '''if [[ $1 == create-keychain ]]; then touch "${@: -1}"; fi''',
    'openssl': '''if [[ $1 == rand ]]; then echo fake-password; fi''',
    'pkill': 'echo stop >> "$EVENTS"',
    'pluginkit': 'echo "register:$1" >> "$EVENTS"',
    'open': 'echo launch >> "$EVENTS"',
    'osascript': '''cat >/dev/null
 echo commit >> "$EVENTS"
 [[ $FAIL != commit ]] || exit 1
 rm -rf "${@: -2:1}"
 mv "${@: -1}" "${@: -2:1}"''',
}


def executable(path, contents):
    path.write_text('#!/bin/bash\nset -eu\n' + contents + '\n')
    path.chmod(0o755)


def case(existing, fail, fresh_identity=False):
    with tempfile.TemporaryDirectory(prefix='MacEase dev ') as name:
        root = Path(name)
        dest = root / 'Applications'
        dest.mkdir()
        installed = dest / 'MacEase Dev.app'
        if existing:
            installed.mkdir()
            (installed / 'marker').write_text('old\n')
        built = root / 'build/DerivedData/Build/Products/Debug/MacEase Dev.app'
        (built / 'Contents/PlugIns/Example.appex').mkdir(parents=True)
        (built / 'Contents/Resources').mkdir()
        (built / 'marker').write_text('new\n')
        home = root / 'home'
        home.mkdir()
        if not fresh_identity:
            signing = home / 'Library/Application Support/MacEase Dev Signing'
            signing.mkdir(parents=True)
            (signing / 'dev.keychain-db').touch()
            (signing / 'password.txt').write_text('fake-password\n')
        commands = root / 'bin'
        commands.mkdir()
        for command, contents in STUBS.items():
            executable(commands / command, contents)
        scripts = root / 'scripts'
        scripts.mkdir()
        executable(scripts / 'sign-bundled-code.sh', '[[ $FAIL != resources ]]')
        (scripts / 'verify-signing.py').write_text('import os, sys\nsys.exit(os.environ["FAIL"] == "entitlements")\n')
        driver = scripts / 'install-dev.sh'
        driver.write_text(SOURCE.replace(ASSIGNMENT, 'installed="$DEST/MacEase Dev.app"'))
        events = root / 'events'
        events.touch()
        tmp = root / 'scratch'
        tmp.mkdir()
        env = dict(os.environ, PATH=str(commands) + os.pathsep + os.environ['PATH'], HOME=str(home),
                   TMPDIR=str(tmp), DEST=str(dest), FAIL=fail, EVENTS=str(events))
        result = subprocess.run(['/bin/bash', str(driver)], env=env, capture_output=True, text=True, timeout=10)
        marker = installed / 'marker'
        observed = (result.returncode, marker.read_text().strip() if marker.exists() else None,
                    events.read_text().splitlines(), sorted(p.name for p in dest.iterdir() if p != installed),
                    sorted(p.name for p in tmp.iterdir()))
        if fail == '':
            expected_events = (['stop', 'commit'] if existing else []) + ['register:-r', 'register:-a', 'launch']
            ok = observed == (0, 'new', expected_events, [], [])
            # The baseline stops the app even for a fresh install; not a failure requirement.
            if not existing and observed == (0, 'new', ['stop'] + expected_events, [], []):
                ok = True
            if existing and observed == (0, 'new', ['stop', 'register:-r', 'register:-a', 'launch'], [], []):
                ok = True
        else:
            ok = observed == (23 if fail == 'copy' else 1, 'old' if existing else None,
                              ['stop', 'commit'] if fail == 'commit' else [], [], [])
        print(f'existing={existing} first_identity={fresh_identity} fail={fail or "none"}: {observed} {"PASS" if ok else "FAIL"}')
        return ok


cases = [(existing, fail, False) for existing in (True, False)
         for fail in ('', 'copy', 'resources', 'extension', 'app', 'entitlements', 'deep')]
# Native commit rollback is intentionally only a model here.
if 'osascript -l JavaScript' in SOURCE:
    cases.append((True, 'commit', False))
cases.extend([(False, '', True), (True, 'deep', True)])
results = [case(*args) for args in cases]
print(f'{sum(results)}/{len(results)} passed')
sys.exit(not all(results))
