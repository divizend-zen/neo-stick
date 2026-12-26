"""first-boot.sh on a simulated Mac, including a power cut at every single command."""
import concurrent.futures, os, pathlib, shutil, subprocess, tarfile, tempfile, unittest

HERE = pathlib.Path(__file__).resolve().parent
STICK = HERE.parent.parent / 'stick' / 'neo-stick'
COMMANDS = ('id sysadminctl sw_vers curl networksetup softwareupdate startosinstall pmset stat defaults killall '
            'caffeinate chown systemsetup reboot shutdown sync mkuser aurora preset point').split()
OFFER = ('Software Update found the following new or updated software:\n* Label: macOS Golden Gate {0}-{0}\n'
         '\tTitle: macOS Golden Gate {0}, Version: {0}, Size: 9000000KiB, Recommended: YES, Action: restart,\n')


class Mac:
    def __init__(self, **state):
        self.dir = pathlib.Path(tempfile.mkdtemp())
        self.root, self.home, self.bin, self.state = (self.dir / n for n in ('root', 'root/neo', 'bin', 'mac'))
        for folder in (self.home, self.bin, self.state, self.root / 'Library/LaunchDaemons', self.root / 'private/var/db',
                       self.root / 'private/var/log', self.root / 'Volumes/NEO/neo-stick'):
            folder.mkdir(parents=True, exist_ok=True)
        for name in COMMANDS:
            shutil.copy(HERE / 'fake-mac', self.bin / name)
        for name, text in dict(dict(macos='26.4', password='Winter2026', offers=OFFER.format('27.2')), **state).items():
            if text is not None:
                (self.state / name.replace('_', '-')).write_text(text + '\n')
        shutil.copy(STICK / 'first-boot.sh', self.home)
        shutil.copy(STICK / 'first-boot.sh', self.root / 'Volumes/NEO/neo-stick')
        (self.home / 'settings.txt').write_text(
            'USER_NAME=anna\r\nFULL_NAME=Anna Test\r\nWIFI_NAME=Test WLAN\r\nWIFI_PASSWORD=geheim\r\n'
            'MAC_KEYBOARD=com.apple.keylayout.German\r\nMAC_KEYBOARD_ID=3\r\nMAC_KEYBOARD_NAME=German\r\n'
            'LINUX_LANGUAGE=de_DE.UTF-8\r\nLINUX_KEYBOARD=de\r\nTIME_ZONE=Europe/Berlin\r\n')
        (self.home / 'password').write_text('Winter2026\n')
        (self.home / 'stage').write_text('user\n')
        (self.home / 'mkuser.sh').write_text(f'exec "{self.bin}/mkuser" "$@"\n')
        (self.home / 'linux-preset.sh').write_text(f'exec "{self.bin}/preset"\n')
        program = self.dir / 'Aurora Installer.app/Contents/MacOS/Fake'
        program.parent.mkdir(parents=True)
        program.write_text(f'#!/bin/bash\nexec "{self.bin}/aurora" "$@"\n')
        program.chmod(0o755)
        with tarfile.open(self.home / 'aurora.tar', 'w') as tar:
            tar.add(self.dir / 'Aurora Installer.app', 'Aurora Installer.app')
        self.job = self.root / 'Library/LaunchDaemons/com.divizend.neo-stick.plist'
        self.job.write_text('x')
        self.setup_done = self.root / 'private/var/db/.AppleSetupDone'
        self.setup_done.write_text('')
        self.log = self.root / 'private/var/log/neo-stick.log'

    def has(self, name):
        return (self.state / name).exists()

    def read(self, name):
        return (self.state / name).read_text().strip() if self.has(name) else ''

    def run(self, cut_at=0):
        """Start the Mac again and again, as launchd would, until it stays off or the job is gone."""
        for _ in range(12):
            if not self.job.exists():
                break
            (self.state / 'event').unlink(missing_ok=True)
            shutil.rmtree(self.state / 'counting', ignore_errors=True)  # held by a command the power cut killed
            with open(self.log, 'a') as log:
                subprocess.run(['bash', str(self.home / 'first-boot.sh')], stdout=log, stderr=log, stdin=subprocess.DEVNULL,
                               start_new_session=True, timeout=60, env=dict(
                                   MAC=str(self.state), NEO_ROOT=str(self.root), NEO_HOME=str(self.home), NEO_PAUSE='0',
                                   NEO_USER_HOME=str(self.dir), CUT_AT=str(cut_at),
                                   NEO_PATH=f"{self.bin}:{os.environ['PATH']}", PATH=os.environ['PATH']))
            if self.read('event') == 'off':
                break
        return self

    def outcome(self):
        """What the person finds at the end. Anything else is a bug."""
        secrets = [n for n in ('password', 'settings.txt') if (self.home / n).exists()]
        if secrets or self.job.exists():
            return f'unfinished: {secrets}'
        if self.has('linux-twice'):
            return 'Linux was installed twice'
        if not self.has('user-anna'):
            return 'dead end' if self.setup_done.exists() else 'Apple setup'
        # A cut while the finished Mac switches off is as good as switching off.
        if self.has('linux') and self.read('event') in ('off', 'cut') and not self.has('banner'):
            return 'both systems' if self.has('linux-owner') else 'both systems, Linux asks'
        return 'macOS only, told why' if self.read('banner').startswith('Setup stopped: ') else 'silent'

    def close(self):
        shutil.rmtree(self.dir)


