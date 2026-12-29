"""Build and check both installers without opening Finder or installing anything."""
import hashlib
from pathlib import Path
import plistlib
import subprocess
import tempfile
import zipfile
from ds_store import DSStore

ROOT = Path(__file__).resolve().parents[1]
APP = 'Onlook 账号切换.app'
INFO = plistlib.loads((ROOT / 'Sources/OnlookSwitchApp/Info.plist').read_bytes())
VERSION = INFO['CFBundleShortVersionString']
OUT = ROOT / 'dist' / VERSION
NAME = 'OnlookSwitch-macOS'


def run(*args):
    subprocess.run(args, cwd=ROOT, check=True)


def digest(path):
    checksum = hashlib.sha256()
    with path.open('rb') as stream:
        for chunk in iter(lambda: stream.read(256 * 1024), b''):
            checksum.update(chunk)
    return checksum.hexdigest()


def verify(app):
    run('codesign', '--verify', '--strict', app)
    for src in (OUT / APP).rglob('*'):
        if src.is_file():
            target = app / src.relative_to(OUT / APP)
            if digest(src) != digest(target):
                raise ValueError(f'Changed payload: {target}')


def disk_image(tmp, payload):
    image = OUT / (NAME + '.dmg')
    (payload / 'Applications').symlink_to('/Applications')
    with DSStore.open(str(payload / '.DS_Store'), 'w+') as ds:
        ds['.']['bwsp'] = {'ShowToolbar': False, 'ShowStatusBar': False, 'ShowPathbar': False,
                           'ShowSidebar': False, 'WindowBounds': '{{180, 150}, {540, 260}}'}
        ds['.']['vstl'] = ('type', b'icnv')
        ds['.']['icvp'] = dict(viewOptionsVersion=1, arrangeBy='none', iconSize=100.0,
                               textSize=13.0, labelOnBottom=True, showItemInfo=False, showIconPreview=True)
        ds[APP]['Iloc'] = (135, 118)
        ds['Applications']['Iloc'] = (405, 118)
    run('hdiutil', 'create', '-srcfolder', payload, '-volname', 'Onlook Switch  →  Applications',
        '-fs', 'HFS+', '-format', 'UDZO', '-imagekey', 'zlib-level=9', '-ov', image)
    run('hdiutil', 'verify', image)
    mount = tmp / 'mounted'
    run('hdiutil', 'attach', '-readonly', '-nobrowse', '-noautoopen', '-mountpoint', mount, image)
    try:
        verify(mount / APP)
        if (mount / 'Applications').readlink() != Path('/Applications'):
            raise ValueError('Invalid drag destination')
        with DSStore.open(str(mount / '.DS_Store'), 'r') as ds:
            if ds[APP]['Iloc'][0] >= ds['Applications']['Iloc'][0]:
                raise ValueError('Invalid Finder layout')
    finally:
        run('hdiutil', 'detach', mount)


def installer(tmp, payload):
    components = tmp / 'components.plist'
    components.write_bytes(plistlib.dumps([dict(RootRelativeBundlePath=APP, BundleIsRelocatable=False,
        BundleHasStrictIdentifier=True, BundleIsVersionChecked=True, BundleOverwriteAction='upgrade')]))
    pkg = OUT / (NAME + '.pkg')
    part = tmp / 'OnlookSwitch.pkg'
    run('pkgbuild', '--root', payload, '--component-plist', components, '--install-location', '/Applications',
        '--identifier', INFO['CFBundleIdentifier'] + '.pkg', '--version', VERSION, '--ownership', 'recommended', part)
    requirements = tmp / 'requirements.plist'
    requirements.write_bytes(plistlib.dumps({'os': [INFO['LSMinimumSystemVersion']], 'arch': ['arm64']}))
    run('productbuild', '--product', requirements, '--package', part, pkg)
    expanded = tmp / 'expanded'
    run('pkgutil', '--expand-full', pkg, expanded)
    apps = list(expanded.glob('*/Payload/*.app'))
    if len(apps) != 1 or apps[0].name != APP or list(expanded.glob('*/Scripts')):
        raise ValueError('Unexpected PKG layout')
    verify(apps[0])


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(prefix='onlook-release-') as directory:
        tmp = Path(directory)
        run('./scripts/package.sh', tmp / 'build')
        archive = tmp / 'build' / (NAME + '.zip')
        with zipfile.ZipFile(archive) as z:
            if z.testzip():
                raise ValueError('ZIP checksum failed')
        OUT.mkdir(exist_ok=True, parents=True)
        run('ditto', archive, OUT / archive.name)
        run('ditto', tmp / 'build' / APP, OUT / APP)
        payload = tmp / 'payload'
        run('ditto', '--norsrc', '--noextattr', tmp / 'build' / APP, payload / APP)
        installer(tmp, payload)
        disk_image(tmp, payload)
        files = [OUT / (NAME + '.' + ext) for ext in ('zip', 'dmg', 'pkg')]
        sums = ''.join(f'{digest(f)}  {f.name}\n' for f in files)
        (OUT / 'SHA256SUMS.txt').write_text(sums)
        print(sums)
