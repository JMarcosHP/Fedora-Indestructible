# Snapper DNF5 Plugin + system-rollback

## Table of Contents

- [Overview](#overview)
- [The Problem](#the-problem)
- [The Solution](#the-solution)
- [How It Works](#how-it-works)
  - [1. Transaction Detection](#1-transaction-detection)
  - [2. Important-Flag Gathering](#2-important-flag-gathering)
  - [3. Description Building](#3-description-building)
  - [4. PRE Snapshot](#4-pre-snapshot)
  - [5. POST Snapshot](#5-post-snapshot)
  - [6. Bootable Snapshots](#6-bootable-snapshots)
  - [7. Safe Rollback](#7-safe-rollback)
- [Installation](#installation)
- [Compatibility](#compatibility)
- [Troubleshooting](#troubleshooting)
  - [Check Snapshot Creation and grub-btrfs submenu state](#check-snapshot-creation-and-grub-btrfs-submenu-state)
  - [Verify Rollback Safety with Dry-Run](#verify-rollback-safety-with-dry-run)
- [Technical Details](#technical-details)
  - [Plugin Location](#plugin-location)
  - [Execution Environment](#execution-environment)
- [Credits](#credits)
- [See Also](#see-also)

## Overview

The Snapper [DNF5 plugin](https://github.com/JMarcosHP/snapper-plugin-dnf5) and the [system-rollback](https://github.com/JMarcosHP/Fedora-Indestructible/blob/main/scripts/system-rollback) utility are the critical components that bridge the gap between snapshot creation and bootable system recovery. Unlike openSUSE, which has native integration between Snapper, Zypper, and the bootloader, Fedora requires additional configuration to ensure DNF5 transactions are snapshotted and rollbacks keep GRUB consistent.

The plugin is packaged as `snapper-plugin-dnf5` and installed from [COPR](https://copr.fedorainfracloud.org/coprs/jmarcoshp/snapper-plugin-dnf5/) while the package goes through Fedora review. The rollback utility remains in this repository.

## The Problem

Two gaps exist on vanilla Fedora:

1. **No automatic snapshots**: stock DNF5 never creates Snapper pre/post pairs, so a broken `dnf update` or Discover upgrade has no restore point. This issue parallels [openSUSE Snapper Issue #722](https://github.com/openSUSE/snapper/issues/722), bootloader and snapshot state drift apart without integration.

2. **Unsafe rollback primitive**: `snapper rollback` changes the default subvolume and assumes [SUSE's nested subvolume layout](https://rootco.de/2018-01-19-opensuse-btrfs-subvolumes/). On Fedora's flat layout (and any other distro) it leaves bootloader entries and the Btrfs layout inconsistent, producing unreliable restores.

## The Solution

This repository setup ships two cooperating pieces:

- The packaged `snapper-plugin-dnf5` Python action, which snapshots every filesystem-changing transaction with concise descriptions and an `important=yes|no` flag, and skips empty or reason-only transactions.
- A `system-rollback` script that restores by hand. Renames the target subvolume, creates a writable copy from a RO snapper snapshot and migrates child subvolumes, without ever touching the default subvolume (in this case btrfs top-level ID 5) similar to btrfs-assistant. Allowing to keep GRUB entries consistent.

## How It Works

### 1. Transaction Detection

Every DNF5 transaction (CLI `dnf`, Discover/PackageKit via `dnf5daemon`, Cockpit) triggers `libdnf5-plugin-actions` hooks installed by the package. Both hooks call the same Python action in JSON mode:

- `pre_transaction` queries `trans_packages`, creates the PRE snapshot and stores its state in libdnf5 `actions_vars` under namespaced `snapper_dnf5_*` keys.
- `post_transaction` reads and validates that state, creates the linked POST snapshot and clears its variables.

Hooks use `enabled=host-only`, so transactions with an `--installroot` different from `/` are ignored, and `raise_error=0`, so action errors are logged without aborting DNF5. Transactions with no filesystem changes and reason-change-only transactions are skipped, as is the transaction removing this package. The factory config is `/usr/share/snapper-plugin-dnf5/dnf5-action.conf`; `/etc/snapper-plugin-dnf5.conf` overrides it per key (`SNAPPER_PLUGIN_CONFIG_FILE` changes the override path).

### 2. Important-Flag Gathering

`important_packages` lists glob patterns for critical subsystems (by default kernel, dracut, glibc, systemd, udev, grub2, shim, kernel/linux firmware and microcode). A match on an incoming or outgoing package marks the snapshots with `important=yes` userdata, which Snapper retention can preserve with `NUMBER_LIMIT_IMPORTANT`. The list can be changed in `/etc/snapper-plugin-dnf5.conf` without replacing the rest of the factory config.

### 3. Description Building

The plugin summarizes transactions instead of storing raw command lines:

- CLI: `dnf install htop`, `dnf install 16 packages (rsms-inter-fonts +15)`, `dnf remove 2 packages (tree +1)`.
- GUI: `GUI update 12 packages (kernel +11)`, `GUI install sl`, `GUI remove 2 packages (cowsay +1)`.
- Offline: `dnf offline install sl`.

GUI transactions are detected from `packagekitd` or `dnf5daemon` in the originating process command line. Transactions run with `dnf5 offline _execute` add the `offline` prefix. If `trans_packages` cannot be read, the snapshot degrades to `dnf5 transaction` with `important=no` and logs a warning.

### 4. PRE Snapshot

The pre action reads and merges the configuration and creates the PRE snapshot with `snapper -c <config> create -c number -t pre -p -u important=... -d ...`, then stores config, cleanup algorithm, description, `important` flag and snapshot number in `actions_vars`. `pre_number` is written last as the commit marker. An invalid config logs a warning and skips the snapshot. `fail_on_error=false` is the default: pre snapshot failures are logged and DNF5 continues; with `fail_on_error=true` only a controlled pre snapshot creation failure requests a transaction stop.

### 5. POST Snapshot

The post action validates the stored values from `actions_vars` with the same rules as the config file, creates the linked POST snapshot with the same description and `important` userdata, and clears its namespaced variables. Post failures never stop DNF5 and leave the PRE snapshot unpaired and untouched; there is no state directory, WAL checkpoint or automatic orphan cleanup, so any leftover unpaired PRE snapshot is left to Snapper's cleanup limits.

### 6. Bootable Snapshots

`grub-btrfsd` watches `/.snapshots` and regenerates the GRUB snapshot submenu. `GRUB_BTRFS_IGNORE_SPECIFIC_PATH=("root")` hides the duplicate top-level entry.

### 7. Safe Rollback

`system-rollback <ID>` (see `scripts/system-rollback` header for full usage) uses snapper and btrfs as backend:

1. Mounts Btrfs top-level (`subvolid=5`) temporarily
2. Locates `<target>/.snapshots/<ID>/snapshot`, derives target from the path (even when booted from a read-only snapshot)
3. Records direct child subvolumes (e.g. `.snapshots`)
4. Renames target → `<target>_backup_<timestamp>`
5. Creates a new **writable** snapshot in place of the target
6. Migrates children into the new target, verifies that the rollback is complete and consistent
7. Leaves a backup of the original target

On failure it auto-undoes (moves children back, deletes incomplete snapshot, renames backup back) so a failed run needs no manual recovery, but leaves the backup in case you want to undo the rollback or you selected a wrong snapshot number.

## Installation

The plugin is installed from COPR during first-boot setup, together with the rollback utility. If you previously installed the manual hook scripts from an older revision of this guide, remove them first so DNF5 does not load two hook sets:

```bash
sudo rm -f /etc/dnf/libdnf5-plugins/actions.d/snapper.actions /usr/local/bin/snapper-*.sh
```

Then install the packaged plugin and the rollback utility:

```bash
sudo dnf copr enable jmarcoshp/snapper-plugin-dnf5 -y
sudo dnf check-update || true
sudo dnf install snapper-plugin-dnf5 -y
sudo install -m 755 ~/Fedora-Indestructible/scripts/system-rollback /usr/local/bin/system-rollback
```

Edit `/etc/snapper-plugin-dnf5.conf` with only the keys to override over the factory config: `enabled`, `snapper_config`, `cleanup_algorithm`, `fail_on_error` or `important_packages`. Configs from 0.1.x keep working: `[filters] important_packages` is mapped with a deprecation warning, and the removed `wal_checkpoint`/`state_dir` keys are ignored with a warning.

## Compatibility

`snapper-plugin-dnf5` and `system-rollback` are

**Compatible with:**
- Fedora 44 or newer with DNF5 5.4+ for the plugin (the rollback script is distro-independent)
- Distros using snapper snapshots
- Systems with a flat BTRFS subvolume layout

**Requirements:**
- GRUB2 as the bootloader
- `grub-btrfs` installed and configured for snapshot menu
- Snapper with a configuration for `/` (default `root`, adjustable in `/etc/snapper-plugin-dnf5.conf`)
- BTRFS filesystem with snapshot-capable subvolumes
- `libdnf5-plugin-actions` and `python3` installed (required by `snapper-plugin-dnf5`)

## Troubleshooting

### Check Snapshot Creation and grub-btrfs submenu state

```bash
sudo snapper -c root ls
rpm -q snapper-plugin-dnf5
sudo systemctl status grub-btrfsd
```

### Verify Rollback Safety with Dry-Run

```bash
sudo btrfs subvolume get-default /
sudo system-rollback -n <snapper snapshot number ID> # -n = dry-run, no changes made
```

Default must stay ID `5`. The script warns if it differs.

## Technical Details

### Plugin Location

```
# Actions hook
/usr/share/dnf5/libdnf.plugins.conf.d/actions.d/snapper.actions
# Python action
/usr/libexec/snapper-plugin-dnf5/snapper-dnf5-action
# Factory configuration
/usr/share/snapper-plugin-dnf5/dnf5-action.conf
# Local override (optional)
/etc/snapper-plugin-dnf5.conf
# Rollback
/usr/local/bin/system-rollback
```

### Execution Environment

The Python action runs with root privileges inside the DNF5 transaction context. PRE/POST state travels in libdnf5 `actions_vars` under namespaced `snapper_dnf5_*` keys, so no runtime state directory is created; the shared variables are cleared at the start and end of each transaction.

## Credits

`snapper-plugin-dnf5` is developed and maintained in its own [repository](https://github.com/JMarcosHP/snapper-plugin-dnf5).

Special thanks to [btrfs-assistant](https://gitlab.com/btrfs-assistant/btrfs-assistant) developers for their original code logic idea for btrfs rollbacks.

## See Also

- [Installation variants](https://github.com/JMarcosHP/Fedora-Indestructible#installation-variants)
- [Rollback Guide](https://github.com/JMarcosHP/Fedora-Indestructible/blob/main/rollbacks.md)
- [snapper-plugin-dnf5 repository](https://github.com/JMarcosHP/snapper-plugin-dnf5)
- [snapper-plugin-dnf5 on COPR](https://copr.fedorainfracloud.org/coprs/jmarcoshp/snapper-plugin-dnf5/)
- [openSUSE Snapper Issue #722](https://github.com/openSUSE/snapper/issues/722)
- [Fedora Wiki - Relocate RPM to /usr](https://fedoraproject.org/wiki/Changes/RelocateRPMToUsr)
