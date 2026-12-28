#!/usr/bin/env bash
#
# first-boot-setup.sh - Finish the Fedora Indestructible setup.
# Covers DESKTOP guide steps 12-21 / SERVER guide steps 15-24:
# Btrfs tuning, Snapper, grub-btrfs, DNF5 plugin.
# Script steps are numbered 1-10 to match execution order.
# Usage: sudo ./first-boot-setup.sh [--enroll-tpm2] [--enable-hibernation]

set -euo pipefail

ENROLL_TPM2=0
ENABLE_HIBERNATION=0
for arg in "$@"; do
    case "$arg" in
        --enroll-tpm2) ENROLL_TPM2=1 ;;
        --enable-hibernation) ENABLE_HIBERNATION=1 ;;
        -h|--help)
            echo "Usage: sudo $0 [--enroll-tpm2] [--enable-hibernation]"
            echo "  --enroll-tpm2          Enroll the root LUKS device in TPM2 (adds tpm2-device to crypttab when missing)."
            echo "  --enable-hibernation   Configure resume= on a plain swap partition (requires RAM + 1 GiB)."
            exit 0
            ;;
        *)
            echo "ERROR: unknown option: $arg (use --help)." >&2
            exit 1
            ;;
    esac
done

# Must run as superuser.
if [[ $EUID -ne 0 ]]; then
    echo "ERROR: run as root (sudo ./first-boot-setup.sh)." >&2
    exit 1
fi

# Paths relative to this script (repo/scripts/first-boot-setup.sh).
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "$SCRIPT_DIR")"
ROLLBACK_SRC="$REPO_ROOT/scripts/system-rollback"
UPDATEDB_SRC="$REPO_ROOT/configuration/updatedb.conf"

# Invoking user gets Snapper access (root when run without sudo).
SNAPPER_USER="${SUDO_USER:-root}"

# Required repo files must exist before changing anything.
for f in "$ROLLBACK_SRC" "$UPDATEDB_SRC"; do
    [[ -e "$f" ]] || { echo "ERROR: required file not found: $f" >&2; exit 1; }
done

# Print current step.
step() { echo "==> [Step $1/10] $2"; }

# SELinux permissive during filesystem relabeling work.
setenforce 0

# Step 12: mount Btrfs top-level (subvolid=5) for raw subvolume access.
step "1" "Remount Btrfs top-level"
SYSTEM="$(blkid -L SYSTEM)"
ESP_UUID="$(blkid -t LABEL=ESP -o value -s UUID)"
SYSTEM_UUID="$(blkid -t LABEL=SYSTEM -o value -s UUID)"
mkdir -p /mnt/fedora
mount -o subvolid=5,noatime,nodiratime,space_cache=v2,compress=zstd:3 "$SYSTEM" /mnt/fedora

# Step 13: recreate /var with COW disabled (databases, VMs, containers).
# Kickstart's %pre-install already sets +C on the empty subvolume.
step "2" "Disable COW for /var"
cd /mnt/fedora
if lsattr -d /mnt/fedora/var 2>/dev/null | awk '{print $1}' | grep -q C; then
    echo "==> /var already has NOCOW (+C); skipping rebuild"
else
    mv var var-tmp
    btrfs subvolume create var
    chattr +C var
    cp -ar var-tmp/. var/
    # Nested subvolumes (e.g. lib/portables) were flattened by the copy;
    # rebuild each as a real subvolume, shallowest first.
    NESTED_LIST="$(btrfs subvolume list -o /mnt/fedora/var-tmp | sed -n 's/.* path //p' | sed 's|^var-tmp/||')"
    if [[ -n "$NESTED_LIST" ]]; then
        echo "$NESTED_LIST" | awk -F/ '{print NF, $0}' | sort -n | cut -d' ' -f2- |
        while IFS= read -r rel; do
            mv "/mnt/fedora/var/$rel" "/mnt/fedora/var/$rel.migrate-tmp"
            btrfs subvolume create "/mnt/fedora/var/$rel"
            chattr +C "/mnt/fedora/var/$rel"
            cp -ar "/mnt/fedora/var/$rel.migrate-tmp/." "/mnt/fedora/var/$rel/"
            rm -rf "/mnt/fedora/var/$rel.migrate-tmp"
        done
    fi
    # Delete original nested subvolumes deepest-first, then var-tmp itself.
    btrfs subvolume list -o /mnt/fedora/var-tmp | sed -n 's/.* path //p' \
        | awk -F/ '{print NF, $0}' | sort -rn | cut -d' ' -f2- \
        | while IFS= read -r child; do
            btrfs subvolume delete "/mnt/fedora/$child"
        done
    btrfs subvolume delete /mnt/fedora/var-tmp
    VAR_ID="$(btrfs subvolume show /mnt/fedora/var | awk '/Subvolume ID:/ {print $NF}')"
    umount -l /var && mount -o "subvolid=$VAR_ID",noatime,nodiratime,space_cache=v2 "$SYSTEM" /var
