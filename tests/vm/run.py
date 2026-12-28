#!/usr/bin/env python3
"""Starts the real MacBook Neo Linux image with the stick's preset in an emulator.

It lays the disk out as the Aurora installer does, runs the stick's own
linux-preset.sh on the start partition, and boots through the image's own shim
and GRUB. The checks are what a person would see: no questions, the sign-in
screen, one password, the desktop, and after a restart the same password for
the disk. A cut of the power in between must not change the result.

Usage: run.py WORK_DIR [--cut SERIAL_REGEX]
Needs: QEMU 11 (older ones corrupt 16K-page guests), EDK2, mtools, cryptsetup.
"""
import argparse, hashlib, json, os, pathlib, re, shutil, socket, subprocess, sys, time, urllib.request, uuid, zipfile

HERE = pathlib.Path(__file__).resolve().parent
STICK = HERE.parent.parent / 'stick' / 'neo-stick'
SECTOR = 4096
SETTINGS = dict(USER_NAME='anna', FULL_NAME='Anna Test', WIFI_NAME='Test WLAN', WIFI_PASSWORD='geheim\\123',
                MAC_KEYBOARD='com.apple.keylayout.German', LINUX_LANGUAGE='de_DE.UTF-8', LINUX_KEYBOARD='de',
                TIME_ZONE='Europe/Berlin')
PASSWORD = 'Winter2026abc'
CONFIGS = ('EFI/fedora/grub.cfg', 'EFI/BOOT/grub.cfg')
T0 = time.monotonic()


def say(text):
    print(f'[{time.monotonic() - T0:7.1f}s] {text}', flush=True)


def run(*args, **options):
    return subprocess.run([str(a) for a in args], check=True, **options)


def output(*args, **options):
    return run(*args, stdout=subprocess.PIPE, text=True, **options).stdout


# --- the disk -----------------------------------------------------------------

def download(work):
    env = dict(re.findall(r'^(\w+)="?(.*?)"?$', (HERE / 'image.env').read_text(), re.M))
    archive = work / 'image.zip'
    with open(archive, 'wb') as out:
        for number, want in enumerate(env['IMAGE_SHA256'].split()):
            digest = hashlib.sha256()
            with urllib.request.urlopen(f"{env['IMAGE_URL']}/{env['IMAGE_ZIP']}.part{number:02d}", timeout=300) as part:
                while block := part.read(8 << 20):
                    digest.update(block)
                    out.write(block)
            if digest.hexdigest() != want:
                sys.exit(f'part {number} of the image has the wrong checksum')
    metadata = work / 'installer-data-fedora-gnome.json'
    metadata.write_bytes(urllib.request.urlopen(f"{env['IMAGE_URL']}/{metadata.name}", timeout=60).read())
    say('image downloaded, checksums match')
    return archive, metadata


def shipped_package(work, folder):
    """The package nura/payload.py made, checked against the catalog that is sealed into the installer."""
    catalog, = folder.glob('Profiles/*/catalog.json')
    public = catalog.with_name('trust-root.ed25519.pub').read_bytes()
    release = json.loads(catalog.with_name('release.json').read_text())
    if len(public) != 32 or release['trust_root_fingerprint'] != 'sha256:' + hashlib.sha256(public).hexdigest():
        sys.exit('catalog key does not match the release fingerprint')
    # DER SubjectPublicKeyInfo header for a raw Ed25519 public key.
    run('openssl', 'pkeyutl', '-verify', '-pubin', '-keyform', 'DER', '-inkey', '/dev/stdin',
        '-rawin', '-in', catalog, '-sigfile', catalog.with_suffix('.json.sig'),
        input=bytes.fromhex('302a300506032b6570032100') + public)
    model, = json.loads(catalog.read_text())['models']
    digest, archive = hashlib.sha256(), work / 'image.zip'
    with open(archive, 'wb') as out:
        for part in model['payloadArtifact']['parts']:
            with open(folder / part['fileName'], 'rb') as source:
                while block := source.read(8 << 20):
                    digest.update(block)
                    out.write(block)
    metadata = folder / model['metadataArtifact']['fileName']
    if 'sha256:' + digest.hexdigest() != model['payloadDigest'] or \
            'sha256:' + hashlib.sha256(metadata.read_bytes()).hexdigest() != model['metadataDigest']:
        sys.exit('the package is not the one in its catalog')
    say(f"package matches its catalog: {model['installationProfile']}, {archive.stat().st_size} bytes")
    return archive, metadata


