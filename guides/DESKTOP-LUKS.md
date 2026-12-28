# Fedora Indestructible: Desktop LUKS2 FDE Kickstart

> *Full-disk encryption without giving up snapshots or rollback.*

## Table of Contents

- [Introduction](#introduction)
- [Prerequisites](#prerequisites)
- [Disk Partitioning Scheme Created by Kickstart](#disk-partitioning-scheme-created-by-kickstart)
  - [BTRFS Subvolume Layout:](#btrfs-subvolume-layout)
  - [Encryption and Unlock Modes](#encryption-and-unlock-modes)
  - [Encrypted Swap and Hibernation](#encrypted-swap-and-hibernation)
- [Installation steps](#installation-steps)
  - [Prepare the installation USB](#prepare-the-installation-usb)
  - [Prepare the kickstart USB](#prepare-the-kickstart-usb)
  - [Edit the kickstart template](#edit-the-kickstart-template)
    - [Replace the markers](#3-replace-the-markers)
    - [Find the target disk](#find-the-target-disk)
    - [LUKS passphrase](#luks-passphrase)
    - [Unlock mode](#unlock-mode)
    - [Optional swap partition and hibernation](#optional-swap-partition-and-hibernation)
    - [Network configuration](#network-configuration)
    - [Accounts, language, keyboard and SSH key](#accounts-language-keyboard-and-ssh-key)
    - [Desktop environment](#desktop-environment)
    - [Validate and copy the kickstart](#validate-and-copy-the-kickstart)
  - [Boot and load the kickstart](#boot-and-load-the-kickstart)
  - [Automated installation and first boot](#automated-installation-and-first-boot)
  - [Finish the setup](#finish-the-setup)
- [Post-Installation](#post-installation)
  - [Verify after reboot](#verify-after-reboot)
  - [Optional TPM2 enrollment](#optional-tpm2-enrollment)
  - [Back up the LUKS headers](#back-up-the-luks-headers)
  - [Change the LUKS passphrase](#change-the-luks-passphrase)
- [Maintenance and Troubleshooting](#maintenance-and-troubleshooting)
  - [`grub2-efi-x64` updates erase `cryptomount`](#grub2-efi-x64-updates-erase-cryptomount)
  - [GRUB rejects the LUKS passphrase](#grub-rejects-the-luks-passphrase)
  - [Hibernation fails or does not resume](#hibernation-fails-or-does-not-resume)
  - [TPM2 no longer unlocks root](#tpm2-no-longer-unlocks-root)
- [Final Notes](#final-notes)

## Introduction

Kickstart automates the partitioning, subvolume layout, `/var` NOCOW, `fstab` compression, packages, user and network setup. This method uses two USB drives: one bootable Fedora Everything netinst USB and one FAT32 USB labelled `KS` holding the edited kickstart file.

**LUKS encryption is only available through Kickstart.** There is no manual LUKS walkthrough and no Server LUKS template in this repository. Use the real template [`desktop-luks-kickstart.ks`](../kickstart/desktop-luks-kickstart.ks) for this method. The `-example.ks` files in `kickstart/` are for VMs and can help you as a reference for the marker replacements.

Anaconda refuses an encrypted `/boot`, so the LUKS Kickstart installs on plain Btrfs first. The first `%pre-install` then:

1. Unmounts the sysroot, saves its files, and recreates the Btrfs filesystem inside LUKS2 with the same Btrfs UUID, so `fstab` stays valid.
2. Recreates the six subvolumes and restores the saved files and mounts.
3. Encrypts the optional swap partition and configures GRUB, `/etc/crypttab` and the initramfs in `%post`.

Anaconda never sees the encryption and shows the custom partitioning without a LUKS device; that is expected.

This guide uses LUKS2 with PBKDF2, 500,000 iterations, and SHA-256 because at this time, Fedora's GRUB (2.12) can only read PBKDF2 LUKS2 headers. The default iteration count would make GRUB take minutes to unlock the disk and by default it uses a US keyboard layout.

The LUKS passphrase lives in plaintext in the Kickstart file (`LUKS_PASSPHRASE`). During installation it is kept in RAM under `/run/fedora-indestructible` and shredded at the end of `%pre-install`. Keep the `KS` USB private or delete the file after deployment.

## Prerequisites

- **Installation USB**: A USB with almost 8GB of space to hold the Fedora Everything netinst ISO. (USB 3.0 and up recommended)
- **Kickstart USB**: A USB (any size) that will hold the edited kickstart file for anaconda.
- **System Type**: UEFI firmware
- **Disk Space**: Minimum 30 GB (more recommended for `/home` and snapshots)
- **RAM**: 4 GB minimum, 8 GB+ recommended
- **Internet Connection**: Required during installation for package downloads and during post-reboot setup
- **LUKS passphrase**: At least 12 characters, no single quotes, and separate from the user login password
- **Hibernation**: Requires the optional swap partition with at least RAM + 1 GiB and Secure Boot disabled

## Disk Partitioning Scheme Created by Kickstart

All the templates create a single-disk GPT partitioning scheme with:

| Partition | Label | Type | Format | Size | Mount Point |
|-----------|-------|------|--------|------|-------------|
| **EFI System Partition** | `ESP` | EFI System Partition | FAT32 / vfat | 1 GiB (or 1.0737 GB) | `/boot/efi` |
| **Swap Partition** (optional) | `SWAP` | Linux swap (inside LUKS2) | LUKS2 container with swap | As needed | - |
| **System Partition** | `SYSTEM` | Linux Filesystem (inside LUKS2) | LUKS2 container with BTRFS | Remaining space | - |

**Notes:**
- The ESP stays outside encryption. `SYSTEM` is a LUKS2 container, so `/boot` (inside the `root` subvolume) is encrypted too.
- The template assumes a single swap partition. The swap partition is optional; when present it is converted to LUKS2 and unlocked with the keyfile, keeping its filesystem UUID so `fstab` stays valid.
- Labels `ESP` and `SYSTEM` are **mandatory**, post-install commands use `blkid -L ESP` / `blkid -L SYSTEM`.

### BTRFS Subvolume Layout:

| Subvolume | Mountpoint | Purpose |
|-----------|------------|---------|
| `root` | `/` | Main system subvolume containing `/boot`, `/etc`, `/lib`, `/lib64`, `/usr`, `/mnt`, `/media`, `/afs`, `/bin`, `/dev`, `/proc`, `/sys`, `/run`, `/sbin`, `/root`, `/tmp` |
| `home` | `/home` | Subvolume for user home directory, can be managed by snapper with different settings |
| `opt` | `/opt` | Third-party software, excluded from snapshots |
| `srv` | `/srv` | Server role data, excluded from snapshots |
| `usr_local` | `/usr/local` | Locally compiled software, scripts and source codes, excluded from snapshots |
| `var` | `/var` | Variable data like logs, VMs, containers, DBs. This subvolume is configured with COW disabled |

**Notes:**
- Labels `ESP` and `SYSTEM` are **mandatory**, post-install commands use `blkid -L ESP` / `blkid -L SYSTEM`.
- Unlike Debian or Arch, Fedora no longer needs `/var` split into multiple subvolumes. Since Fedora 36 the RPM database lives in `/usr/lib/sysimage/rpm` (with `/var/lib/rpm` as a symlink). Source: [RelocateRPMToUsr](https://fedoraproject.org/wiki/Changes/RelocateRPMToUsr). This allows boot-to-snapshot and transactional-style recovery.
- The downside: `snapper rollback` is deeply integrated with [SUSE's nested subvolume layout](https://rootco.de/2018-01-19-opensuse-btrfs-subvolumes/) and GRUB plugins. On Fedora it leaves bootloader entries inconsistent, but now we have better workarounds for snapper to have easy and flexible rollbacks, see [plugin explanation](../plugin-explanation.md).
- No dedicated subvolume for `/root` mountpoint (root's home), RHEL design enforces `/root` as a mandatory directory inside `/`. Sources: [Bug 710388](https://bugzilla.redhat.com/show_bug.cgi?id=710388), [wayback machine](https://web.archive.org/web/20260928213401/https://bugzilla.redhat.com/show_bug.cgi?id=710388), [anaconda.conf](https://github.com/rhinstaller/anaconda/blob/7ad05432f13483177d1ff16cb4dd0addc072d6b7/data/anaconda.conf#L271).

### Encryption and Unlock Modes

Uncomment exactly one `UNLOCK_MODE` line in the `%pre` section:

| `UNLOCK_MODE` | Explanation |
|---------------|-------------|
| `keyfile` | Creates `/etc/cryptsetup-keys.d/luks.key`, adds it as a LUKS key, and embeds it in the initramfs. The initramfs unlocks root without a second prompt. |
| `passphrase` | No root keyfile is created. The initramfs asks for the same passphrase again after GRUB. If swap is configured, a keyfile is still created for swap only. |
| `tpm2` | Enrolls the root device in the TPM2 chip during `%pre-install` with `systemd-cryptenroll`; enrollment failure aborts the installation. The TPM2 unlocks root after GRUB. If swap exists, its keyfile is created separately. |
| `tpm2+keyfile` | Always creates the keyfile and adds it as a root key, then tries TPM2 enrollment if a TPM2 device is present. If enrollment succeeds, both methods work and the keyfile stays as fallback. If no usable TPM2 is found, the installer prints a warning, keeps the keyfile, and continues with keyfile-only behavior. |

GRUB always asks for the passphrase because it cannot use a TPM2 token. Keyslot 0 holds the passphrase in every mode; the differences start in the initramfs.

![GRUB LUKS passphrase prompt](../screenshots/kickstart/desktop-luks-grub.png)

![Initramfs LUKS passphrase prompt (passphrase mode)](../screenshots/kickstart/desktop-luks-initramfs.png)

The keyfile is stored inside the encrypted root and listed in the initramfs `install_items`. If no keyfile is present, the system asks for the passphrase again after GRUB. If it's present, the initramfs unlocks root silently.

### Encrypted Swap and Hibernation

The template has one commented-out swap partition line before `SYSTEM`:

```ks
part swap --fstype=swap --label=SWAP --size=REPLACE_SWAP_SIZE --ondisk=REPLACE_DISK
```

Uncomment it and set `REPLACE_SWAP_SIZE` in MiB if you want disk swap. Every swap partition created by the template is converted to LUKS2 and unlocked with the keyfile.

`SWAP_MODE` controls hibernation:

- **`encrypted` (default)**: swap is unlocked silently in the initramfs with the keyfile and used as ordinary swap. No `resume=` is configured.
- **`hibernate`**: use it only together with the swap partition line, sized at least **RAM + 1 GiB**. When swap exists, the installer aborts with a readable MiB error if the partition is smaller. It adds the swap LUKS UUID to the kernel command line, sets `resume=UUID=<swap filesystem UUID>`, and regenerates the initramfs so dracut includes the `resume` module automatically from `resume=` and the initramfs unlocks swap early and resumes from it. Without a swap partition no resume configuration is generated.

Hibernation requires **Secure Boot disabled**: kernel lockdown blocks hibernation while Secure Boot is active. The Kickstart checks swap size but does not check or change the Secure Boot state.

## Installation steps

### Prepare the installation USB

#### 1. Write Fedora Everything netinst

Download the [Fedora Everything netinst](https://fedoraproject.org/misc/#everything) ISO for your Fedora release and write it to the first USB drive with Fedora Media Writer. This will be the USB configured in BIOS/UEFI as the boot device.

![Media Writer](../screenshots/kickstart/writer1.png)

![Media Writer](../screenshots/kickstart/writer2.png)

### Prepare the kickstart USB

#### 2. Format and label the kickstart USB

Format the second USB as FAT32 and set its volume label to `KS` so Anaconda can find it by label. Replace `/dev/sdX1` with the correct USB partition; this erases the USB.

```bash
sudo mkfs.vfat -F32 -n KS /dev/sdX1
sudo mkdir -p /mnt/ks
sudo mount /dev/sdX1 /mnt/ks
```

### Edit the kickstart template

#### 3. Replace the markers

First of all, clone this repository and change to the `kickstart` directory:

```bash
cd ~/
git clone https://github.com/JMarcosHP/Fedora-Indestructible && cd Fedora-Indestructible/kickstart
```

Edit the [`desktop-luks-kickstart.ks`](../kickstart/desktop-luks-kickstart.ks) before copying it to the `KS` USB:

```bash
nano desktop-luks-kickstart.ks
```

Replace the markers:

| Marker | Replace with |
|--------|--------------|
| `REPLACE_DISK` | Whole-disk `/dev/disk/by-id/...` path, without a `-partN` suffix |
| `REPLACE_LUKS_PASSPHRASE` | LUKS passphrase: 12+ characters, single-quoted, US layout, no single quotes |
| `REPLACE_USERNAME` | Wheel user created at install |
| `REPLACE_GECOS` | Full name for the user account (GECOS field in `passwd`) |
| `REPLACE_PASSWORD_HASH` | Password hash from `mkpasswd -m yescrypt` or `openssl passwd -6` |
| `REPLACE_HOSTNAME` | System hostname |
| `REPLACE_DEVICE`, `REPLACE_IP`, `REPLACE_NETMASK`, `REPLACE_GATEWAY`, `REPLACE_NAMESERVER` | Only if you switch DHCP to the commented static network line |
| `REPLACE_TIMEZONE` | Value from `timedatectl list-timezones` |
| `REPLACE_SWAP_SIZE` | Only if you uncomment the optional swap partition line (MiB) |
| `REPLACE_SSH_PUBKEY` | Only if you uncomment the optional `sshkey` line |
| `REPLACE_SERVER` | Only if you uncomment the optional `liveimg` line (host serving the Live `squashfs.img`) |

> **Warning:** The kickstart method ERASES the disk specified in the kickstart file. It is recommended to first double-check and to be careful when declaring the disk device in the file.

#### Find the target disk

Find the exact target disk first. This lists one line per whole disk with its size and model; take the rightmost parameter (`ID-LINK`) of the target disk and complete the path: `REPLACE_DISK=/dev/disk/by-id/<ID-LINK>`. Never use a `usb-...` entry: those are the installation sticks.

```bash
lsblk -dno SIZE,MODEL,ID-LINK | awk 'NF>1'
```

```text
931.5G WDC WD10EZEX-75WN4A1   wwn-0x50014ee267c182e9
232.9G WDC WDS250G2B0A-00SM50 wwn-0x5001b448b5fac926
931.5G KINGSTON SNV2S1000G    nvme-KINGSTON_SNV2S1000G_50026B77856F1891
```

For example, the first disk above, `REPLACE_DISK` becomes `/dev/disk/by-id/wwn-0x50014ee267c182e9`.

#### LUKS passphrase

Replace `REPLACE_LUKS_PASSPHRASE` with a passphrase of at least 12 characters, single-quoted. It is stored in plaintext in the kickstart file: keep the `KS` USB private and delete the file after deployment. Do not reuse the user login password.

#### Unlock mode

In the `%pre` section, just uncomment only one `#` option. Choose `keyfile`, `passphrase`, `tpm2`, or `tpm2+keyfile`; see [Encryption and Unlock Modes](#encryption-and-unlock-modes) for the behavior of each mode.

#### Optional swap partition and hibernation

The template ships one commented-out line before the `SYSTEM` partition. Uncomment it and set `REPLACE_SWAP_SIZE` to the size in MiB (for example `8192` for 8 GiB; use at least your RAM size plus 1 GiB if you plan to hibernate) if you want a dedicated swap partition, and leave it commented otherwise:

```ks
part swap --fstype=swap --label=SWAP --size=8192 --ondisk=REPLACE_DISK
```

The `SYSTEM` partition grows into whatever space remains, so the swap partition takes its share first. Anaconda writes its `fstab` entry and the `%pre-install` tuning preserves it.

To enable hibernation, uncomment `SWAP_MODE=hibernate` in `%pre` and size the swap partition to at least RAM + 1 GiB. Hibernation requires Secure Boot disabled; see [Encrypted Swap and Hibernation](#encrypted-swap-and-hibernation).

#### Network configuration

The template uses DHCP by default. If you need a static IP, comment the DHCP `network` line and uncomment the static alternative with your values. For example:

```bash
network --bootproto=static --device=enp42s0 --ip=192.168.1.3 --netmask=255.255.255.0 --gateway=192.168.1.254 --nameserver=8.8.8.8 --hostname=PC-Gamer --activate
```

#### Accounts, language, keyboard and SSH key

The template already contains these lines; edit their values while the file is open:

- **Root account (locked by default).** `rootpw --lock` leaves root without a password; you administer the system through the wheel user. To unlock root with a password instead, replace that line with `rootpw --iscrypted <HASH>` using a hash generated below (add `--allow-ssh` only if remote root password login is really needed). For key-only root access, keep `rootpw --lock` and add an `sshkey --username=root` line (see SSH key below).
- **User creation and password.** The `user` line creates your administrator (`--groups=wheel`). Generate its password hash interactively so it never lands in shell history, and paste the `$6$...` result into `--password=`, keeping `--iscrypted`:

```bash
openssl passwd -6
```

Replace `REPLACE_GECOS` with your full name (keep the quotes if it has spaces). Optional extras on the same line: `--shell=/bin/zsh`, `--uid=<id>`.
- **Language, keyboard layout and timezone.** Replace the `lang`, `keyboard` and `timezone` lines with your values; `--vckeymap` (console) and `--xlayouts` (graphical) must name the same layout. Browse the valid values with `localectl list-locales`, `localectl list-keymaps` and `timedatectl list-timezones`:

```ks
lang es_ES.UTF-8
keyboard --vckeymap=es --xlayouts='es'
timezone Europe/Madrid --utc
```

- **SSH public key (optional).** Uncomment the `sshkey` line and paste the full contents of your public key file (`cat ~/.ssh/id_ed25519.pub`, one line, inside the quotes). If you do not have a key pair yet, create one with `ssh-keygen -t ed25519`. Repeat the `sshkey` line per key or user. Never put a private key in the kickstart file.

#### Desktop environment

In `%packages`, uncomment exactly one environment matching the desktop you want:

```ks
#@^workstation-product-environment # AKA GNOME Desktop
#@^kde-desktop-environment
```

#### Validate and copy the kickstart

Validate the file before using it, then copy it to the root of the `KS` USB and unmount it:

```bash
ksvalidator desktop-luks-kickstart.ks
cp desktop-luks-kickstart.ks /mnt/ks/desktop-luks-kickstart.ks
sudo umount /mnt/ks
```

> **TIP:** You can check the desktop LUKS kickstart example as a reference for the marker replacements: [`kickstart/desktop-luks-kickstart-example.ks`](../kickstart/desktop-luks-kickstart-example.ks)

### Boot and load the kickstart

#### 4. Edit the GRUB entry

Boot from the installation USB in UEFI mode. On the GRUB menu highlight the install entry, press `e`, and append this to the `linux` line:

```text
inst.ks=hd:LABEL=KS:/desktop-luks-kickstart.ks
```

Press `Ctrl-X` or `F10` to boot. Leave the `initrd` line unchanged.

![GRUB entry edited with inst.ks](../screenshots/kickstart/desktop-luks-cmdline.png)

### Automated installation and first boot

#### 5. Run the automated installation

Anaconda will create the GPT table, the `ESP` and `SYSTEM` partitions, the six Btrfs subvolumes, `/var` NOCOW and `fstab` tuning. `%pre-install` converts `SYSTEM` (and the optional swap) to LUKS2 before packages are written. The Workstation/KDE Plasma desktop environment and packages will be downloaded from the online repositories. The installer will reboot automatically when finished.

![Installation summary](../screenshots/kickstart/desktop-setup1.png)

![Installing the software](../screenshots/kickstart/desktop-setup2.png)

![Installer rebooting](../screenshots/kickstart/desktop-reboot.png)

If `%pre` or `%pre-install` stops the install, read the installer logs in the installer environment:

- `/tmp/fedora-indestructible-pre.log` — settings and passphrase validation
- `/tmp/fedora-indestructible-luks.log` — LUKS conversion, TPM2, swap check
- `/tmp/fedora-indestructible-pre-install.log` — `/var` NOCOW and `fstab`

#### 6. Boot the installed system

Boot the new system and enter the LUKS passphrase at the GRUB prompt. The initramfs then follows the configured unlock mode. Log in with the user and password defined in the kickstart file and complete any desktop welcome wizard if it appears.

![Plasma welcome setup](../screenshots/kickstart/desktop-firstboot-setup1.png)

![Plasma setup completed](../screenshots/kickstart/desktop-firstboot-setup2.png)

![First login](../screenshots/kickstart/desktop-login.png)

![KDE Welcome Center](../screenshots/kickstart/desktop-finish.png)

### Finish the setup

#### 7. Run the remaining setup script

Kickstart already left `/var` with NOCOW and `fstab` with `zstd:3`. Install the helper packages, clone this repository and run `first-boot-setup.sh`; the script detects the Kickstart tuning and skips the `/var`, `fstab` and other steps:

```bash
sudo dnf install -y git snapper libdnf5-plugin-actions btrfs-assistant
cd ~
git clone https://github.com/JMarcosHP/Fedora-Indestructible
cd Fedora-Indestructible/scripts
chmod +x first-boot-setup.sh
sudo ./first-boot-setup.sh
```

The script configures Snapper, grub-btrfs, the DNF5 plugin, `updatedb` and the GRUB menu, then reboots. Continue with Post-Installation.

## Post-Installation

### Verify after reboot

Verify the general and LUKS-specific state after reboot:

```bash
snapper -c root ls
sudo systemctl is-active grub-btrfsd.service snapper-timeline.timer snapper-cleanup.timer
ls -l /usr/local/bin/system-rollback
lsattr /var
cat /etc/fstab
ROOT_LUKS_UUID="$(sudo awk '$1 ~ /^luks-/ {sub(/^UUID=/, "", $2); print $2; exit}' /etc/crypttab)"
sudo cat /etc/crypttab
sudo cryptsetup luksDump "/dev/disk/by-uuid/$ROOT_LUKS_UUID" | sed -n '/^Tokens:/,/^$/p'
swapon --show
cat /proc/cmdline
head -1 /boot/efi/EFI/fedora/grub.cfg
```

The first line of the ESP stub must be `cryptomount -u <root LUKS UUID without dashes>`.

### Optional TPM2 enrollment

If you selected only `keyfile` or `passphrase` as an unlock method, you can enroll to TPM2 after the installation, or to re-enroll after a firmware update or a TPM clear, using the script:

```bash
cd ~/Fedora-Indestructible/scripts
sudo ./first-boot-setup.sh --enroll-tpm2
```

`--enroll-tpm2` works on `tpm2`, `tpm2+keyfile`, `passphrase`, and `keyfile` installs. It requires a TPM2 device and the current LUKS passphrase. When the installed mode did not already use TPM2, the script adds `tpm2-device=auto` to the root entry in `/etc/crypttab`, adds the `tpm2-tss` dracut module, and regenerates the initramfs before rebooting. On `tpm2` and `tpm2+keyfile` installs the token already exists; the script wipes the old TPM2 slot and enrolls it again.

### Back up the LUKS headers

A damaged LUKS header makes the encrypted filesystem unreadable even with a valid passphrase. Back up the root header after installation and again after any keyslot or token change (passphrase change, TPM2 enrollment, keyfile change):

```bash
ROOT_LUKS_UUID="$(sudo awk '$1 ~ /^luks-/ {sub(/^UUID=/, "", $2); print $2; exit}' /etc/crypttab)"
sudo cryptsetup luksHeaderBackup "/dev/disk/by-uuid/$ROOT_LUKS_UUID" \
  --header-backup-file /path/to/private-backup/root-luks-header.img
```

If you configured swap, back up its header too (the second `luks-*` entry in `/etc/crypttab`). Swap holds no persistent data, so a lost swap header can also be recovered by recreating the swap and updating its UUIDs, but having the backup avoids that work.

Store the header backup offline and encrypted. It contains the keyslot material and KDF parameters, so an attacker with the file can attempt offline passphrase guessing; it is not a replacement for the passphrase. Keep more than one copy.

To restore, boot from rescue media, make sure the LUKS device is not open, and write the backup to the raw partition. Use the partition path rather than `/dev/disk/by-uuid/...`, because a corrupted header can remove that symlink:

```bash
sudo cryptsetup luksHeaderRestore /dev/nvme0n1p2 \
  --header-backup-file /path/to/private-backup/root-luks-header.img
```

Restoring is destructive to the current header and rolls keyslots and tokens back to the state captured in the backup.

### Change the LUKS passphrase

Use `cryptsetup luksChangeKey` on the root device, then refresh the header backup:

```bash
ROOT_LUKS_UUID="$(sudo awk '$1 ~ /^luks-/ {sub(/^UUID=/, "", $2); print $2; exit}' /etc/crypttab)"
sudo cryptsetup luksChangeKey "/dev/disk/by-uuid/$ROOT_LUKS_UUID"
```

Refresh the header backup after changing the passphrase or re-enrolling TPM2.

## Maintenance and Troubleshooting

### `grub2-efi-x64` updates erase `cryptomount`

The current `grub2-efi-x64` package replaces `/boot/efi/EFI/fedora/grub.cfg` with a stub that lacks `cryptomount`, which would leave GRUB unable to read the encrypted `/boot`. The Kickstart installs `/usr/local/bin/fix-cryptomount-stub.sh`, a DNF5 `post_transaction` hook, and a kernel-install hook that reinsert `cryptomount` automatically. Verify the fix and rerun it manually if needed:

```bash
head -1 /boot/efi/EFI/fedora/grub.cfg
sudo /usr/local/bin/fix-cryptomount-stub.sh
```

### GRUB rejects the LUKS passphrase

GRUB uses a US keyboard layout regardless of the system keyboard setting. Make sure the passphrase is at least 12 characters, contains no single quote. A wrong passphrase stops at the GRUB prompt or drops to the GRUB command line; reboot and try again.

### Hibernation fails or does not resume

Check that `SWAP_MODE=hibernate` was set with a swap partition of at least RAM + 1 GiB, that Secure Boot is disabled, and that the kernel command line contains `resume=UUID=<swap filesystem UUID>` plus both `rd.luks.uuid=luks-...` entries:

```bash
swapon --show
cat /proc/cmdline
grep -E 'resume|rd.luks.uuid' /proc/cmdline
```

### TPM2 no longer unlocks root

Firmware updates or TPM clears invalidate a sealed TPM2 token. Check that the device has a `systemd-tpm2` token and re-enroll with `first-boot-setup.sh --enroll-tpm2` (on `tpm2+keyfile` installs, the keyfile keeps the system bootable until then):

```bash
ROOT_LUKS_UUID="$(sudo awk '$1 ~ /^luks-/ {sub(/^UUID=/, "", $2); print $2; exit}' /etc/crypttab)"
sudo cryptsetup luksDump "/dev/disk/by-uuid/$ROOT_LUKS_UUID" | sed -n '/^Tokens:/,/^$/p'
cd ~/Fedora-Indestructible
sudo ./scripts/first-boot-setup.sh --enroll-tpm2
```

## Final Notes

You now have:
- Flat Btrfs layout with compression enabled
- Full-disk LUKS2 encryption with the configured unlock mode
- Encrypted swap and hibernation resume when enabled
- Snapper timeline + DNF5/Discover pre/post snapshots
- Bootable snapshots in GRUB
- `system-rollback` for safe full-system recovery
- BTRFS Assistant for GUI snapshot management

Next: test a rollback **now** while healthy, see [Rollback Guide](../rollbacks.md). Check the [troubleshooting section](../rollbacks.md#troubleshooting) if you find issues.

---

**Need help?** Check the [main documentation](../README.md) or open an [issue](https://github.com/JMarcosHP/Fedora-Indestructible/issues).