fi
# Expect the C flag below.
lsattr -d /mnt/fedora/var

# Step 14: rewrite fstab with zstd compression (none for /var by design).
# Any pre-existing swap entry is preserved as-is.
step "3" "Tune fstab"
FSTAB_FILE=/mnt/fedora/root/etc/fstab
FSTAB_PRETUNED=0
if grep -q 'subvol=root,noatime,space_cache=v2,compress=zstd:3' "$FSTAB_FILE"; then
    FSTAB_PRETUNED=1
    echo "==> fstab already tuned; skipping rewrite"
else
    SWAP_ENTRIES="$(awk '$1 !~ /^#/ && $3 == "swap"' "$FSTAB_FILE")"
    (
        head -n 10 "$FSTAB_FILE" | awk '$1 ~ /^#/ || $3 != "swap"'
        cat <<EOF
UUID=$ESP_UUID                             /boot/efi   vfat   noatime,errors=remount-ro,umask=0077,shortname=winnt                0 1
UUID=$SYSTEM_UUID  /           btrfs  subvol=root,noatime,space_cache=v2,compress=zstd:3                  0 0
UUID=$SYSTEM_UUID  /home       btrfs  subvol=home,noatime,space_cache=v2,compress=zstd:3                  0 0
UUID=$SYSTEM_UUID  /opt        btrfs  subvol=opt,noatime,space_cache=v2,compress=zstd:3                   0 0
UUID=$SYSTEM_UUID  /srv        btrfs  subvol=srv,noatime,space_cache=v2,compress=zstd:3                   0 0
UUID=$SYSTEM_UUID  /usr/local  btrfs  subvol=usr_local,noatime,space_cache=v2,compress=zstd:3             0 0
UUID=$SYSTEM_UUID  /var        btrfs  subvol=var,noatime,space_cache=v2                                   0 0
EOF
        if [[ -n "$SWAP_ENTRIES" ]]; then
            # Realign to the same columns as the injected entries above.
            awk '{ printf "%-41s  %-10s  %-5s  %-66s  %s %s\n", $1, $2, $3, $4, $5, $6 }' <<< "$SWAP_ENTRIES"
        fi
    ) > "$FSTAB_FILE.tmp" && mv -f "$FSTAB_FILE.tmp" "$FSTAB_FILE"
fi
systemctl daemon-reload
mount -av

# Step 15: defragment existing data with zstd.
step "4" "Recompress with zstd"
if (( FSTAB_PRETUNED )); then
    echo "==> compression already tuned by kickstart; skipping defragment"
else
    btrfs filesystem defragment -r -v -czstd /mnt/fedora/{root,home,srv,opt,usr_local}
fi
cd /

# Step 16: show GRUB menu (needed to boot snapshots).
step "5" "Unhide GRUB menu"
grub2-editenv list
grub2-editenv - unset menu_auto_hide

