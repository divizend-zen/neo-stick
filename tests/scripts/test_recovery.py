"""recovery.sh, the part a person sees, on a simulated new Mac."""
import os, pathlib, shutil, subprocess, tempfile, unittest

STICK = pathlib.Path(__file__).resolve().parents[2] / 'stick'
SCRIPT = STICK / 'Set up this Mac.app/Contents/Resources/recovery.sh'
VOLUME = '    +-> Volume disk3s5 X\n        APFS Volume Disk (Role):   {} (Data)\n        Name:                      Data (Case-insensitive)\n'
DISKUTIL = '''#!/bin/bash
case "$1" in
  apfs) cat "$MAC/volumes" ;;
  info) [ ! -e "$MAC/mounted" ] || printf '   Device Node: /dev/%s\\n   Mount Point:               %s\\n' "$2" "$DATA" ;;
  mount) [ ! -e "$MAC/locked" ] || exit 1; : > "$MAC/mounted" ;;
esac
'''


class Recovery(unittest.TestCase):
    def setUp(self):
        self.dir = pathlib.Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.dir)
        self.stick, self.data, self.mac, self.bin = (self.dir / n for n in ('NEO STICK', 'Data', 'mac', 'bin'))
        shutil.copytree(STICK, self.stick)
        (self.stick / 'neo-stick/settings.txt').write_text('USER_NAME=anna\n')
        (self.data / 'private/var/db/dslocal/nodes/Default/users').mkdir(parents=True)
        for name in ('_spotlight', 'root', 'daemon', 'nobody'):
            (self.data / f'private/var/db/dslocal/nodes/Default/users/{name}.plist').write_text('')
        (self.data / 'private/var/db/.AppleSetupTermsOfService').write_text('')
        self.mac.mkdir()
        self.bin.mkdir()
        (self.mac / 'volumes').write_text(VOLUME.format('disk3s5'))
        for name, text in dict(diskutil=DISKUTIL, chown='#!/bin/sh\n', reboot='#!/bin/sh\n: > "$MAC/restarted"\n').items():
            (self.bin / name).write_text(text)
            (self.bin / name).chmod(0o755)

    def start(self, typed='Winter2026\nWinter2026\n'):
        script = self.stick / SCRIPT.relative_to(STICK)
        done = subprocess.run(['bash', str(script)], input=typed, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                              env=dict(PATH=f"{self.bin}:{os.environ['PATH']}", MAC=str(self.mac), DATA=str(self.data), NEO_PAUSE='0'))
        self.assertNotIn('Winter2026', done.stdout)
        return done.stdout

    def snapshot(self):
        return sorted(str(p) for p in self.data.rglob('*'))

    def refused(self, reason, **options):
        before = self.snapshot()
        self.assertIn(reason, text := self.start(**options))
        self.assertIn('Nothing was changed.', text)
        self.assertEqual(self.snapshot(), before)
        self.assertFalse((self.mac / 'restarted').exists())

    def prepared(self):
        target = self.data / 'private/var/neo-stick'
        self.assertEqual((target / 'password').read_text(), 'Winter2026\n')
        self.assertEqual((target / 'password').stat().st_mode & 0o777, 0o600)
        self.assertEqual(target.stat().st_mode & 0o777, 0o700)
        self.assertEqual((target / 'stage').read_text(), 'user\n')
        self.assertTrue((target / 'linux/neo-owner/owner.sh').exists())
        self.assertEqual((self.data / 'Library/LaunchDaemons/com.divizend.neo-stick.plist').stat().st_mode & 0o777, 0o644)
        self.assertTrue((self.data / 'private/var/db/.AppleSetupDone').exists())
        self.assertFalse((self.data / 'private/var/db/.AppleSetupTermsOfService').exists())
        self.assertTrue((self.mac / 'restarted').exists())
        self.assertNotIn('Winter2026', (self.stick / 'neo-stick-log.txt').read_text())

    def test_a_new_mac(self):
        self.assertIn('Done.', self.start())
        self.prepared()

    def test_the_password_is_asked_until_it_works(self):
        text = self.start('kurs\nzu lang mit Leerzeichen\nXylophonz1\nWinter2026\nWinter2027\nWinter2026\nWinter2026\n')
        for message in ('at least 8 characters.', 'only the letters a to x', 'were different'):
            self.assertIn(message, text)
        self.prepared()

    def wifi(self, settings, typed):
        (self.stick / 'neo-stick/settings.txt').write_text(f'USER_NAME=anna\n{settings}LINUX_KEYBOARD=de\n')
        text = self.start('Winter2026\nWinter2026\n' + typed)
        self.prepared()
        self.assertNotIn('funk', (self.stick / 'neo-stick-log.txt').read_text())
        lines = (self.data / 'private/var/neo-stick/settings.txt').read_text().splitlines()
        return text, dict(line.split('=', 1) for line in lines)

    def test_the_wifi_password_is_asked_when_windows_kept_it(self):
        text, there = self.wifi('WIFI_NAME=Test WLAN\nWIFI_PASSWORD=\nWIFI_ASK=yes\n', 'funk\nfunk zwei&"\\n\nn\nfunk & "drei" \\1\n\n')
        self.assertIn('8 to 63 characters', text)
        self.assertEqual(there, dict(USER_NAME='anna', LINUX_KEYBOARD='de', WIFI_NAME='Test WLAN', WIFI_PASSWORD='funk & "drei" \\1'))

    def test_the_wifi_is_asked_when_there_was_none(self):
        _, there = self.wifi('WIFI_NAME=\nWIFI_PASSWORD=\nWIFI_ASK=yes\n', '\nCafé = 1\n\n\n')
        self.assertEqual((there['WIFI_NAME'], there['WIFI_PASSWORD']), ('Café = 1', ''))

    def test_a_known_wifi_is_not_asked(self):
        text, there = self.wifi('WIFI_NAME=Test WLAN\nWIFI_PASSWORD=funkfunk\nWIFI_ASK=no\n', '')
        self.assertNotIn('Wi-Fi password', text)
        self.assertEqual(there['WIFI_PASSWORD'], 'funkfunk')

    def test_somebody_uses_the_mac(self):
        (self.data / 'private/var/db/dslocal/nodes/Default/users/julia.plist').write_text('')
        self.refused('already been set up')

    def test_the_setup_was_finished_before(self):
        (self.data / 'private/var/db/.AppleSetupDone').write_text('')
        self.refused('already been set up')

    def test_the_disk_is_locked(self):
        (self.mac / 'locked').write_text('')
        self.refused('somebody already uses it')

    def test_two_systems(self):
        (self.mac / 'volumes').write_text(VOLUME.format('disk3s5') + VOLUME.format('disk4s5'))
        self.refused('more than one macOS')

    def test_no_macos(self):
        (self.mac / 'volumes').write_text('')
        self.refused('No macOS was found')

    def test_an_incomplete_stick(self):
        (self.stick / 'neo-stick/settings.txt').unlink()
        self.refused('Prepare it again')

    def test_closing_the_window_changes_nothing(self):
        before = self.snapshot()
        self.start('')
        self.assertEqual(self.snapshot(), before)


if __name__ == '__main__':
    unittest.main()
