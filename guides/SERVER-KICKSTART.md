# Fedora Indestructible: Server Kickstart (recommended)

> *Maximum uptime, minimal fear—update your server with a safety net.*

## Table of Contents

- [Introduction](#introduction)
- [Prerequisites](#prerequisites)
- [Disk Partitioning Scheme Created by Kickstart](#disk-partitioning-scheme-created-by-kickstart)
  - [BTRFS Subvolume Layout:](#btrfs-subvolume-layout)
- [Installation steps](#installation-steps)
  - [Prepare the installation USB](#prepare-the-installation-usb)
  - [Prepare the kickstart USB](#prepare-the-kickstart-usb)
  - [Edit the kickstart template](#edit-the-kickstart-template)
    - [Replace the markers](#3-replace-the-markers)
    - [Find the target disk](#find-the-target-disk)
    - [Optional swap partition](#optional-swap-partition)
    - [Network configuration](#network-configuration)
    - [Accounts, language, keyboard and SSH key](#accounts-language-keyboard-and-ssh-key)
    - [Validate and copy the kickstart](#validate-and-copy-the-kickstart)
  - [Boot and load the kickstart](#boot-and-load-the-kickstart)
  - [Automated installation and first boot](#automated-installation-and-first-boot)
  - [Finish the setup](#finish-the-setup)
- [Post-Installation](#post-installation)
- [Final Notes](#final-notes)

## Introduction

Kickstart automates the partitioning, subvolume layout, `/var` NOCOW, `fstab` compression, packages, user and network setup. This method uses two USB drives: one bootable Fedora Everything netinst USB and one FAT32 USB labelled `KS` holding the edited kickstart file.

Use the real template [`server-kickstart.ks`](../kickstart/server-kickstart.ks) for this method. The `-example.ks` files in `kickstart/` are for VMs and can help you as a reference for the marker replacements.

## Prerequisites

- **Installation USB**: A USB with almost 8GB of space to hold the Fedora Server ISO. (USB 3.0 and up recommended)
- **Kickstart USB**: A USB (any size) that will hold the edited kickstart file for anaconda.
- **System Type**: UEFI firmware
- **Disk Space**: Minimum 30 GB (more for snapshots, and your specific server role)
- **RAM**: 4 GB minimum, 8 GB+ recommended
- **Internet Connection**: Required during installation with netinst and during post-reboot setup

## Disk Partitioning Scheme Created by Kickstart

All the templates create a single-disk GPT partitioning scheme with:

| Partition | Label | Type | Format | Size | Mount Point |
|-----------|-------|------|--------|------|-------------|
| **EFI System Partition** | `ESP` | EFI System Partition | FAT32 / vfat | 1 GiB (or 1.0737 GB) | `/boot/efi` |
| **Swap Partition** (optional) | `SWAP` | Swap | swap | As needed | - |
| **System Partition** | `SYSTEM` | Linux Filesystem | BTRFS | Remaining space | - |

### BTRFS Subvolume Layout:

| Subvolume | Mountpoint | Purpose |
|-----------|------------|---------|
| `root` | `/` | This is the main subvolume where the most important system directories will reside, like: `/boot`, `/etc`, `/lib`, `/lib64`, `/usr`, `/mnt`, `/media`, `/afs`, `/bin`, `/dev`, `/proc`, `/sys`, `/run`, `/sbin`, `/root`, `/tmp` |
| `home` | `/home` | Subvolume for user home directory, can be managed by snapper with different settings |
| `opt` | `/opt` | Third-party software, excluded from snapshots |
| `srv` | `/srv` | Server role data, excluded from snapshots |
| `usr_local` | `/usr/local` | Locally compiled software, scripts and source codes, excluded from snapshots |
| `var` | `/var` | Variable data like: logs, VMs, containers, DBs. This subvolume will be configured with COW disabled |

**Notes:**
- Labels `ESP` and `SYSTEM` are **mandatory**, post-install commands use `blkid -L ESP` / `blkid -L SYSTEM`.
- Unlike Debian or Arch, Fedora no longer needs `/var` split into multiple subvolumes. Since Fedora 36 the RPM database lives in `/usr/lib/sysimage/rpm` (with `/var/lib/rpm` as a symlink). Source: [RelocateRPMToUsr](https://fedoraproject.org/wiki/Changes/RelocateRPMToUsr). This allows boot-to-snapshot and transactional-style recovery.
- The downside: `snapper rollback` is deeply integrated with [SUSE's nested subvolume layout](https://rootco.de/2018-01-19-opensuse-btrfs-subvolumes/) and GRUB plugins. On Fedora it leaves bootloader entries inconsistent, but now we have better workarounds for snapper to have easy and flexible rollbacks, see [plugin explanation](../plugin-explanation.md).
- No dedicated subvolume for `/root` mountpoint (root's home), RHEL design enforces `/root` as a mandatory directory inside `/`. Sources: [Bug 710388](https://bugzilla.redhat.com/show_bug.cgi?id=710388), [wayback machine](https://web.archive.org/web/20260928213401/https://bugzilla.redhat.com/show_bug.cgi?id=710388), [anaconda.conf](https://github.com/rhinstaller/anaconda/blob/7ad05432f13483177d1ff16cb4dd0addc072d6b7/data/anaconda.conf#L271).

## Installation steps

### Prepare the installation USB

#### 1. Write the Fedora Server ISO

Choose one Fedora Server image and write it to the first USB drive with Fedora Media Writer:

- **Fedora Server DVD**: full offline installer, larger ISO, useful when the target has no network during install.
- **Fedora Server netinst**: smaller installer that downloads the package set from the online repositories.

This will be the USB configured in BIOS/UEFI as the boot device.

![Media Writer](../screenshots/kickstart/writer1.png)

![Media Writer](../screenshots/kickstart/writer-server.png)

### Prepare the kickstart USB

#### 2. Format and label the kickstart USB

Format the second USB as FAT32 and set its volume label to `KS` so Anaconda can find it by label. Replace `/dev/sdX1` with the correct USB partition; this erases the USB.

```bash
sudo mkfs.vfat -F32 -n KS /dev/sdX1
sudo mkdir -p /mnt/ks
sudo mount /dev/sdX1 /mnt/ks
```

### Edit the kickstart template


| Marker | Replace with |
|--------|--------------|
| `REPLACE_DISK` | Whole-disk `/dev/disk/by-id/...` path from the listing above, without a `-partN` suffix |
| `REPLACE_USERNAME` | Wheel user created at install |
| `REPLACE_GECOS` | Full name for the user account (GECOS field in `passwd`) |
| `REPLACE_PASSWORD_HASH` | Password hash from `mkpasswd -m yescrypt` or `openssl passwd -6` |
| `REPLACE_HOSTNAME` | System hostname |
| `REPLACE_TIMEZONE` | Value from `timedatectl list-timezones` |
| `REPLACE_DEVICE`, `REPLACE_IP`, `REPLACE_NETMASK`, `REPLACE_GATEWAY`, `REPLACE_NAMESERVER` | Only if you switch DHCP to the commented static network line |
| `REPLACE_SWAP_SIZE` | Only if you uncomment the optional swap partition line (MiB) |
| `REPLACE_SSH_PUBKEY` | Only if you uncomment the optional `sshkey` line |

> **Warning:** The kickstart method ERASES the disk specified in the kickstart file. It is recomended to first double-check and to be careful when declaring the disk device in the file.

**Note:**

- Dual-boot can be used from another disk or after completing the installation with this method.

#### 3. Replace the markers

First of all, clone this repository and change to the `kickstart` directory:

```bash
cd ~/
git clone https://github.com/JMarcosHP/Fedora-Indestructible && cd Fedora-Indestructible/kickstart
```

Edit the [`server-kickstart.ks`](../kickstart/server-kickstart.ks)   before copying it to the `KS` USB:

```bash
vim server-kickstart.ks
```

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

For the first disk above, `REPLACE_DISK` becomes `/dev/disk/by-id/wwn-0x50014ee267c182e9`.

#### Optional swap partition

The template ships one commented-out line before the `SYSTEM` partition. Uncomment it and set `REPLACE_SWAP_SIZE` to the size in MiB (for example `8192` for 8 GiB) if you want a dedicated swap partition, and leave it commented otherwise:

```ks
part swap --fstype=swap --label=SWAP --size=8192 --ondisk=REPLACE_DISK
```

The `SYSTEM` partition grows into whatever space remains, so the swap partition takes its share first. Anaconda writes its `fstab` entry and the `%pre-install` tuning preserves it.

#### Network configuration

The template uses DHCP by default. If you need a static IP, comment the DHCP `network` line and uncomment the static alternative with your values. For example:

```bash
network --bootproto=static --device=enp4s0 --ip=192.168.1.2 --netmask=255.255.255.0 --gateway=192.168.1.254 --nameserver=1.1.1.1 --hostname=Homelab --activate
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

#### Validate and copy the kickstart

Validate the file before using it, then copy it to the root of the `KS` USB and unmount it:

```bash
ksvalidator server-kickstart.ks
cp server-kickstart.ks /mnt/ks/server-kickstart.ks
sudo umount /mnt/ks
```

> **TIP:** You can check the server kickstart example as a reference for the marker replacements: [`kickstart/server-kickstart-example.ks`](../kickstart/server-kickstart-example.ks)

### Boot and load the kickstart

#### 4. Edit the GRUB entry

Boot from the installation USB in UEFI mode. On the GRUB menu highlight the install entry, press `e`, and append this to the `linux` line:

```text
inst.ks=hd:LABEL=KS:/server-kickstart.ks
```

Press `Ctrl-X` or `F10` to boot. Leave the `initrd` line unchanged.

![GRUB entry edited with inst.ks](../screenshots/kickstart/server-cmdline.png)

### Automated installation and first boot

#### 5. Run the automated installation

Anaconda will create the GPT table, the `ESP` and `SYSTEM` partitions, the six Btrfs subvolumes, `/var` NOCOW and `fstab` tuning then it will install the packages and configure the system according to the kickstart file. The installer will reboot automatically when finished.

![Automated installation started](../screenshots/kickstart/server-setup1.png)

![Creating the Btrfs layout](../screenshots/kickstart/server-setup2.png)

#### 6. Boot the installed system

Boot the new system and log in with the user and password defined in the kickstart file, over TTY, SSH or Cockpit. If you configured a static IP, verify it before connecting.

![First login on the installed server](../screenshots/kickstart/server-finish.png)

### Finish the setup

#### 7. Run the remaining setup script

Kickstart already left `/var` with NOCOW and `fstab` with `zstd:3`. Install the helper packages (they are not in the Server DVD repository), clone this repository and run `first-boot-setup.sh`; the script detects the Kickstart tuning and skips the `/var`, `fstab` and other steps:

```bash
sudo dnf install -y git snapper libdnf5-plugin-actions
cd ~
git clone https://github.com/JMarcosHP/Fedora-Indestructible
cd Fedora-Indestructible/scripts
chmod +x first-boot-setup.sh
sudo ./first-boot-setup.sh
```

The script configures Snapper, grub-btrfs, the DNF5 plugin, `updatedb` and the GRUB menu, then reboots. Continue with Post-Installation.

## Post-Installation

Verify after reboot:

```bash
snapper -c root ls
sudo systemctl is-active grub-btrfsd.service snapper-timeline.timer snapper-cleanup.timer
ls -l /usr/local/bin/system-rollback
lsattr /var
cat /etc/fstab
```

Ensure Cockpit is reachable at `https://<server-ip>:9090` for the rollback tests.

## Final Notes

You now have a headless Fedora Server with:
- A fully operational server with cockpit management
- Flat Btrfs layout with compression enabled
- Snapper + DNF5 pre/post snapshots
- Bootable GRUB snapshots
- `system-rollback` for safe full-system recovery

Next: test a rollback with Cockpit + CLI, see [Rollback Guide](../rollbacks.md#server-cockpit--system-rollback). Check the [troubleshooting section](../rollbacks.md#troubleshooting) if you find issues.

---

**Need help?** Check the [main documentation](../README.md) or open an [issue](https://github.com/JMarcosHP/Fedora-Indestructible/issues).
