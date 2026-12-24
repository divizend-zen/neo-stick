# neo-stick

A USB stick that sets up a brand-new 13" MacBook Neo with macOS and Linux. Its owner chooses one password and holds the power button twice. There is no setup to go through.

- For the person with the new Mac: [docs/sheet.html](docs/sheet.html), one page.
- For the person who makes the stick: unpack the ZIP that `package.sh` builds on a Windows computer and double-click "Prepare the stick".

## How it works

1. **In recoveryOS.** The Mac's startup screen offers the stick, because `.IAPhysicalMedia` names an app. The app runs `recovery.sh`. It refuses a Mac that somebody already uses, asks for a password, and puts part 2 on the Mac's Data volume.
2. **In macOS.** launchd runs `first-boot.sh` at every start until it is done: the owner's account ([mkuser](https://github.com/freegeek-pdx/mkuser)), language and keyboard, Wi-Fi, the macOS update that Linux needs, then Linux. Each step is written down before it begins, so it continues after a restart or a power cut. The sign-in screen shows what is happening.
3. **Linux.** The [Aurora installer](https://github.com/aurora-silicon/aurora-installer) has no way to run without its window, so `aurora/unattended.patch` adds one. `aurora/build.sh` builds it on a Mac into a copy of the official app. Its checks and its installation code stay as they are.
4. **Linux's first start.** `linux-preset.sh` puts one extra start file on Linux's start partition. It creates the owner with the same password (as a hash) and sets language, keyboard, time zone and Wi-Fi, so Aurora asks nothing. The first sign-in makes the same password unlock the encrypted disk. Then the file and the lines in `grub.cfg` are gone.

One thing stays with a person, because Apple requires it: holding the power button and entering the password before another system may start.

## Secrets

The stick holds the Wi-Fi password in `settings.txt`. The Mac's password is never on the stick. It is on the Mac, readable only by root, until the setup ends, whichever way it ends.

## Tests

| Job | What it does |
| --- | --- |
| `scripts` | Runs the macOS scripts with macOS's bash 3.2 on a simulated Mac, and cuts the power at every single command. |
| `windows` | Runs the Windows program with stand-ins for disks and Wi-Fi, and checks that it needs nothing newer than PowerShell 5.1. |
| `linux` | Starts the real MacBook Neo image in an emulator, prepared by the stick's own script: no questions, sign-in, disk password, second start. |

No machine of ours can test Apple's part: the startup screen, Apple's setup, and the approval of Linux. That needs a MacBook Neo.
