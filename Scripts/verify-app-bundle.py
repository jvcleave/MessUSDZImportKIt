#!/usr/bin/env python3
"""Verify the native packaging/signing boundary, without publishing anything."""
import argparse
from pathlib import Path
import plistlib
import re
import subprocess

parser = argparse.ArgumentParser()
parser.add_argument('app', type=Path)
parser.add_argument('--team', required=True)
args = parser.parse_args()
app = args.app

def output(*command):
    result = subprocess.run([str(c) for c in command], check=True, capture_output=True, text=True)
    return result.stdout + result.stderr

output('codesign', '--verify', '--deep', '--strict', app)
for binary in [app / 'Contents/MacOS/USDZImportExample',
               app / 'Contents/Frameworks/MessUSDNative.framework/MessUSDNative',
               app / 'Contents/Frameworks/MessUSDTBB.framework/MessUSDTBB']:
    signature = output('codesign', '-dv', '--verbose=2', binary)
    if f'TeamIdentifier={args.team}\n' not in signature:
        raise SystemExit(f'{binary}: does not have the expected signing team')
    if not re.search(r'flags=.*\bruntime\b', signature):
        raise SystemExit(f'{binary}: hardened runtime is not enabled')
    if not {'arm64', 'x86_64'}.issubset(set(output('lipo', '-archs', binary).split())):
        raise SystemExit(f'{binary}: missing a required architecture')
    for line in output('otool', '-L', binary).splitlines():
        if not line.startswith('\t'): continue
        dependency = line.strip().split(' (', 1)[0]
        if not dependency.startswith(('@rpath/', '/usr/lib/', '/System/Library/')):
            raise SystemExit(f'{binary}: external dependency {dependency}')

entitlements = subprocess.run(['codesign', '-d', '--entitlements', ':-', str(app)],
                             check=True, capture_output=True).stdout
entitlements = plistlib.loads(entitlements)
if not entitlements.get('com.apple.security.app-sandbox'):
    raise SystemExit('The example must enable App Sandbox')
if not entitlements.get('com.apple.security.files.user-selected.read-only'):
    raise SystemExit('The example must allow user-selected read-only files')
if entitlements.get('com.apple.security.cs.disable-library-validation'):
    raise SystemExit('Library validation must remain enabled')
resources = app / 'Contents/Resources/MessUSDZImportKit_MessUSDZImportKit.bundle/Contents/Resources'
if not (resources / 'USDResources/plugInfo.json').is_file():
    raise SystemExit('Bundled OpenUSD schema resources are missing')
if not (resources / 'ThirdPartyNotices').is_dir():
    raise SystemExit('Bundled dependency license notices are missing')
print('Verified universal hardened app, matching-team frameworks, sandbox, schema resources and relocatable dependencies.')
