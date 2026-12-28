"""Regression tests and exhaustive finite-state check of the stick's boot sequence."""
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest
from unittest.mock import patch

FILES = Path(__file__).resolve().parents[2] / 'nura/files'
install = runpy.run_path(str(FILES / 'linux-menu'))['install']


class BootFiles(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.boot = Path(tmp.name)
        self.cfg = self.boot / 'grub2/grub.cfg'
        self.entry = self.boot / 'loader/entries/test.conf'
        self.cfg.parent.mkdir()
        self.entry.parent.mkdir(parents=True)
        self.cfg.write_text('original')
        for file in ('vmlinuz-test', 'initramfs-test.img'):
            (self.boot / file).write_text('test')
        self.options = 'quiet root=UUID=installed rootflags=subvol=root $tuned_params'
        self.entry.write_text('linux /vmlinuz-test\noptions ' + self.options)
        sync = patch('os.sync')
        sync.start()
        self.addCleanup(sync.stop)

    def test_interrupted_publication(self):
        for cut in (1, 2):
            with patch('os.sync', side_effect=[None] * (cut - 1) + [InterruptedError]):
                with self.assertRaises(InterruptedError):
                    install(self.boot, 'test')
            if cut == 1:
                self.assertEqual(self.cfg.read_text(), 'original')
            else:
                self.assertTrue(self.cfg.read_text().startswith('# neo-stick triple boot\n'))
        menu = self.cfg.read_text()
        install(self.boot, 'test')
        self.assertEqual(self.cfg.read_text(), menu)
        self.assertEqual(self.cfg.with_name('aurora.cfg').read_text(), 'original')
        self.assertIn('set default=0', menu)
        self.assertLess(menu.index("menuentry 'NURA'"), menu.index("menuentry 'Omarchy'"))
        self.assertEqual([line.strip() for line in menu.splitlines() if line.strip().startswith('linux ')],
                         ['linux /vmlinuz-test ' + self.options.replace('subvol=root', 'subvol=' + sub)
                          for sub in ('root', 'omarchy')])
        self.assertEqual(menu.count('initrd /initramfs-test.img $tuned_initrd'), 2)
        self.assertIn('configfile ($root)/grub2/aurora.cfg', menu)

    def test_replay_after_publication_never_reenters_account_setup(self):
        install(self.boot, 'test')
        script = (FILES / 'prepare-omarchy').read_text()
        # Run only the guard. The sentinel stands for all account mutations.
        guard = script.split('read -r name', 1)[0].replace('/var/lib/aurora/firstboot', str(self.boot))
        guard = guard.replace('/boot/grub2/grub.cfg', str(self.cfg)) + 'exit 42\n'
        ready = self.boot / 'omarchy-ready'
        self.assertNotEqual(subprocess.run(['bash', '-c', guard]).returncode, 0)
        self.assertFalse(ready.exists())
        (self.boot / 'disk-rekeyed').write_text('yes')
        pending = self.boot / "pending"
        pending.touch()
        self.assertNotEqual(subprocess.run(["bash", "-c", guard]).returncode, 0)
        self.assertFalse(ready.exists())
        pending.unlink()
        subprocess.run(['bash', '-c', guard], check=True)
        self.assertTrue(ready.exists())
        self.cfg.write_text('original')
        self.assertEqual(subprocess.run(['bash', '-c', guard]).returncode, 42)

    def test_invalid_entry_keeps_original(self):
        for options in ('quiet', 'root=UUID= rootflags=subvol=root', self.options + ' root=/dev/test',
                        self.options + ' rootflags=subvol=home'):
            self.entry.write_text('linux /vmlinuz-test\noptions ' + options)
            with self.assertRaises(ValueError):
                install(self.boot, 'test')
            self.assertEqual(self.cfg.read_text(), 'original')

    def test_mounts(self):
        rows = ['UUID=final / btrfs compress=zstd,subvol=root 0 0',
                'UUID=final /home btrfs subvol=home 0 0',
                'UUID=b /boot ext4 defaults 0 0', 'UUID=e /boot/efi vfat defaults 0 0']
        for table in (rows, rows[1:], rows + rows[:1]):
            result = subprocess.run(['sh', FILES / 'omarchy-fstab', '-'], text=True,
                                    input='\n'.join(table), capture_output=True)
            self.assertEqual(result.returncode == 0, table == rows)
            if not result.returncode:
                self.assertEqual(result.stdout.splitlines(), [rows[0].replace('root', 'omarchy'),
                                                             rows[1].replace('=home', '=omarchy-home')])


# Durable checkpoints. Each edge assumes an atomic write or a resumable
# operation. Apple approval is required. A partial disk write can instead
# stop safely in macOS. Real firmware and filesystem behavior need VM/device tests.
def transitions(state):
    phase, screen, menu = state
    if phase == 'new':
        yield 'prepare', ('writing', 'install', False)
    elif screen == 'install-resume':
        yield 'retry', ('writing', 'install', False)
    if phase == 'writing' and screen == 'install':
        yield 'finish copy', ('copied', 'picker', False)
        yield 'partial write', ('stopped', 'macOS', False)
    if screen == 'picker':
        yield 'macOS', (phase, 'macOS', menu)
        if phase == 'copied':
            yield 'approve', ('approved', 'NURA', False)
        elif phase not in ('new', 'writing', 'stopped'):
            yield 'Linux', (phase, 'menu' if menu else 'NURA', menu)
    if screen == 'NURA':
        for before, after in [('approved', 'encrypted'), ('encrypted', 'rekeyed'),
                              ('rekeyed', 'mounted'), ('mounted', 'account'),
                              ('account', 'prepared')]:
            if phase == before:
                yield after, (after, 'NURA', False)
        if phase == 'prepared' and not menu:
            yield 'publish', (phase, screen, True)
    if screen == 'menu':
        for choice in ('NURA', 'Omarchy', 'recovery'):
            yield choice, (phase, choice, menu)
    # Loss of power discards mounts. A published menu survives even if
    # shutdown interrupts the subsequent systemd completion marker.
    if phase == 'new':
        yield 'cut', (phase, 'install', False)
    elif phase == 'writing':
        yield 'cut', (phase, 'install-resume', False)
    else:
        yield 'cut', ('rekeyed' if phase == 'mounted' else phase, 'picker', menu)


class Model(unittest.TestCase):
    def test_all_reachable_states(self):
        pending = [('new', 'install', False)]
        graph = {}
        while pending:
            state = pending.pop()
            if state in graph:
                continue
            phase, screen, menu = state
            if menu or screen in ('menu', 'Omarchy'):
                self.assertEqual(phase, 'prepared')
                self.assertTrue(menu)
            graph[state] = dict(transitions(state))
            if menu:
                self.assertTrue(all(target[2] for target in graph[state].values()))
            pending.extend(graph[state].values())
        # Backwards reachability checks possible recovery, not progress
        # under infinite interruptions or a user who never approves Linux.
        for goal in ('macOS', 'NURA', 'Omarchy', 'recovery'):
            reachable = {s for s in graph if s[1] == goal}
            while True:
                more = {s for s, edges in graph.items() if reachable.intersection(edges.values())}
                if more <= reachable:
                    break
                reachable.update(more)
            self.assertFalse({s for s in graph if goal == 'macOS' or s[0] != 'stopped'} - reachable)
        print(f'{len(graph)} states, {sum(map(len, graph.values()))} transitions checked')


if __name__ == '__main__':
    unittest.main()
