#!/usr/bin/env python3
"""Verify the checked-in native artifacts without requiring a native build cache."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess

repo = Path(__file__).resolve().parents[1]
manifest = json.loads((repo / 'Native/versions.json').read_text())
if manifest['architectures'] != ['arm64']:
    raise SystemExit('The distribution must contain only arm64.')

for relative, expected in manifest['sourceSHA256'].items():
    if hashlib.sha256((repo / relative).read_bytes()).hexdigest() != expected:
        raise SystemExit(f'{relative}: native artifact source mismatch; rebuild and package arm64.')

actual = {}
for path in sorted((repo / 'Native/Artifacts').rglob('*')):
    if path.is_symlink():
        actual[str(path.relative_to(repo))] = {'symlink': os.readlink(path)}
    elif path.is_file():
        actual[str(path.relative_to(repo))] = {'sha256': hashlib.sha256(path.read_bytes()).hexdigest()}
if actual != manifest['artifacts']:
    raise SystemExit('Native artifact contents do not match Native/versions.json.')

for name in ['MessUSDNative', 'MessUSDTBB']:
    artifact = repo / f'Native/Artifacts/{name}.xcframework'
    info = plistlib.loads((artifact / 'Info.plist').read_bytes())
    libraries = info['AvailableLibraries']
    if len(libraries) != 1 or libraries[0]['SupportedArchitectures'] != ['arm64'] or libraries[0]['SupportedPlatform'] != 'macos':
        raise SystemExit(f'{name}: expected one arm64 macOS slice.')
    framework = artifact / libraries[0]['LibraryIdentifier'] / libraries[0]['LibraryPath']
    binary = framework / name
    architectures = subprocess.check_output(['lipo', '-archs', str(binary)], text=True).split()
    if architectures != ['arm64']: raise SystemExit(f'{name}: Mach-O architecture mismatch.')
    load_commands = subprocess.check_output(['otool', '-l', str(binary)], text=True)
    minimum = re.search(r'\bminos\s+(\S+)', load_commands)
    if not minimum or minimum[1] != manifest['minimumMacOS']:
        raise SystemExit(f'{name}: minimum macOS does not match the package.')
    dependencies = subprocess.check_output(['otool', '-L', str(binary)], text=True)
    for line in dependencies.splitlines():
        if not line.startswith('\t'): continue
        dependency = line.strip().split(' (', 1)[0]
        if dependency.startswith(('/usr/lib/', '/System/Library/')): continue
        if dependency not in {
            '@rpath/MessUSDNative.framework/Versions/A/MessUSDNative',
            '@rpath/MessUSDTBB.framework/Versions/A/MessUSDTBB'
        }:
            raise SystemExit(f'{name}: unbundled dependency {dependency}')
    if name == 'MessUSDNative':
        if (framework / 'Headers/MessUSDNative.h').read_bytes() != (repo / 'Native/include/MessUSDNative.h').read_bytes():
            raise SystemExit('Distributed native header differs from the bridge header.')
        symbols = subprocess.check_output(['nm', '-gU', str(binary)], text=True)
        for symbol in ['MUSDFlatten', 'MUSDPrepare', 'MUSDPrepareCheckingMocap', 'MUSDRelease', 'MUSDVersion']:
            if not re.search(r'\b_' + symbol + r'$', symbols, re.M):
                raise SystemExit(f'Missing native bridge export: {symbol}')

resources = repo / 'Sources/MessUSDZImportKit/Resources'
if not (resources / 'USDResources/plugInfo.json').is_file():
    raise SystemExit('USD schema resources are missing.')
for metadata in (resources / 'USDResources').rglob('plugInfo.json'):
    if re.search(r'"LibraryPath"\s*:\s*"[^"]+"', metadata.read_text()):
        raise SystemExit(f'{metadata}: nonrelocatable schema library path.')
for notice in ['OpenUSD-LICENSE.txt', 'OpenUSD-NOTICE.txt', 'oneTBB-LICENSE.txt']:
    if not (resources / 'ThirdPartyNotices' / notice).is_file():
        raise SystemExit(f'Missing dependency notice: {notice}')
print('Verified tracked arm64 native artifacts, source hashes, headers, schemas, licenses and relocatable dependencies.')
