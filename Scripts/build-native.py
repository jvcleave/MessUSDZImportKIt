#!/usr/bin/env python3
"""Build distributable native frameworks from pinned sources; no runtime downloads."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess

repo = Path(__file__).resolve().parents[1]
cache = Path(os.environ.get('MESS_BUILD_CACHE_ROOT', Path.home() / 'Library/Developer/Xcode/DerivedData/MESS-LocalBuilds')) / 'MessUSDZImportKit' / 'native'
parser = argparse.ArgumentParser()
parser.add_argument('--arch', choices=['arm64', 'x86_64'], required=True)
parser.add_argument('--jobs', type=int, default=5)
parser.add_argument('--framework-only', action='store_true', help='Relink already-built native dependencies')
args = parser.parse_args()
root = cache / args.arch
root.mkdir(parents=True, exist_ok=True)

def run(*command):
    print('+', ' '.join(str(c) for c in command), flush=True)
    subprocess.run([str(c) for c in command], check=True)

tbb = root / 'tbb-install'
usd = root / 'usd-install'
if not args.framework_only:
    common = ['-DCMAKE_BUILD_TYPE=Release', '-DCMAKE_OSX_DEPLOYMENT_TARGET=15.6', f'-DCMAKE_OSX_ARCHITECTURES={args.arch}']
    tbb = root / 'tbb-install'
    run('cmake', '-S', cache / 'oneTBB', '-B', root / 'tbb-build', *common,
        f'-DCMAKE_INSTALL_PREFIX={tbb}', '-DTBB_TEST=OFF', '-DTBB_STRICT=OFF', '-DTBBMALLOC_BUILD=OFF',
        '-DTBB_DISABLE_HWLOC_AUTOMATIC_SEARCH=ON', '-DTBB_ENABLE_IPO=OFF')
    run('cmake', '--build', root / 'tbb-build', '--target', 'install', '--parallel', args.jobs)
    usd = root / 'usd-install'
    run('cmake', '-S', cache / 'OpenUSD', '-B', root / 'usd-build', *common,
        f'-DCMAKE_INSTALL_PREFIX={usd}', f'-DCMAKE_PREFIX_PATH={tbb}', '-DPXR_FIND_TBB_IN_CONFIG=ON',
        '-DBUILD_SHARED_LIBS=OFF', '-DPXR_BUILD_MONOLITHIC=ON', '-DPXR_ENABLE_PYTHON_SUPPORT=OFF',
        '-DPXR_BUILD_IMAGING=OFF', '-DPXR_BUILD_USD_IMAGING=OFF', '-DPXR_BUILD_USDVIEW=OFF',
        '-DPXR_BUILD_USD_TOOLS=OFF', '-DPXR_BUILD_TESTS=OFF', '-DPXR_BUILD_EXAMPLES=OFF',
        '-DPXR_BUILD_TUTORIALS=OFF', '-DPXR_BUILD_EXEC=OFF', '-DPXR_BUILD_USD_VALIDATION=OFF',
        '-DPXR_ENABLE_MATERIALX_SUPPORT=OFF', '-DPXR_ENABLE_PRECOMPILED_HEADERS=OFF',
        '-DPXR_PREFER_SAFETY_OVER_SPEED=ON', '-DPXR_SET_INTERNAL_NAMESPACE=mess_usd_26_08',
        '-DCMAKE_CXX_VISIBILITY_PRESET=hidden', '-DCMAKE_VISIBILITY_INLINES_HIDDEN=ON')
    run('cmake', '--build', root / 'usd-build', '--target', 'install', '--parallel', args.jobs)
    print('Native dependencies installed:', root, flush=True)

# The framework exports only the C bridge; OpenUSD has a private namespace so
# Model I/O's system USD implementation can coexist in the same process.
frameworks = root / 'frameworks'
frameworks.mkdir(exist_ok=True)
import plistlib
import shutil

for name in ['MessUSDNative', 'MessUSDTBB']:
    framework = frameworks / f'{name}.framework'
    version = framework / 'Versions/A'
    for part in ['Headers', 'Modules', 'Resources']:
        (version / part).mkdir(parents=True, exist_ok=True)
        link = framework / part
        if not link.exists(): link.symlink_to(f'Versions/Current/{part}')
    if not (framework / 'Versions/Current').exists(): (framework / 'Versions/Current').symlink_to('A')
    if not os.path.lexists(framework / name): (framework / name).symlink_to(f'Versions/Current/{name}')
    info = {'CFBundleExecutable': name, 'CFBundleIdentifier': 'com.jvcleave.' + name,
        'CFBundleInfoDictionaryVersion': '6.0', 'CFBundleName': name, 'CFBundlePackageType': 'FMWK',
        'CFBundleShortVersionString': '1.0', 'CFBundleVersion': '1', 'LSMinimumSystemVersion': '15.6'}
    (version / 'Resources/Info.plist').write_bytes(plistlib.dumps(info))

tbb_framework = frameworks / 'MessUSDTBB.framework/Versions/A'
tbb_library = tbb_framework / 'MessUSDTBB'
shutil.copy2(tbb / 'lib/libtbb.12.dylib', tbb_library)
run('install_name_tool', '-id', '@rpath/MessUSDTBB.framework/Versions/A/MessUSDTBB', tbb_library)
(tbb_framework / 'Headers/MessUSDTBB.h').write_text('/* oneTBB runtime, private to MessUSDNative. */\n')
(tbb_framework / 'Modules/module.modulemap').write_text('framework module MessUSDTBB { umbrella header "MessUSDTBB.h" export * }\n')
native_framework = frameworks / 'MessUSDNative.framework/Versions/A'
shutil.copy2(repo / 'Native/include/MessUSDNative.h', native_framework / 'Headers')
shutil.copy2(repo / 'Native/include/module.modulemap', native_framework / 'Modules')
run('xcrun', 'clang++', '-std=c++17', '-O2', '-arch', args.arch, '-mmacosx-version-min=15.6',
    '-fvisibility=hidden', '-fvisibility-inlines-hidden', '-dynamiclib',
    '-I', usd / 'include', '-I', tbb / 'include', '-I', repo / 'Native/include',
    repo / 'Native/Bridge/MessUSDNative.cpp', '-Wl,-force_load,' + str(usd / 'lib/libusd_m.a'),
    tbb_library, '-lz', '-framework', 'Foundation', '-Wl,-dead_strip',
    '-Wl,-install_name,@rpath/MessUSDNative.framework/Versions/A/MessUSDNative',
    '-o', native_framework / 'MessUSDNative')
run('strip', '-x', native_framework / 'MessUSDNative')
(frameworks / 'build-inputs.json').write_text(json.dumps({
    'architecture': args.arch,
    'sourceSHA256': {str(path.relative_to(repo)): hashlib.sha256(path.read_bytes()).hexdigest()
        for path in [repo / 'Native/Bridge/MessUSDNative.cpp', repo / 'Native/include/MessUSDNative.h']}
}, indent=2) + '\n')
print('Native frameworks built:', frameworks, flush=True)
