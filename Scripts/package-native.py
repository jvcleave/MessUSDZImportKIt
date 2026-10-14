#!/usr/bin/env python3
"""Assemble tracked arm64 XCFrameworks and relocate bundled schema resources."""
import hashlib
import json
from pathlib import Path
import os
import shutil
import subprocess

repo = Path(__file__).resolve().parents[1]
cache = Path(os.environ.get('MESS_BUILD_CACHE_ROOT', Path.home() / 'Library/Developer/Xcode/DerivedData/MESS-LocalBuilds')) / 'MessUSDZImportKit' / 'native'
output = repo / 'Native/Artifacts'
output.mkdir(parents=True, exist_ok=True)
# Refuse overwriting existing distribution artifacts; preserve them for review.
for name in ['MessUSDNative', 'MessUSDTBB']:
    artifact = output / f'{name}.xcframework'
    if artifact.exists(): raise SystemExit(f'{artifact} exists; move it aside before rebuilding.')
frameworks = cache / 'arm64/frameworks'
inputs = json.loads((frameworks / 'build-inputs.json').read_text())
if inputs['architecture'] != 'arm64': raise SystemExit('Native build architecture does not match arm64.')
for relative, expected in inputs['sourceSHA256'].items():
    if hashlib.sha256((repo / relative).read_bytes()).hexdigest() != expected:
        raise SystemExit(f'{relative}: source changed since the native build; relink arm64 before packaging.')
for name in ['MessUSDNative', 'MessUSDTBB']:
    artifact = output / f'{name}.xcframework'
    subprocess.run(['xcodebuild', '-create-xcframework', '-framework', str(frameworks / f'{name}.framework'), '-output', str(artifact)], check=True)
resources = repo / 'Sources/MessUSDZImportKit/Resources'
schemas = resources / 'USDResources'
shutil.copytree(cache / 'arm64/usd-install/lib/usd', schemas, dirs_exist_ok=True)
for path in schemas.rglob('plugInfo.json'):
    # OpenUSD's metadata has C++ comments; generated LibraryPath is the only
    # machine-specific field and the code is already linked into our framework.
    import re
    text = path.read_text()
    text = re.sub(r'"LibraryPath"\s*:\s*"[^"]*"', '"LibraryPath": ""', text)
    path.write_text(text)
notices = resources / 'ThirdPartyNotices'
notices.mkdir(exist_ok=True)
for source, name in [('OpenUSD/LICENSE.txt','OpenUSD-LICENSE.txt'), ('OpenUSD/NOTICE.txt','OpenUSD-NOTICE.txt'), ('oneTBB/LICENSE.txt','oneTBB-LICENSE.txt')]:
    shutil.copy2(cache / source, notices / name)
artifact_hashes = {}
for path in sorted(output.rglob('*')):
    if path.is_symlink():
        artifact_hashes[str(path.relative_to(repo))] = {'symlink': os.readlink(path)}
    elif path.is_file():
        artifact_hashes[str(path.relative_to(repo))] = {'sha256': hashlib.sha256(path.read_bytes()).hexdigest()}
(repo / 'Native/versions.json').write_text(json.dumps({
    'OpenUSD': {'version':'26.08', 'revision':'cb5613f6da7c61b56fe86dbe8cc1cbe9f0d84ef1'},
    'oneTBB': {'version':'2022.2.0', 'revision':'06ce6212da6710f4bb2d20a1904b018aa44069bf'},
    'architectures':['arm64'], 'minimumMacOS':'15.6',
    'sourceSHA256': inputs['sourceSHA256'], 'artifacts': artifact_hashes}, indent=2) + '\n')
subprocess.run(['python3', str(repo / 'Scripts/verify-native-artifacts.py')], check=True)