class FirstBoot(unittest.TestCase):
    def ends(self, outcome, **state):
        mac = Mac(**state)
        self.addCleanup(mac.close)
        mac.run()
        self.assertEqual(mac.outcome(), outcome, mac.log.read_text())
        self.assertNotIn('Winter2026', mac.log.read_text() + mac.read('history'))
        self.assertTrue((mac.root / 'Volumes/NEO/neo-stick-log-macos.txt').exists() or outcome == 'dead end')
        return mac

    def test_a_new_mac_gets_both_systems(self):
        self.assertEqual(self.ends('both systems').read('macos'), '27.2')

    def test_macos_speaks_the_owners_language(self):
        history = self.ends('both systems').read('history')
        for place in ('Library/Preferences', 'Users/anna/Library/Preferences'):
            self.assertRegex(history, rf'defaults write \S*root/{place}/.GlobalPreferences AppleLanguages -array de-DE\n')
            self.assertRegex(history, rf'root/{place}/com.apple.HIToolbox AppleSelectedInputSources -array .*<integer>3</integer>.*<string>German<')
        self.assertIn('systemsetup -settimezone Europe/Berlin\n', history)

    def test_a_current_mac_is_not_updated(self):
        self.assertNotIn('softwareupdate', self.ends('both systems', macos='27.10').read('history'))

    def test_the_newest_offer_wins(self):
        mac = self.ends('both systems', offers=OFFER.format('27.10') + OFFER.format('27.9') + OFFER.format('26.7'))
        self.assertEqual(mac.read('macos'), '27.10')

    def test_the_full_installer_when_no_update_is_offered(self):
        self.assertEqual(self.ends('both systems', offers='No new software available.', full_installer='27.3').read('macos'), '27.3')

    def test_the_full_installer_when_updates_fail(self):
        self.ends('both systems', update_broken='', full_installer='27.3')

    def test_no_update_possible(self):
        self.ends('macOS only, told why', offers='')

    def test_no_internet(self):
        mac = Mac()
        self.addCleanup(mac.close)
        (mac.home / 'settings.txt').write_text('USER_NAME=anna\nFULL_NAME=Anna\nWIFI_NAME=Nowhere\nWIFI_PASSWORD=x\n')
        mac.run()
        self.assertEqual(mac.outcome(), 'macOS only, told why')
        self.assertIn('Nowhere', mac.read('banner'))

    def test_the_charger_is_missing_for_a_while(self):
        self.ends('both systems', no_charger='')

    def test_the_owner_cannot_be_created(self):
        self.ends('Apple setup', user_broken='')

    def test_the_owner_may_not_approve_linux(self):
        self.ends('macOS only, told why', no_token='')

    def test_linux_fails(self):
        self.ends('macOS only, told why', linux_broken='')

    def test_the_preset_fails(self):
        self.ends('both systems, Linux asks', preset_broken='')

    def test_a_power_cut_at_every_command(self):
        whole = Mac(no_charger='').run()
        calls = int(whole.read('calls'))
        whole.close()
        self.assertGreater(calls, 40)

        def cut(number):
            mac = Mac(no_charger='').run(cut_at=number)
            result = mac.outcome(), mac.log.read_text(), mac.read('history').splitlines()[:number]
            mac.close()
            return number, *result
        allowed, seen = {'both systems', 'macOS only, told why'}, {}
        with concurrent.futures.ThreadPoolExecutor(8) as pool:
            for number, outcome, log, before in pool.map(cut, range(1, calls + 1)):
                with self.subTest(cut_at=number, command=before[-1]):
                    self.assertEqual(len(before), number, 'the power was never cut')
                    self.assertIn(outcome, allowed, log)
                    if outcome != 'both systems':  # Only a cut while Linux is being written may end without Linux.
                        names = [line.split()[0] for line in before]
                        self.assertIn('aurora', names)
                        self.assertNotIn('preset', names)
                seen[outcome] = seen.get(outcome, 0) + 1
        print(f'\n{calls} power cuts: {seen}')
        self.assertGreater(seen['both systems'], seen.get('macOS only, told why', 0))


if __name__ == '__main__':
    unittest.main()