# Optional desktop hibernation on a plain swap partition.
if (( ENABLE_HIBERNATION )); then
    echo "==> [Hibernation] Configure resume from swap"
    SWAP_DEV="$(findmnt --fstab --evaluate -n -t swap -o SOURCE | head -n1 || true)"
    if [[ -z "$SWAP_DEV" ]]; then
        SWAP_DEV="$(blkid -t LABEL=SWAP -o device | head -n1 || true)"
    fi
    [[ -n "$SWAP_DEV" ]] || {
        echo "ERROR: no swap partition found in /etc/fstab or labelled SWAP." >&2
        exit 1
    }
    if [[ "$(lsblk -no TYPE "$SWAP_DEV" | head -n1)" == "crypt" ||
          "$(lsblk -no FSTYPE "$SWAP_DEV" | head -n1)" == "crypto_LUKS" ]] ||
       { command -v cryptsetup >/dev/null && cryptsetup isLuks "$SWAP_DEV" >/dev/null 2>&1; }; then
        echo "ERROR: swap is encrypted; use SWAP_MODE=hibernate in the LUKS kickstart." >&2
        exit 1
    fi
    SWAP_BYTES="$(lsblk -b -n -d -o SIZE "$SWAP_DEV")"
    MEM_BYTES="$(awk '/^MemTotal:/ {print $2 * 1024}' /proc/meminfo)"
    REQUIRED_BYTES=$(( MEM_BYTES + 1073741824 ))
    if (( SWAP_BYTES < REQUIRED_BYTES )); then
        SWAP_MIB=$(( (SWAP_BYTES + 1048575) / 1048576 ))
        REQUIRED_MIB=$(( (REQUIRED_BYTES + 1048575) / 1048576 ))
        echo "ERROR: hibernation requires swap >= RAM + 1 GiB (swap ${SWAP_MIB} MiB < required ${REQUIRED_MIB} MiB)." >&2
        exit 1
    fi
    SB_VAR="$(find /sys/firmware/efi/efivars -maxdepth 1 -name 'SecureBoot-*' 2>/dev/null | head -n1 || true)"
    if [[ -n "$SB_VAR" ]]; then
        SB_VAL="$(od -An -t u1 -j 4 -N 1 "$SB_VAR" 2>/dev/null | tr -d ' ' || true)"
        if [[ "$SB_VAL" == "1" ]]; then
            echo "WARNING: Secure Boot is enabled; hibernation will not work until it is disabled." >&2
        fi
    fi
    SWAP_UUID="$(blkid -c /dev/null -s UUID -o value "$SWAP_DEV")"
    [[ -n "$SWAP_UUID" ]] || {
        echo "ERROR: could not read swap filesystem UUID." >&2
        exit 1
    }
    RESUME_ARGS="resume=UUID=$SWAP_UUID"
    sed -Ei '/^GRUB_CMDLINE_LINUX=/ s/ ?resume=[^ "]+//g' /etc/default/grub
    sed -i "/^GRUB_CMDLINE_LINUX=/ s|\"\$| $RESUME_ARGS\"|" /etc/default/grub
    if [[ -f /etc/kernel/cmdline ]]; then
        sed -Ei 's/ ?resume=[^ ]+//g' /etc/kernel/cmdline
        sed -i "s|\$| $RESUME_ARGS|" /etc/kernel/cmdline
    fi
    dracut --force --regenerate-all
    grub2-mkconfig -o /boot/grub2/grub.cfg
fi

# Step 17: keep locate fast on Btrfs (skip snapshots and bind mounts).
step "6" "Tune updatedb"
cp "$UPDATEDB_SRC" /etc/updatedb.conf

# Step 18: create Snapper config for / with timeline retention.
step "7" "Configure Snapper"
snapper -c root create-config /
snapper -c root set-config \
    ALLOW_USERS="$SNAPPER_USER" \
    SYNC_ACL=yes \
    BACKGROUND_COMPARISON=yes \
    NUMBER_CLEANUP=yes \
    NUMBER_MIN_AGE=1800 \
    NUMBER_LIMIT=20 \
    NUMBER_LIMIT_IMPORTANT=20 \
    TIMELINE_CREATE=yes \
    TIMELINE_CLEANUP=yes \
    TIMELINE_MIN_AGE=1800 \
    TIMELINE_LIMIT_HOURLY=3 \
    TIMELINE_LIMIT_DAILY=2 \
    TIMELINE_LIMIT_WEEKLY=1 \
    TIMELINE_LIMIT_MONTHLY=0 \
    TIMELINE_LIMIT_YEARLY=0 \
    EMPTY_PRE_POST_CLEANUP=yes \
    EMPTY_PRE_POST_MIN_AGE=3600
