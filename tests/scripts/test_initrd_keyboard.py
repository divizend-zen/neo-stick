"""The keyboard add-on for the initrd: read, add, replace, and what the kernel sees."""
import os
import pathlib
import subprocess
import tempfile
import unittest

TOOL = pathlib.Path(__file__).resolve().parents[2] / 'nura/files/initrd-keyboard'


class InitrdKeyboard(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.work = pathlib.Path(folder.name)
        tree = self.work / 'tree/etc'
        tree.mkdir(parents=True)
        (tree / 'vconsole.conf').write_text('KEYMAP=us\nXKBLAYOUT=us\n')
        (tree / 'other').write_text('odd')
        self.base = subprocess.run('find . | sed "s,^[.]/,," | cpio -o -H newc 2>/dev/null', shell=True, cwd=self.work / 'tree',
                                   check=True, capture_output=True).stdout.rstrip(b'\0') + b'\0\0\0\0\0'
        self.image = self.work / 'initramfs-7.img'
        self.image.write_bytes(self.base)
        self.config = self.work / 'vconsole.conf'
        for name in ('dracut', 'lsinitrd'):
            (self.work / name).symlink_to(TOOL)
        self.environment = {**os.environ, 'NEO_BOOT': str(self.work), 'NEO_VCONSOLE': str(self.config)}

    def run_tool(self, name, *words):
        return subprocess.run(['python3', '-B', str(self.work / name), *words], env=self.environment, capture_output=True, text=True)

    def test_reads_adds_and_replaces(self):
        read = lambda: self.run_tool('lsinitrd', str(self.image), '-f', 'etc/vconsole.conf').stdout
        self.assertEqual(read(), 'KEYMAP=us\nXKBLAYOUT=us\n')
        self.assertRegex(self.run_tool('lsinitrd', str(self.image)).stdout, r'\setc/vconsole.conf$')
        sizes = set()
        for keymap in ('de', 'fr', 'de'):
            self.config.write_text(f'KEYMAP={keymap}\nXKBLAYOUT={keymap}\n')
            self.assertEqual(self.run_tool('dracut', '--regenerate-all', '--force').returncode, 0)
            self.assertEqual(read(), self.config.read_text())
            data = self.image.read_bytes()
            self.assertTrue(data.startswith(self.base))
            sizes.add(len(data))
        self.assertEqual(len(sizes), 1)  # replaced, not piled up
        added = data[-(-len(self.base) // 4) * 4:]
        out = self.work / 'out'
        out.mkdir()
        subprocess.run(['cpio', '-i', '-d', '--quiet'], input=added, cwd=out, check=True)
        self.assertEqual((out / 'etc/vconsole.conf').read_text(), self.config.read_text())

    def test_a_compressed_initrd_as_aurora_ships_it(self):
        self.base = subprocess.run(['zstd', '-cq'], input=self.base, capture_output=True, check=True).stdout
        self.image.write_bytes(self.base)
        self.test_reads_adds_and_replaces()

    def test_refuses_everything_else(self):
        for words in (('--kver', '7'), (), ('--force',)):
            self.assertNotEqual(self.run_tool('dracut', *words).returncode, 0)
        self.assertEqual(self.image.read_bytes(), self.base)


if __name__ == '__main__':
    unittest.main()
