#!/usr/bin/env python3
"""Fetch pinned native source archives into the centralized build cache."""
import hashlib
import os
from pathlib import Path
import tarfile
import urllib.request

cache = Path(os.environ.get('MESS_BUILD_CACHE_ROOT', Path.home() / 'Library/Developer/Xcode/DerivedData/MESS-LocalBuilds')) / 'MessUSDZImportKit' / 'native'
cache.mkdir(parents=True, exist_ok=True)
for name, repo, revision, checksum in [
    ('OpenUSD', 'PixarAnimationStudios/OpenUSD', 'cb5613f6da7c61b56fe86dbe8cc1cbe9f0d84ef1', '95d860bd34c307eb439f4607e03d3c72bc58ebd78b4661da1bcaa208daabaf91'),
    ('oneTBB', 'oneapi-src/oneTBB', '06ce6212da6710f4bb2d20a1904b018aa44069bf', 'f588cbd1635ebe2dbc1ac4a82e7bcf9aa90be40c98259b237bb7ae288fac269e'),
]:
    destination = cache / name
    marker = destination / '.source-revision'
    if destination.exists():
        if not marker.exists() or marker.read_text().strip() != revision:
            raise SystemExit(f'{destination}: cached source revision does not match; move it aside before fetching')
        print(destination)
        continue
    archive = cache / f'{name}-{revision}.tar.gz'
    urllib.request.urlretrieve(f'https://codeload.github.com/{repo}/tar.gz/{revision}', archive)
    actual = hashlib.sha256(archive.read_bytes()).hexdigest()
    if actual != checksum: raise SystemExit(f'{name}: source archive checksum mismatch')
    with tarfile.open(archive) as source:
        source.extractall(cache, filter='data')
    (cache / f'{name}-{revision}').rename(destination)
    marker.write_text(revision + '\n')