def copy_sparse(source, target, offset):
    position = 0
    while block := source.read(4 << 20):
        if block.count(0) != len(block):
            target.seek(offset + position)
            target.write(block)
        position += len(block)


def build_disk(work, archive, metadata, triple=False):
    package = zipfile.ZipFile(archive)
    sizes = {i.filename: i.file_size for i in package.infolist()}
    esp = work / 'esp'
    for name in sizes:
        if name.startswith('esp/') and not name.endswith('/') and '/boot-' not in name:
            package.extract(name, work)
    ids = dict(boot=str(uuid.uuid4()), root=str(uuid.uuid4()), esp_part=str(uuid.uuid4()),
               boot_part=str(uuid.uuid4()), root_part=str(uuid.uuid4()), serial='1A2B-3C4D')
    metadata = json.loads(metadata.read_text())['os_list'][0]
    image = metadata['aurora_install_ids']
    # What the installer writes to the start partition (install-ids-v1, install.conf).
    (esp / 'aurora').mkdir(exist_ok=True)
    (esp / 'omarchy').mkdir(exist_ok=True)
    (esp / 'aurora/install-ids').write_text(
        f"format=1\nimage_esp_serial={image['esp_serial']}\nesp_serial={ids['serial']}\n"
        f"image_boot_uuid={image['boot_uuid']}\nimage_root_uuid={image['root_uuid']}\n"
        f"boot_partuuid={ids['boot_part']}\nroot_partuuid={ids['root_part']}\n"
        f"boot_uuid={ids['boot']}\nroot_uuid={ids['root']}\n")
    (esp / 'omarchy/install.conf').write_text('format=1\nencrypt=1\nlane=rc\n')

    shipped = {name: (esp / name).read_bytes() for name in CONFIGS}
    stick = work / 'stick'
    shutil.copytree(STICK, stick)
    (stick / 'settings.txt').write_text(''.join(f'{k}={v}\r\n' for k, v in SETTINGS.items()))
    (stick / 'password').write_text(PASSWORD)
    run('bash', '-c', 'NEO_TEST=1; . "$1/linux-preset.sh" "$1"; preset "$2"', 'preset', stick, esp)
    say('the stick prepared the start partition')
    add_reporter(work, esp / 'neo-stick/owner.img', triple=triple)

    esp_bytes, boot_bytes = 524288000, sizes['boot.img']
    root_bytes = sizes['root.img'] + (1 << 30)
    starts = [256, 256 + esp_bytes // SECTOR, 256 + (esp_bytes + boot_bytes) // SECTOR]
    lengths = [n // SECTOR for n in (esp_bytes, boot_bytes, root_bytes)]
    disk = work / 'disk.raw'
    with open(disk, 'wb') as file:
        file.truncate((starts[2] + lengths[2] + 256) * SECTOR)
    linux = '0FC63DAF-8483-4772-8E79-3D69D8477DE4'
    types = ['C12A7328-F81F-11D2-BA4B-00A0C93EC93B', linux, linux]
    table = f'label: gpt\nsector-size: {SECTOR}\n' + ''.join(
        f'start={s}, size={n}, type={t}, uuid={i}, name="{label}"\n' for s, n, t, i, label in zip(
            starts, lengths, types, (ids['esp_part'], ids['boot_part'], ids['root_part']), ('EFI', 'Boot', 'Root')))
    run('sfdisk', '--quiet', '--sector-size', SECTOR, disk, input=table, text=True)
    fat = work / 'esp.img'
    write_esp(esp, fat, esp_bytes, ids['serial'])
    with open(disk, 'r+b') as target:
        with open(fat, 'rb') as source:
            copy_sparse(source, target, starts[0] * SECTOR)
        for name, start in (('boot.img', starts[1]), ('root.img', starts[2])):
            with package.open(name) as source:
                copy_sparse(source, target, start * SECTOR)
    archive.unlink()
    say('disk ready')
    return dict(disk=disk, ids=ids, shipped=shipped, starts=starts, lengths=lengths, triple=triple)


def write_esp(tree, fat, size, serial):
    with open(fat, 'wb') as file:
        file.truncate(size)
    run('mkfs.vfat', '-F32', '-S', SECTOR, '-i', serial.replace('-', ''), '-n', 'EFI-AURORA', fat,
        stdout=subprocess.DEVNULL)
    run('mcopy', '-i', fat, '-s', '-Q', *sorted(tree.iterdir()), '::/')


def add_reporter(work, image, second=False, triple=False):
    """Append the test's own reporter as a further archive; the stick's part stays byte for byte."""
    tree = work / 'reporter'
    shutil.rmtree(tree, ignore_errors=True)
    wants = tree / 'etc/systemd/system/initrd.target.wants'
    wants.mkdir(parents=True)
    (tree / 'etc/systemd/journald.conf.d').mkdir()
    shutil.copy(HERE / 'guest/journal.conf', tree / 'etc/systemd/journald.conf.d/neo-test.conf')
    shutil.copy(HERE / 'guest/neo-test.service', wants.parent)
    (wants / 'neo-test.service').symlink_to('../neo-test.service')
    (tree / 'neo-test').mkdir()
    for name in ('journal.conf', 'slow.conf', 'neo-report.service', 'report.sh'):
        shutil.copy(HERE / 'guest' / name, tree / 'neo-test')
    (tree / 'neo-test/user').write_text(SETTINGS['USER_NAME'])
    if triple:
        (tree / 'neo-test/triple').touch()
    if second:
        (tree / 'neo-test/second').write_text('')
    archive = subprocess.run('find . ! -name . | LC_ALL=C sort | cpio -o -H newc --quiet', shell=True, cwd=tree,
                             check=True, stdout=subprocess.PIPE).stdout
    with open(image, 'ab') as file:
        file.write(b'\0' * (-file.tell() % 512) + archive)


def esp_file(info, name):
    offset = info['starts'][0] * SECTOR
    result = subprocess.run(['mtype', '-i', f"{info['disk']}@@{offset}", f'::/{name}'], stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL)
    return result.stdout if result.returncode == 0 else None


# --- the emulated Mac -----------------------------------------------------------

# Where Fedora and Debian keep the firmware of the emulated machine.
FIRMWARE = (('/usr/share/edk2/aarch64/QEMU_EFI-pflash.raw', '/usr/share/edk2/aarch64/vars-template-pflash.raw'),
            ('/usr/share/AAVMF/AAVMF_CODE.no-secboot.fd', '/usr/share/AAVMF/AAVMF_VARS.fd'),
            ('/usr/share/AAVMF/AAVMF_CODE.fd', '/usr/share/AAVMF/AAVMF_VARS.fd'))


class Machine:
    def __init__(self, work, info, name):
        self.work, self.name, self.lines, self.partial = work, name, [], b''
        self.log = open(work / f'{name}.log', 'wb')
        self.qmp_path = f'/tmp/neo-{os.getpid()}-{name}.sock'
        dtb = work / 'machine.dtb'
        devices = ['-m', '6144', '-smp', '8', '-cpu', 'max', '-accel', 'tcg,thread=multi',
                   '-drive', f"if=none,id=os,format=raw,cache=writeback,file={info['disk']}",
                   '-device', 'nvme,serial=neo,drive=os,logical_block_size=4096,physical_block_size=4096',
                   '-device', 'virtio-gpu-pci,xres=1280,yres=800',
                   # USB: the initrd, which asks for the disk password, has no driver for a virtio keyboard.
                   '-device', 'qemu-xhci', '-device', 'usb-kbd',
                   '-device', 'virtio-rng-pci', '-nic', 'none', '-display', 'none', '-monitor', 'none']
        code, variables = next(pair for pair in FIRMWARE if pathlib.Path(pair[0]).exists())
        firmware = ['-drive', f'if=pflash,format=raw,readonly=on,file={code}',
                    '-drive', f"if=pflash,format=raw,file={work / 'vars.raw'}"]
        if not dtb.exists():
            shutil.copy(variables, work / 'vars.raw')
            run('qemu-system-aarch64', '-machine', f'virt,gic-version=3,acpi=off,dumpdtb={dtb}', *devices, *firmware,
                stderr=subprocess.DEVNULL)
            # On a Mac, Aurora's Stage 2 tells Linux which partition it was started from.
            for key in ('aurora,efi-system-partition', 'asahi,efi-system-partition'):
                run('fdtput', '-t', 's', dtb, '/chosen', key, info['ids']['esp_part'])
        self.process = subprocess.Popen(
            ['qemu-system-aarch64', '-machine', 'virt,gic-version=3,acpi=off', '-dtb', str(dtb), *devices, *firmware,
             '-serial', 'stdio', '-qmp', f'unix:{self.qmp_path},server=on,wait=off'],
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        os.set_blocking(self.process.stdout.fileno(), False)
        self.shots, self.next_shot = 0, time.monotonic() + 60

    def qmp(self, command, **arguments):
        with socket.socket(socket.AF_UNIX) as connection:
            connection.settimeout(60)
            connection.connect(self.qmp_path)
            stream = connection.makefile('rwb', buffering=0)
            stream.readline()
            for name, values in (('qmp_capabilities', {}), (command, arguments)):
                stream.write(json.dumps({'execute': name, 'arguments': values}).encode() + b'\n')
                while 'return' not in (answer := json.loads(stream.readline())):
                    if 'error' in answer:
                        raise RuntimeError(answer['error'])

    def key(self, *codes):
        self.qmp('send-key', keys=[{'type': 'qcode', 'data': code} for code in codes], **{'hold-time': 80})
        time.sleep(0.4)

    def type(self, text):
        for letter in text:
            self.key(*(['shift'] if letter.isupper() else []), letter.lower())
        self.key('ret')

    def screenshot(self, label=''):
        self.shots += 1
        path = self.work / f'{self.name}-{self.shots:03d}{label and "-" + label}.png'
        try:
            self.qmp('screendump', filename=str(path), format='png')
        except (OSError, RuntimeError, ValueError) as problem:
            say(f'no screenshot: {problem}')

    def poll(self):
        time.sleep(0.3)
        data = self.process.stdout.read() or b''
        self.log.write(data)
        self.log.flush()
        *lines, self.partial = (self.partial + data).split(b'\n')
        fresh = [re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', line.decode('utf-8', 'replace')).strip() for line in lines]
        self.lines += fresh
        for line in fresh:
            if re.search(r'NEO-|aurora-firstboot|aurora-root|neo-owner|Failed to start|emergency mode', line):
                say(f'  {line[:200]}')
        if time.monotonic() > self.next_shot:
            self.next_shot = time.monotonic() + 60
            self.screenshot()
            last = next((line for line in reversed(self.lines) if line), 'nothing yet')
            say(f'  ... {len(self.lines)} serial lines, last: {last[:160]}')

    def pause(self, seconds):
        """Let time pass, but keep reading: a full pipe would stop the machine."""
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            self.poll()

    def wait_for_picture(self, minutes):
        """Wait until the screen shows more than one flat colour (such a picture is a tiny file)."""
        path, end = self.work / 'now.png', time.monotonic() + minutes * 60
        while time.monotonic() < end:
            self.key('shift')  # wakes a dark screen
            self.pause(5)
            path.unlink(missing_ok=True)
            self.qmp('screendump', filename=str(path), format='png')
            if path.exists() and path.stat().st_size > 6000:
                return
            self.pause(10)

    def wait(self, pattern, minutes, what, required=True):
        """Wait for a line. Lines that came earlier count too."""
        expression, deadline, seen = re.compile(pattern), time.monotonic() + minutes * 60, 0
        while True:
            for line in self.lines[seen:]:
                if 'omarchy-aurora-owners.service: Failed with result' in line:
                    self.give_up(line)
                if expression.search(line):
                    say(f'{what}: yes')
                    return line
            if any('You are in emergency mode' in line for line in self.lines[seen:]):
                self.give_up(f'Linux stopped in emergency mode while waiting for: {what}')
            seen = len(self.lines)
            if self.process.poll() is not None:
                self.give_up(f'the machine switched off while waiting for: {what}')
            if time.monotonic() > deadline:
                if not required:
                    return None
                self.give_up(f'{what} did not happen within {minutes} minutes')
            self.poll()

    def give_up(self, reason):
        for line in self.lines:
            if re.search(r'Failed|FAILED|Timed out|TIME|Dependency|denied|error', line):
                say(f'  | {line[:220]}')
        for line in self.lines[-60:]:
            say(f'  > {line[:220]}')
        if self.process.poll() is None:
            self.screenshot('failed')
        self.stop()
        sys.exit(f'FAILED: {reason}')

    def wait_off(self, minutes):
        deadline = time.monotonic() + minutes * 60
        while self.process.poll() is None and time.monotonic() < deadline:
            self.poll()
        clean = self.process.poll() is not None
        self.stop()
        return clean

    def stop(self):
        if self.process.poll() is None:
            self.process.kill()
        self.process.wait()
        self.log.close()


# --- the checks -----------------------------------------------------------------

def check(name, got, want):
    good = want(got) if callable(want) else got == want
    say(f"{'ok    ' if good else 'WRONG '} {name}: {got}")
    return good


def sign_in(machine, what):
    # The emulator needs minutes to draw the greeter. Keys sent before are lost, as on a real computer.
    for _ in range(8):
        machine.wait_for_picture(10)
        if machine.name == 'omarchy':
            machine.pause(25)
            machine.screenshot('greeter')
            machine.type(PASSWORD)
            if machine.wait('NEO-REPORT desktop', 5, what, required=False):
                return
            continue
        machine.key('esc')
        machine.pause(5)
        machine.key('ret')  # Choose the only account shown.
        machine.pause(25)
        machine.screenshot('password')
        machine.type(PASSWORD)
        if machine.wait('NEO-REPORT desktop', 5, what, required=False):
            return
        machine.screenshot('no-desktop-yet')
    machine.give_up(f'not true: {what}')


def first_start(work, info, cut):
    if cut:
        machine = Machine(work, info, 'cut')
        machine.wait(cut, 90, f'the moment to cut the power ({cut})')
        machine.stop()
        say('power cut')
    machine = Machine(work, info, 'first')
    machine.wait('systemd|Linux version', 6, 'the start partition starts Linux')
    machine.wait('NEO-REPORT facts done', 120, 'the sign-in screen came without a question')
    facts = dict(re.findall(r'^NEO-REPORT (\S+) ?(.*)$', '\n'.join(machine.lines), re.M))
    good = [
        check('Aurora asked nothing', facts.get('mode'), 'preprovisioned-account'),
        check('administrator', facts.get('groups', '').split(), lambda groups: 'wheel' in groups),
        check('name', facts.get('name'), SETTINGS['FULL_NAME']),
        check('language', facts.get('language'), SETTINGS['LINUX_LANGUAGE']),
        check('keyboard', facts.get('keyboard'), SETTINGS['LINUX_KEYBOARD']),
        check('time zone', facts.get('zone'), SETTINGS['TIME_ZONE']),
        check('Wi-Fi saved', facts.get('wifi'), '1'),
        check('left on the start partition', facts.get('esp-leftover'), '0'),
        check('settings with the password hash left', facts.get('secrets-left'), '0'),
        check('home folder', facts.get('home', ''), lambda home: home.startswith('anna 700')),
        check('failed services', facts.get('failed', '?').split(), lambda units: not [u for u in units if 'neo' in u]),
    ]
    sign_in(machine, 'the password opens the desktop')
    machine.pause(100)
    machine.screenshot('desktop')
    machine.wait('NEO-REPORT rekeyed', 60, 'the disk now has the same password')
    if info['triple']:
        line = machine.wait('NEO-REPORT menu ', 15, 'Omarchy setup ended')
        good.append(check('boot menu installed', line.endswith('menu ready'), True))
    good.append(check('switched off cleanly', machine.wait_off(20), True))
    for name in CONFIGS:
        good.append(check(f'{name} is as shipped, with this installation\'s IDs',
                          without_ids(esp_file(info, name)) == without_ids(info['shipped'][name]), True))
        good.append(check(f'{name}.new gone', esp_file(info, name + '.new'), None))
    good.append(check('owner.img gone', esp_file(info, 'neo-stick/owner.img'), None))
    good.append(check('the password opens the disk', opens(work, info, PASSWORD), True))
    good.append(check('a wrong password does not', opens(work, info, PASSWORD + 'x'), False))
    return good


def without_ids(text):
    return re.sub(rb'[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}', b'ID', text or b'missing')


def opens(work, info, password):
    header = work / 'header.img'
    with open(info['disk'], 'rb') as disk, open(header, 'wb') as out:
        disk.seek(info['starts'][2] * SECTOR)
        out.write(disk.read(64 << 20))
    return subprocess.run(['cryptsetup', 'open', '--test-passphrase', '--key-file', '-', str(header)],
                          input=password.encode(), stderr=subprocess.DEVNULL).returncode == 0


def restart(work, info, system):
    """Use the installed entries. Select Omarchy once, then test the unmodified default."""
    reporter = work / 'reporter.img'
    reporter.write_bytes(b'')
    add_reporter(work, reporter, second=True)
    where = f"{info['disk']}@@{info['starts'][0] * SECTOR}"
    run('mcopy', '-o', '-i', where, reporter, '::/reporter.img')
    config = work / 'restart.cfg'
    handoff = '  configfile ($root)/grub2/grub.cfg'
    for name in CONFIGS:
        original = info['installed'][name]
        if original.count(handoff) != 1:
            sys.exit('unexpected EFI handoff')
        # source defines the actual menu in this GRUB context so the test
        # can select the second entry without racing the keyboard timeout.
        selection = ('  source ($root)/grub2/grub.cfg\n  set default=1'
                     if system == 'omarchy' else handoff)
        config.write_text(original.replace(handoff,
            '  set tuned_initrd="($aurora_esp)/reporter.img"\n  export tuned_initrd\n' + selection))
        run('mcopy', '-o', '-i', where, config, f'::/{name}')
    machine = Machine(work, info, system)
    machine.wait(r'aurora-initrd-root|Prepare and unlock the Aurora root', 30, 'the start reached the disk password')
    machine.pause(60)
    machine.screenshot('disk-password')
    machine.type(PASSWORD)
    machine.wait('NEO-REPORT root-mounted', 10, 'the password unlocks the disk')
    machine.wait('NEO-REPORT greeter', 30, 'the sign-in screen is available')
    machine.wait('NEO-REPORT facts done', 10, 'account and mount details')
    facts = dict(re.findall(r'^NEO-REPORT (\S+) ?(.*)$', '\n'.join(machine.lines), re.M))
    good = []
    if system != 'fedora':
        roots = '/omarchy /omarchy-home' if system == 'omarchy' else '/root /home'
        good.extend([check('active root and home', facts.get('mounts'), roots),
                     check('administrator', 'wheel' in facts.get('groups', '').split(), True),
                     check('owner name', facts.get('name'), SETTINGS['FULL_NAME']),
                     check('home permissions', facts.get('home', '').split()[:2], [SETTINGS['USER_NAME'], '700'])])
    sign_in(machine, 'the password opens the desktop again')
    desktop = 'Hyprland' if system == 'omarchy' else 'GNOME'
    machine.wait(f'NEO-REPORT desktop {desktop} ', 1, 'expected desktop is active')
    machine.pause(100)
    machine.screenshot('desktop')
    good.append(check('switched off cleanly', machine.wait_off(20), True))
    return good


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('work', type=pathlib.Path)
    parser.add_argument('--cut')
    parser.add_argument('--package', type=pathlib.Path, help="the folder nura/payload.py made, instead of Aurora's image")
    parser.add_argument('--only-download', action='store_true', help='leave image.zip and root.img in WORK_DIR and stop')
    options = parser.parse_args()
    options.work = options.work.resolve()
    options.work.mkdir(parents=True, exist_ok=True)
    if options.only_download:
        archive, _ = download(options.work)
        with zipfile.ZipFile(archive).open('root.img') as source, open(options.work / 'root.img', 'wb') as target:
            copy_sparse(source, target, 0)
            target.truncate(zipfile.ZipFile(archive).getinfo('root.img').file_size)
        return 0
    source = shipped_package(options.work, options.package) if options.package else download(options.work)
    info = build_disk(options.work, *source, triple=bool(options.package))
    good = first_start(options.work, info, options.cut)
    if not all(good):
        return 1
    info['installed'] = {name: esp_file(info, name).decode() for name in CONFIGS}
    for system in (('omarchy', 'nura') if options.package else ('fedora',)):
        good.extend(restart(options.work, info, system))
    say('PASSED' if all(good) else 'FAILED')
    return 0 if all(good) else 1


if __name__ == '__main__':
    sys.exit(main())
