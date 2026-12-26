#!/usr/bin/env python3
"""payload.py AURORA_ZIP AURORA_METADATA NURA_ROOT_IMG BASE_URL OUTPUT_DIR

Make from Aurora's published Fedora image the same package with NURA in it, and
the profile that lets the installer app write it. The app only writes images
from a signed catalog that is sealed into it. As this app is built for one
stick, the catalog is signed with a key that is made here and never stored.
Everything that starts the Mac (start partition, boot.img) stays byte for byte.
"""
import copy
import hashlib
import json
import pathlib
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile

HERE = pathlib.Path(__file__).resolve().parent
PROFILE, TITLE, LAYOUT = 'nura-gnome', 'NURA', 'nura-btrfs-v1'
PART = 1 << 30  # GitHub takes files up to 2 GiB. Aurora uses 1 GiB parts as well.


def sha256(path):
    with open(path, 'rb') as file:
        return 'sha256:' + hashlib.file_digest(file, 'sha256').hexdigest()


def repack(source, root, target):
    with zipfile.ZipFile(source) as old, \
            zipfile.ZipFile(target, 'w', zipfile.ZIP_DEFLATED, compresslevel=3, allowZip64=True) as new:
        for info in old.infolist():
            fresh = zipfile.ZipInfo(info.filename, info.date_time)
            fresh.external_attr, fresh.compress_type = info.external_attr, zipfile.ZIP_DEFLATED
            data = open(root, 'rb') if info.filename == 'root.img' else old.open(info)
            fresh.file_size = root.stat().st_size if info.filename == 'root.img' else info.file_size
            with data, new.open(fresh, 'w') as out:
                shutil.copyfileobj(data, out, 8 << 20)


def describe(metadata, root, package):
    described = copy.deepcopy(metadata)
    system, = described['os_list']
    system.update(name=f'{TITLE} (gnome)', default_os_name=TITLE, package=package,
                  layout_kind=LAYOUT, installation_profile=PROFILE)
    partition, = (p for p in system['partitions'] if p.get('image') == 'root.img')
    partition['size'] = f'{root.stat().st_size}B'
    return described


def split(package, base_url, output):
    parts = []
    with open(package, 'rb') as source:
        while data := source.read(PART):
            part = output / f'{package.name}.part{len(parts):02d}'
            part.write_bytes(data)
            parts.append({'sourceURL': f'{base_url}/{part.name}', 'fileName': part.name,
                          'sizeBytes': len(data), 'sha256': sha256(part)})
    return parts


def seal(catalog, release, base_url, helper_requirement):
    release.mkdir(parents=True)
    document = (json.dumps(catalog, indent=2) + '\n').encode()
    (release / 'catalog.json').write_bytes(document)
    with tempfile.TemporaryDirectory() as folder:
        key = pathlib.Path(folder) / 'key.pem'
        openssl = lambda *words: subprocess.run(('openssl', *map(str, words)), check=True, capture_output=True).stdout
        openssl('genpkey', '-algorithm', 'ed25519', '-out', key)
        public = openssl('pkey', '-in', key, '-pubout', '-outform', 'DER')[-32:]
        openssl('pkeyutl', '-sign', '-rawin', '-inkey', key, '-in', release / 'catalog.json',
                '-out', release / 'catalog.json.sig')
    (release / 'trust-root.ed25519.pub').write_bytes(public)
    channels = {'stable': 'stable', 'rc': 'rc', 'testing': 'testing', 'edge': 'edge-alpha'}
    (release / 'release.json').write_text(json.dumps({
        'schema_version': 3, 'default_channel': catalog['channel'],
        'channels': {name: {'catalog_url': f'{base_url}/{path}.signed.json'} for name, path in channels.items()},
        'trust_root_fingerprint': 'sha256:' + hashlib.sha256(public).hexdigest(),
        **helper_requirement}, indent=2) + '\n')


def main():
    archive, metadata_file, root, base_url, output = sys.argv[1:]
    archive, metadata_file, root, output = map(pathlib.Path, (archive, metadata_file, root, output))
    catalog = json.loads((HERE / 'aurora-catalog.json').read_text())
    model, = catalog['models']
    if sha256(metadata_file) != model['metadataDigest'] or sha256(archive) != model['payloadDigest']:
        sys.exit('the Aurora image is not the one in nura/aurora-catalog.json')
    output.mkdir(parents=True)
    issued = time.gmtime()
    package = output / f"{PROFILE}-{time.strftime('%Y%m%d%H%M', issued)}.zip"
    repack(archive, root, package)
    metadata = output / f'installer-data-{PROFILE}.json'
    metadata.write_text(json.dumps(describe(json.loads(metadata_file.read_text()), root, package.name), indent=2) + '\n')
    model.update(metadataDigest=sha256(metadata), payloadDigest=sha256(package), installationProfile=PROFILE,
                 evidenceRevision=package.stem)
    model['metadataArtifact'] = {'sourceURL': f'{base_url}/{metadata.name}', 'fileName': metadata.name,
                                 'sizeBytes': metadata.stat().st_size}
    model['payloadArtifact'] = {'sourceURL': f'{base_url}/{package.name}', 'fileName': package.name,
                                'sizeBytes': package.stat().st_size, 'parts': split(package, base_url, output)}
    package.unlink()
    catalog.update(sequence=int(time.mktime(issued)), issuedAt=time.strftime('%Y-%m-%dT%H:%M:%SZ', issued))
    helper = json.loads((HERE / 'aurora-helper.json').read_text())
    seal(catalog, output / 'Profiles' / PROFILE, base_url, helper)
    print(json.dumps(model, indent=2))


if __name__ == '__main__':
    main()
