"""The NURA package: only the system changes, and the sealed catalog matches the files."""
import hashlib
import importlib.util
import json
import pathlib
import subprocess
import sys
import tempfile
import unittest
import zipfile

SOURCE = pathlib.Path(__file__).resolve().parents[2] / 'nura'
spec = importlib.util.spec_from_file_location('payload', SOURCE / 'payload.py')
payload = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
spec.loader.exec_module(payload)


class Payload(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.work = pathlib.Path(folder.name)
        self.files = {'boot.img': b'boot' * 9000, 'esp/EFI/BOOT/grub.cfg': b'menu\n', 'root.img': b'fedora' * 9000}
        self.archive = self.work / 'fedora.zip'
        with zipfile.ZipFile(self.archive, 'w') as package:
            for name, data in self.files.items():
                package.writestr(name, data)
        self.metadata = self.work / 'fedora.json'
        self.metadata.write_text(json.dumps({'os_list': [{
            'name': 'Aurora Fedora Remix (gnome)', 'package': 'fedora.zip', 'icon': 'aurora-volume.icns',
            'aurora_install_ids': {'root_uuid': 'x'},
            'partitions': [{'name': 'Boot', 'size': '36000B', 'image': 'boot.img'},
                           {'name': 'Root', 'size': '54000B', 'image': 'root.img', 'expand': True}]}]}))
        self.root = self.work / 'nura.img'
        self.root.write_bytes(b'nura' * 70000)
        here = self.work / 'nura'
        here.mkdir()
        catalog = json.loads((SOURCE / 'aurora-catalog.json').read_text())
        catalog['models'][0].update(metadataDigest=payload.sha256(self.metadata), payloadDigest=payload.sha256(self.archive))
        (here / 'aurora-catalog.json').write_text(json.dumps(catalog))
        (here / 'aurora-helper.json').write_bytes((SOURCE / 'aurora-helper.json').read_bytes())
        self.saved, payload.HERE, payload.PART = (payload.HERE, payload.PART), here, 100
        self.addCleanup(lambda: (setattr(payload, 'HERE', self.saved[0]), setattr(payload, 'PART', self.saved[1])))

    def build(self):
        sys.argv = ['payload.py', *map(str, (self.archive, self.metadata, self.root, 'https://example.org/r', self.work / 'out'))]
        payload.main()
        return self.work / 'out'

    def test_only_the_system_changes_and_everything_matches_the_catalog(self):
        out = self.build()
        release = out / 'Profiles/nura-gnome'
        model, = json.loads((release / 'catalog.json').read_text())['models']
        joined = b''.join((out / part['fileName']).read_bytes() for part in model['payloadArtifact']['parts'])
        self.assertGreater(len(model['payloadArtifact']['parts']), 1)
        self.assertEqual(model['payloadDigest'], 'sha256:' + hashlib.sha256(joined).hexdigest())
        self.assertEqual(model['payloadArtifact']['sizeBytes'], len(joined))
        for part in model['payloadArtifact']['parts']:
            self.assertEqual(part['sha256'], payload.sha256(out / part['fileName']))
        (self.work / 'joined.zip').write_bytes(joined)
        with zipfile.ZipFile(self.work / 'joined.zip') as package:
            got = {name: package.read(name) for name in package.namelist()}
        self.assertEqual(got, {**self.files, 'root.img': self.root.read_bytes()})
        metadata = out / 'installer-data-nura-gnome.json'
        self.assertEqual(model['metadataDigest'], payload.sha256(metadata))
        system, = json.loads(metadata.read_text())['os_list']
        self.assertEqual((system['layout_kind'], system['installation_profile'], system['default_os_name']),
                         ('nura-btrfs-v1', 'nura-gnome', 'NURA'))
        self.assertEqual([p['size'] for p in system['partitions']], ['36000B', '280000B'])
        self.assertEqual(system['aurora_install_ids'], {'root_uuid': 'x'})

    def test_the_signature_is_valid_and_the_key_is_gone(self):
        release = self.build() / 'Profiles/nura-gnome'
        public = (release / 'trust-root.ed25519.pub').read_bytes()
        self.assertEqual(len(public), 32)
        (self.work / 'public.der').write_bytes(bytes.fromhex('302a300506032b6570032100') + public)
        verify = ['openssl', 'pkeyutl', '-verify', '-rawin', '-pubin', '-keyform', 'DER', '-inkey', str(self.work / 'public.der'),
                  '-sigfile', str(release / 'catalog.json.sig'), '-in', str(release / 'catalog.json')]
        self.assertEqual(subprocess.run(verify, capture_output=True).returncode, 0)
        self.assertEqual(json.loads((release / 'release.json').read_text())['trust_root_fingerprint'],
                         'sha256:' + hashlib.sha256(public).hexdigest())
        self.assertEqual([p.name for p in self.work.rglob('*.pem')], [])

    def test_an_unexpected_aurora_image_is_refused(self):
        self.archive.write_bytes(self.archive.read_bytes() + b'x')
        with self.assertRaises(SystemExit):
            self.build()


if __name__ == '__main__':
    unittest.main()