# /.snapshots created while permissive stays unlabeled_t; relabel or snapperd_t cannot write after enforcing.
restorecon -v /.snapshots
systemctl disable snapper-boot.timer
systemctl enable --now snapper-timeline.timer
systemctl enable --now snapper-cleanup.timer

# Step 19: bootable snapshots in GRUB via COPR package.
step "8" "Install grub-btrfs"
dnf copr enable jmarcoshp/grub-btrfs -y
dnf check-update || true
dnf install grub-btrfs -y
systemctl enable --now grub-btrfsd.service
sed -i \
    -e 's|^GRUB_BTRFS_IGNORE_SPECIFIC_PATH=("@")|GRUB_BTRFS_IGNORE_SPECIFIC_PATH=("root")|' \
    /etc/default/grub-btrfs/config
grub2-mkconfig -o /boot/grub2/grub.cfg

# Step 20: DNF5 snapshot plugin from COPR and rollback utility.
step "9" "Install DNF5 plugin and system-rollback"
dnf copr enable jmarcoshp/snapper-plugin-dnf5 -y
dnf check-update || true
dnf install snapper-plugin-dnf5 -y
install -m 755 "$ROLLBACK_SRC" /usr/local/bin/system-rollback

# Optional TPM2 enrollment; also adds tpm2-device to passphrase/keyfile installs.
if (( ENROLL_TPM2 )); then
    echo "==> [TPM2] Enroll root LUKS device"
    # tpm2-tools for TPM2 utilities; systemd-udev provides systemd-cryptenroll.
    dnf install -y tpm2-tools systemd-udev
    command -v systemd-cryptenroll >/dev/null || {
        echo "ERROR: systemd-cryptenroll not found." >&2
        exit 1
    }
    ROOT_SRC="$(findmnt -n -v -o SOURCE /)"
    if ! cryptsetup status "$ROOT_SRC" >/dev/null 2>&1; then
        echo "ERROR: root is not on an active LUKS device." >&2
        exit 1
    fi
    LUKS_DEV="$(LC_ALL=C cryptsetup status "$ROOT_SRC" | awk '$1 == "device:" {print $2; exit}')"
    [[ -b "$LUKS_DEV" ]] || {
        echo "ERROR: could not find backing LUKS device for $ROOT_SRC." >&2
        exit 1
    }
    LUKS_UUID="$(cryptsetup luksUUID "$LUKS_DEV")"
    grep -Eq "^[^#].*UUID=${LUKS_UUID}[[:space:]]" /etc/crypttab || {
        echo "ERROR: no crypttab entry for root LUKS device $LUKS_UUID." >&2
        exit 1
    }
    [[ -e /dev/tpmrm0 || -e /dev/tpm0 ]] || {
        echo "ERROR: no TPM2 device found." >&2
        exit 1
    }
    echo "==> Enter the current LUKS passphrase when systemd-cryptenroll asks"
    systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto "$LUKS_DEV"
    # Add TPM2 to the initramfs unlock path when the install mode did not (passphrase/keyfile).
    if ! grep -Eq "^[^#].*UUID=${LUKS_UUID} .*tpm2-device" /etc/crypttab; then
        sed -i -E "/^[^#].*UUID=${LUKS_UUID}[[:space:]]/ s/(luks[^[:space:]]*)$/\1,tpm2-device=auto/" /etc/crypttab
    fi
    DRACUT_CONF=/etc/dracut.conf.d/90-luks.conf
    if ! grep -q 'tpm2-tss' "$DRACUT_CONF" 2>/dev/null; then
        [[ -f "$DRACUT_CONF" ]] || printf '%s\n' 'add_dracutmodules+=" crypt "' > "$DRACUT_CONF"
        echo 'add_dracutmodules+=" tpm2-tss "' >> "$DRACUT_CONF"
    fi
    dracut --force --regenerate-all
fi

# Step 21: cleanup, restore SELinux, reboot with countdown.
step "10" "Unmount and reboot"
umount -R /mnt/fedora
setenforce 1
echo "Setup complete. Rebooting in 5 seconds (Ctrl+C to cancel)..."
for i in 5 4 3 2 1; do
    echo "$i..."
    sleep 1
done
reboot
