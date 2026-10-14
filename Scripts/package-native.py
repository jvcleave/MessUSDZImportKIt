#!/usr/bin/env python3
"""Assemble universal XCFrameworks and relocate bundled schema resources."""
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
universal_root = cache / 'universal'
if universal_root.exists():
    raise SystemExit(f'{universal_root} exists; move the previous packaging workspace aside before rebuilding.')
universal_root.mkdir()
for name in ['MessUSDNative', 'MessUSDTBB']:
    artifact = output / f'{name}.xcframework'
    universal = universal_root / f'{name}.framework'
    shutil.copytree(cache / 'arm64/frameworks' / f'{name}.framework', universal, symlinks=True)
    binary = universal / 'Versions/A' / name
    subprocess.run(['lipo', '-create', str(cache / 'arm64/frameworks' / f'{name}.framework/Versions/A' / name),
        str(cache / 'x86_64/frameworks' / f'{name}.framework/Versions/A' / name), '-output', str(binary)], check=True)
    subprocess.run(['xcodebuild', '-create-xcframework', '-framework', str(universal), '-output', str(artifact)], check=True)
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
(repo / 'Native/versions.json').write_text(json.dumps({
    'OpenUSD': {'version':'26.08', 'revision':'cb5613f6da7c61b56fe86dbe8cc1cbe9f0d84ef1'},
    'oneTBB': {'version':'2022.2.0', 'revision':'06ce6212da6710f4bb2d20a1904b018aa44069bf'},
    'architectures':['arm64','x86_64'], 'minimumMacOS':'15.6'}, indent=2) + '\n')
