# neo-stick

A USB stick that sets up a brand-new 13" MacBook Neo with macOS, [NURA](https://nura.eco/) and [Omarchy](https://omarchy.org/). Its owner chooses one password and holds the power button twice. There is no setup to go through.

- For the person with the new Mac: [docs/sheet.html](docs/sheet.html), one page.
- For the person who makes the stick: [inputmeter](https://gitlab.int.divizend.com/divizend/misc/inputmeter)'s mod [neo-stick](https://gitlab.int.divizend.com/divizend/misc/mods/-/tree/main/mods/neo-stick) writes it on a Windows computer with one command, `neo`. `package.sh` builds what the mod puts on the stick.

## How it works

1. **In recoveryOS.** The Mac's startup screen offers the stick, because `.IAPhysicalMedia` names an app. The app runs `recovery.sh`. It refuses a Mac that somebody already uses, asks for a password, and puts part 2 on the Mac's Data volume.
2. **In macOS.** launchd runs `first-boot.sh` at every start until it is done: the owner's account ([mkuser](https://github.com/freegeek-pdx/mkuser)), language and keyboard, Wi-Fi, the macOS update that Linux needs, then the combined Linux image. Each step is written down before it begins, so it continues after a restart or a power cut. The sign-in screen shows what is happening.
3. **Linux.** The [Aurora installer](https://github.com/aurora-silicon/aurora-installer) has no way to run without its window, so `aurora/unattended.patch` adds one, and an entry for NURA. `aurora/build.sh` builds it on a Mac into a copy of the official app. Its checks and its installation code stay as they are.
4. **NURA's first start.** `linux-preset.sh` puts one extra start file on Linux's start partition. It creates the owner with the same password (as a hash) and sets language, keyboard, time zone and Wi-Fi, so Aurora asks nothing. The first sign-in makes the same password unlock the encrypted disk. Then the file and the lines in `grub.cfg` are gone.

5. **Choosing Linux.** Once Aurora removes the temporary disk key, NURA creates the Omarchy owner and replaces the GRUB menu atomically. The two Linux roots and homes use separate Btrfs subvolumes on one encrypted partition. Both systems can access that partition as root. The menu defaults to NURA and retains Aurora’s original configuration.

## Linux on this Mac

NURA's own Mac package is for the M-series and uses the Asahi kernel, which doesn't start the MacBook Neo. Aurora's kernel does. So `nura/build-root.sh` builds the system from NURA's signed packages and adds Aurora's kernel modules, firmware and first-start layer. `nura/payload.py` puts it in the place of Fedora in Aurora's image. The build preserves Aurora’s boot partitions and adds the verified Omarchy filesystem with matching modules and firmware.

- **The installer trusts exactly one package.** Its catalog is signed with a key that is made during the build and never stored, and sealed into the app.
- **Updates.** Programs come from NURA with `apk upgrade`. The kernel, the firmware and the start files come from this repository: `tests/vm/image.env` and `nura/aurora-catalog.json` name the Aurora image they are taken from.
- **The disk password's keyboard.** NURA keeps the initrd Aurora built. `nura/files/initrd-keyboard` stands in for dracut and adds only the keyboard setting behind it.
- **SSH is off.** NURA turns it on by default.

One thing stays with a person, because Apple requires it: holding the power button and entering the password before another system may start.

## A new version

1. **The NURA image,** when something in `nura/` or its packages changed: start a pipeline with `RELEASE=1`. Its job `nura` keeps the tested package. Copy its signed `profiles.tar.gz` into `nura/` and set the package tag and archive checksum in `nura/release.env`.
2. **The installer:** push the commit to [GitHub](https://github.com/divizend-zen/neo-stick). The workflow `Mac` embeds the checked-in profile. After review, the publisher runs `nura/release.sh PIPELINE_IID` to make the matching package downloadable.
3. **The files for the stick:** `release.sh RUN` publishes them and prints the two lines for `mods/neo-stick/stick.env` in [divizend/misc/mods](https://gitlab.int.divizend.com/divizend/misc/mods). After the merge there, `neo` writes them.

## What the stick knows

The mod fills `stick/neo-stick/settings.txt.fill` with what Windows knows: the person's name, language, keyboard, time zone and Wi-Fi. The tables in that file say what macOS and Linux call them. Windows gives the Wi-Fi password only to some programs. If it keeps it (`WIFI_ASK=yes`), `recovery.sh` asks for it once.

## Secrets

The stick holds the Wi-Fi password in `settings.txt`. The Mac's password is never on the stick. It is on the Mac, readable only by root, until the setup ends, whichever way it ends.

## Tests

| Job | What it does |
| --- | --- |
| `scripts` | Runs the macOS scripts with macOS's bash 3.2 on a simulated Mac, and cuts the power at every single command. |
| `nura` | Checks the signed package and boots NURA, Omarchy and NURA again in an emulator with the stick’s preset. |
| [`Mac`](https://github.com/divizend-zen/neo-stick/actions) on GitHub | Builds the installer on a Mac, and starts it on an Intel Mac: it needs no window, refuses a Mac it doesn't know, and shows no password. On a Mac with the Neo's kind of processor it starts only when GitHub has one free. |

No machine of ours can test Apple's part: the startup screen, Apple's setup, and the approval of Linux. That needs a MacBook Neo.
