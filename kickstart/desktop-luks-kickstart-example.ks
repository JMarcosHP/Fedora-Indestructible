# Fedora Indestructible - Desktop kickstart (LUKS2, /boot inside Btrfs)
#
# Covers: UEFI partitioning (ESP + SYSTEM + 6 subvolumes), LUKS2 encryption,
# packages, user/network/locale, and %pre-install LUKS + /var NOCOW + fstab tuning.
#
# Before booting: replace every REPLACE_* marker in this file.
#
# WARNING: This template ERASES the whole disk.
#
# Encryption: Anaconda refuses an encrypted /boot, so it installs on plain
# Btrfs and the first %pre-install recreates it inside LUKS2 (same UUID)
# before any package is written. GRUB reads LUKS2 with PBKDF2 only.
# The passphrase is set in LUKS_PASSPHRASE (plaintext in this file; keep
# the KS USB private). GRUB reads it with a US layout at boot.
#
# Validate syntax first: ksvalidator desktop-luks-kickstart-example.ks

graphical

# --- Storage Configuration ---

# Example: REPLACE_DISK=/dev/disk/by-id/wwn-0x43656rf4762367e6
ignoredisk --only-use=/dev/disk/by-id/virtio-fedora-disk
zerombr
clearpart --all --initlabel --disklabel=gpt --drives=/dev/disk/by-id/virtio-fedora-disk
bootloader --location=mbr --boot-drive=/dev/disk/by-id/virtio-fedora-disk
part /boot/efi --fstype=efi --label=ESP --size=1024 --ondisk=/dev/disk/by-id/virtio-fedora-disk --fsoptions="umask=0077,shortname=winnt"

# Disk swap is optional. To add it, uncomment the
# next line; by default it is encrypted without hibernation.
# For hibernation, uncomment SWAP_MODE in %pre.
# Size in MiB (RAM + 1 GiB or more to hibernate); SYSTEM gets the rest.
# part swap --fstype=swap --label=SWAP --size=9216 --ondisk=/dev/disk/by-id/virtio-fedora-disk

part btrfs.sys --fstype=btrfs --grow --ondisk=/dev/disk/by-id/virtio-fedora-disk
btrfs none --label=SYSTEM btrfs.sys
btrfs / --subvol --name=root SYSTEM
btrfs /home --subvol --name=home SYSTEM
btrfs /opt --subvol --name=opt SYSTEM
btrfs /srv --subvol --name=srv SYSTEM
btrfs /usr/local --subvol --name=usr_local SYSTEM
btrfs /var --subvol --name=var SYSTEM

# Live-image payloads are not kickstartable from liveinst. To deploy the
# Workstation/KDE squashfs.img from a netinst boot instead, uncomment:
# liveimg --url=http://REPLACE_SERVER/path/to/squashfs.img

%pre --erroronfail --log=/tmp/fedora-indestructible-pre.log
set -euo pipefail

# --- user choices: to change one, move the '#' to the other line ---
# UNLOCK_MODE=keyfile       # one passphrase (GRUB); initramfs uses a keyfile
# UNLOCK_MODE=passphrase    # passphrase twice: GRUB and initramfs
# UNLOCK_MODE=tpm2          # GRUB passphrase; TPM2 enrolled during install (to re-enroll: first-boot-setup.sh --enroll-tpm2)
UNLOCK_MODE=tpm2+keyfile  # TPM2 if present else keyfile fallback; keyfile embedded in initramfs

# Uncomment ONLY if the "part swap" line is uncommented and you want
# hibernation (requires Secure Boot disabled).
# SWAP_MODE=hibernate

# LUKS passphrase for keyslot 0 and GRUB (single-quoted, US layout, 12+ chars).
# WARNING: it is stored in plaintext in this kickstart; keep the KS USB private,
# or delete the file after deployment immediately.
LUKS_PASSPHRASE='indestructible'

# Fill in the defaults and reject typos before touching the disk.
UNLOCK_MODE="${UNLOCK_MODE:-keyfile}"
SWAP_MODE="${SWAP_MODE:-encrypted}"
if [[ ! "$UNLOCK_MODE" =~ ^(keyfile|passphrase|tpm2|tpm2\+keyfile)$ ||
      ! "$SWAP_MODE" =~ ^(encrypted|hibernate)$ ]]; then
    echo "ERROR: invalid UNLOCK_MODE or SWAP_MODE." >&2
    exit 1
fi

# Private directory in RAM, shared with the %pre-install script.
umask 077
STATE_DIR=/run/fedora-indestructible
mkdir -p "$STATE_DIR"
printf 'UNLOCK_MODE=%s\nSWAP_MODE=%s\n' "$UNLOCK_MODE" "$SWAP_MODE" > "$STATE_DIR/settings"

# Validate the declared passphrase and hand it to %pre-install.
LUKS_PASSPHRASE="${LUKS_PASSPHRASE:-}"
if [[ "$LUKS_PASSPHRASE" == "REPLACE_LUKS_PASSPHRASE" ||
      ${#LUKS_PASSPHRASE} -lt 12 ]]; then
    echo "ERROR: set LUKS_PASSPHRASE (12+ characters) in the kickstart." >&2
    exit 1
fi
printf '%s' "$LUKS_PASSPHRASE" > "$STATE_DIR/passphrase"
unset LUKS_PASSPHRASE
%end

# Encrypt SYSTEM (and swap) while the target is still almost empty.
%pre-install --erroronfail --log=/tmp/fedora-indestructible-luks.log
set -euo pipefail
shopt -s inherit_errexit  # also stop on errors inside $(...)

SYSROOT=/mnt/sysimage
CHROOT_VIEW=/mnt/sysroot
STATE_DIR=/run/fedora-indestructible
PASS_FILE="$STATE_DIR/passphrase"
KEY_FILE="$SYSROOT/etc/cryptsetup-keys.d/luks.key"
BACKUP="$STATE_DIR/sysroot.tar"
SUBVOLUMES=(root home opt srv usr_local var)
source "$STATE_DIR/settings"

# Format a device as LUKS2 (GRUB compatible) and open it as luks-<uuid>.
luks_create() {
    local device="$1" uuid
    # Default iterations (~8M) make GRUB take minutes at boot; 500k takes seconds.
    cryptsetup luksFormat --batch-mode --type luks2 --pbkdf pbkdf2 \
        --pbkdf-force-iterations 500000 --hash sha256 \
        --key-file "$PASS_FILE" "$device"
    uuid="$(cryptsetup luksUUID "$device")"
    cryptsetup open --key-file "$PASS_FILE" "$device" "luks-$uuid"
    echo "$uuid"
}

# Add the random keyfile as a second key (fast: it is not guessable).
luks_add_keyfile() {
    cryptsetup luksAddKey --batch-mode --pbkdf pbkdf2 --pbkdf-force-iterations 1000 \
        --key-file "$PASS_FILE" "$1" "$KEY_FILE"
}

# Locate the partitions Anaconda just created, on the target disk only.
SYSTEM_DEV="$(findmnt -n -v -o SOURCE "$SYSROOT")"
DISK="/dev/$(lsblk -n -d -o PKNAME "$SYSTEM_DEV")"
SWAP_DEV="$(lsblk -n -l -p -o NAME,FSTYPE "$DISK" | awk '$2 == "swap" {print $1}')"
FS_UUID="$(blkid -c /dev/null -s UUID -o value "$SYSTEM_DEV")"

# Hibernation needs swap >= RAM + 1 GiB (LUKS header eats into the partition).
if [[ "$SWAP_MODE" == hibernate && -n "$SWAP_DEV" ]]; then
    SWAP_BYTES="$(lsblk -b -n -d -o SIZE "$SWAP_DEV")"
    MEM_BYTES="$(awk '/^MemTotal:/ {print $2 * 1024}' /proc/meminfo)"
    REQUIRED_BYTES=$(( MEM_BYTES + 1073741824 ))
    if (( SWAP_BYTES < REQUIRED_BYTES )); then
        SWAP_MIB=$(( (SWAP_BYTES + 1048575) / 1048576 ))
        REQUIRED_MIB=$(( (REQUIRED_BYTES + 1048575) / 1048576 ))
        echo "ERROR: SWAP_MODE=hibernate requires swap >= RAM + 1 GiB (swap ${SWAP_MIB} MiB < required ${REQUIRED_MIB} MiB)." >&2
        exit 1
    fi
fi

# Snapshot mounts into MOUNTS, then release the sysroot view.
release_sysroot_view() {
    local target fstype
    MOUNTS="$(findmnt -R -n -r -o TARGET,FSTYPE,SOURCE,FSROOT,OPTIONS "$SYSROOT")"
    if findmnt -n "$CHROOT_VIEW" >/dev/null; then
        # Keep propagation enabled so slave mount namespaces also release vda2.
        while findmnt -n "$CHROOT_VIEW" >/dev/null; do umount -R "$CHROOT_VIEW"; done
    fi

    # Unmount ESP and API filesystems, so only Btrfs files get saved.
    while read -r target fstype _; do
        if [[ "$fstype" != btrfs ]] && mountpoint -q "$target"; then
            umount -R "$target"
        fi
    done <<< "$MOUNTS"
}
release_sysroot_view
tar -C "$SYSROOT" --xattrs --acls --selinux -cf "$BACKUP" .
umount -R "$SYSROOT"
# Make the kernel forget the old Btrfs, since its UUID is reused below.
btrfs device scan --forget

# Recreate SYSTEM inside LUKS with the same UUID, so fstab stays valid.
LUKS_UUID="$(luks_create "$SYSTEM_DEV")"
MAPPER="/dev/mapper/luks-$LUKS_UUID"
mkfs.btrfs -q -L SYSTEM -U "$FS_UUID" "$MAPPER"
mount "$MAPPER" "$SYSROOT"
for name in "${SUBVOLUMES[@]}"; do
    btrfs subvolume create "$SYSROOT/$name"
done
umount "$SYSROOT"

# Restore Btrfs mounts and saved files, then ESP/API mounts and sysroot view.
restore_sysroot_mounts() {
    local target fstype fsroot source options relative
    # Btrfs mounts first, then the saved files.
    while read -r target fstype _ fsroot _; do
        if [[ "$fstype" == btrfs ]]; then
            mkdir -p "$target"
            mount -o "subvol=$fsroot" "$MAPPER" "$target"
        fi
    done <<< "$MOUNTS"
    tar -C "$SYSROOT" --xattrs --xattrs-include='*' --acls --selinux -xpf "$BACKUP"

    # Then the ESP and the API filesystems (children follow with rbind).
    while read -r target fstype source _ options; do
        relative="${target#"$SYSROOT"}"
        if [[ "$fstype" == vfat ]]; then
            mkdir -p "$target"
            mount -o "$options" "$source" "$target"
        elif [[ "$relative" =~ ^/(dev|proc|sys|run|tmp)$ ]]; then
            mkdir -p "$target"
            mount --rbind "$relative" "$target"
        fi
    done <<< "$MOUNTS"
    mount --bind "$CHROOT_VIEW" "$CHROOT_VIEW"
    mount --make-private "$CHROOT_VIEW"
    mount --rbind "$SYSROOT" "$CHROOT_VIEW"
}
restore_sysroot_mounts

# Keyfile lives inside the encrypted root; create it only if a slot uses it.
if [[ "$UNLOCK_MODE" == keyfile || "$UNLOCK_MODE" == tpm2+keyfile || -n "$SWAP_DEV" ]]; then
    mkdir -p "${KEY_FILE%/*}"
    chmod 700 "${KEY_FILE%/*}"
    dd if=/dev/urandom of="$KEY_FILE" bs=64 count=1 status=none
    chmod 400 "$KEY_FILE"
fi
# Effective mode may fall back to keyfile in tpm2+keyfile mode (see below).
EFFECTIVE_UNLOCK_MODE="$UNLOCK_MODE"
if [[ "$UNLOCK_MODE" == keyfile || "$UNLOCK_MODE" == tpm2+keyfile ]]; then
    luks_add_keyfile "$SYSTEM_DEV"
fi
if [[ "$UNLOCK_MODE" == tpm2 ]]; then
    # Enroll TPM2 now while the passphrase file is still in RAM.
    systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto \
        --unlock-key-file="$PASS_FILE" "$SYSTEM_DEV"
fi
if [[ "$UNLOCK_MODE" == tpm2+keyfile ]]; then
    # Prefer TPM2 when present; otherwise keep only the keyfile slot.
    if [[ ( -e /dev/tpmrm0 || -e /dev/tpm0 ) ]] && \
       systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto \
           --unlock-key-file="$PASS_FILE" "$SYSTEM_DEV"; then
        echo "TPM2 enrolled; keyfile kept as fallback."
    else
        echo "WARNING: no usable TPM2 device; falling back to keyfile only." >&2
        EFFECTIVE_UNLOCK_MODE=keyfile
    fi
fi

# Encrypt the optional swap, keeping its UUID for fstab.
SWAP_LUKS_UUID=""
SWAP_FS_UUID=""
if [[ -n "$SWAP_DEV" ]]; then
    SWAP_FS_UUID="$(blkid -c /dev/null -s UUID -o value "$SWAP_DEV")"
    swapoff "$SWAP_DEV" 2>/dev/null || true
    SWAP_LUKS_UUID="$(luks_create "$SWAP_DEV")"
    mkswap -L SWAP -U "$SWAP_FS_UUID" "/dev/mapper/luks-$SWAP_LUKS_UUID"
    luks_add_keyfile "$SWAP_DEV"
fi

# Hand the results to %post and drop the secrets from RAM.
mkdir -p "$SYSROOT/root"
chmod 550 "$SYSROOT/root"
cat > "$SYSROOT/root/.luks-install.env" <<EOF
UNLOCK_MODE=$UNLOCK_MODE
EFFECTIVE_UNLOCK_MODE=$EFFECTIVE_UNLOCK_MODE
SWAP_MODE=$SWAP_MODE
FS_UUID=$FS_UUID
LUKS_UUID=$LUKS_UUID
SWAP_LUKS_UUID=$SWAP_LUKS_UUID
SWAP_FS_UUID=$SWAP_FS_UUID
EOF
shred -u "$PASS_FILE"
rm -f "$BACKUP"
%end

%pre-install --erroronfail --log=/tmp/fedora-indestructible-pre-install.log
# Anaconda has already mounted /mnt/sysimage and written fstab here, and
# packages have not populated the subvolumes yet.
set -euo pipefail

SYSROOT=/mnt/sysimage
FSTAB_FILE="$SYSROOT/etc/fstab"

# /var must still be the empty var subvolume so +C covers every file
# created later by the package installation.
mountpoint -q "$SYSROOT/var"
if [[ -n "$(ls -A "$SYSROOT/var")" ]]; then
    echo "ERROR: $SYSROOT/var is not empty; cannot set NOCOW safely." >&2
    exit 1
fi
chattr +C "$SYSROOT/var"
lsattr -d "$SYSROOT/var" | awk '{print $1}' | grep -q C

[[ -f "$FSTAB_FILE" ]] || { echo "ERROR: $FSTAB_FILE not found." >&2; exit 1; }
ESP_UUID="$(blkid -t LABEL=ESP -o value -s UUID)"
SYSTEM_UUID="$(blkid -t LABEL=SYSTEM -o value -s UUID)"
[[ -n "$ESP_UUID" && -n "$SYSTEM_UUID" ]]

# Preserve header comments and any swap line; rewrite the rest with the
# Indestructible options (no compression on /var).
SWAP_ENTRIES="$(awk '$1 !~ /^#/ && $3 == "swap"' "$FSTAB_FILE")"
{
    awk '/^#/ || /^$/' "$FSTAB_FILE"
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
        awk '{ printf "%-41s  %-10s  %-5s  %-66s  %s %s\n", $1, $2, $3, $4, $5, $6 }' <<< "$SWAP_ENTRIES"
    fi
} > "$FSTAB_FILE.tmp"
mv -f "$FSTAB_FILE.tmp" "$FSTAB_FILE"
# Btrfs shares compress across all mounts; remount now so all files are written with zstd:3.
mount -o remount,compress=zstd:3 "$SYSROOT"
%end

# --- accounts: root locked, wheel user with a pre-hashed password ---
# generate the hash locally, never commit plaintext:
#   mkpasswd -m yescrypt   (or: openssl passwd -6)

# root locked by default; to unlock replace with: rootpw --iscrypted <hash> [--allow-ssh]
rootpw --lock

# For this example, the encrypted password is demo; --iscrypted takes the hash only, never plaintext; optional extras: --shell=, --uid=
user --name=tester --gecos="Tester" --groups=wheel --password=$6$OHGTaSln7hq1nRnN$Qrdj8zmItHX8aKadcdYEBUN41MEUr1utBhJrCGAkp.sRVah7pAw0u7ZfWLfwcDMtzErVgWoJLOBX14gekWxNw/ --iscrypted

# Optional: paste one whole .pub line per key (cat ~/.ssh/id_ed25519.pub); repeat per user/key
# sshkey --username=REPLACE_USERNAME "REPLACE_SSH_PUBKEY"

# --- network (DHCP by default), locale, services ---
network --bootproto=dhcp --activate --hostname=example

# Static alternative: replace the DHCP line above with this one.
# network --bootproto=static --device=REPLACE_DEVICE --ip=REPLACE_IP --netmask=REPLACE_NETMASK --gateway=REPLACE_GATEWAY --nameserver=REPLACE_NAMESERVER --hostname=REPLACE_HOSTNAME --activate

# values: localectl list-locales / list-keymaps; timedatectl list-timezones (vckeymap and xlayouts must match)
lang en_US.UTF-8
keyboard --vckeymap=us --xlayouts='us'
timezone America/New_York --utc
selinux --enforcing
firewall --enabled --use-system-defaults
firstboot --disable

%packages
# Required for disk unlocking; actions plugin runs the cryptomount stub hook.
cryptsetup
tpm2-tools
libdnf5-plugin-actions
# Uncomment exactly ONE environment: workstation (GNOME) or kde plasma:
#@^workstation-product-environment
@^kde-desktop-environment
%end

# Make GRUB and the initramfs able to unlock the disk.
%post --erroronfail --log=/root/fedora-indestructible-luks-post.log
set -euo pipefail

source /root/.luks-install.env
EFFECTIVE_UNLOCK_MODE="${EFFECTIVE_UNLOCK_MODE:-$UNLOCK_MODE}"
KEY_FILE=/etc/cryptsetup-keys.d/luks.key
DRACUT_CONF=/etc/dracut.conf.d/90-luks.conf
STUB=/boot/efi/EFI/fedora/grub.cfg
INITRAMFS_FILES=(/etc/crypttab)
KERNEL_ARGS="rd.luks.uuid=luks-$LUKS_UUID"

# Root entry: how the initramfs gets the key depends on the effective mode.
case "$EFFECTIVE_UNLOCK_MODE" in
    keyfile)
        ROOT_KEY="$KEY_FILE"; ROOT_OPTIONS="luks,discard"
        INITRAMFS_FILES+=("$KEY_FILE") ;;
    passphrase)
        ROOT_KEY="none"; ROOT_OPTIONS="luks,discard" ;;
    tpm2)
        ROOT_KEY="none"; ROOT_OPTIONS="luks,discard,tpm2-device=auto" ;;
    tpm2+keyfile)
        ROOT_KEY="$KEY_FILE"; ROOT_OPTIONS="luks,discard,tpm2-device=auto"
        INITRAMFS_FILES+=("$KEY_FILE") ;;
    *) echo "ERROR: unknown UNLOCK_MODE: $EFFECTIVE_UNLOCK_MODE" >&2; exit 1 ;;
esac
echo "luks-$LUKS_UUID UUID=$LUKS_UUID $ROOT_KEY $ROOT_OPTIONS" > /etc/crypttab

# Swap entry: x-initrd.attach unlocks it in the initramfs with the keyfile.
if [[ -n "$SWAP_LUKS_UUID" ]]; then
    echo "luks-$SWAP_LUKS_UUID UUID=$SWAP_LUKS_UUID $KEY_FILE luks,discard,x-initrd.attach" >> /etc/crypttab
    INITRAMFS_FILES+=("$KEY_FILE")
    if [[ "$SWAP_MODE" == hibernate ]]; then
        KERNEL_ARGS+=" rd.luks.uuid=luks-$SWAP_LUKS_UUID resume=UUID=$SWAP_FS_UUID"
    fi
fi

# Persistent dracut settings, also used by future kernels.
{
    echo 'add_dracutmodules+=" crypt "'
    echo "install_items+=\" ${INITRAMFS_FILES[*]} \""
    if [[ "$EFFECTIVE_UNLOCK_MODE" == tpm2* ]]; then echo 'add_dracutmodules+=" tpm2-tss "'; fi
    if [[ "$SWAP_MODE" == hibernate && -n "$SWAP_LUKS_UUID" ]]; then
        echo 'add_dracutmodules+=" resume "'
    fi
} > "$DRACUT_CONF"

# Kernel command line: drop Anaconda's resume=, add ours.
sed -Ei '/^GRUB_CMDLINE_LINUX=/ s/ ?resume=[^ "]+//g' /etc/default/grub
sed -i "/^GRUB_CMDLINE_LINUX=/ s|\"\$| $KERNEL_ARGS\"|" /etc/default/grub
echo 'GRUB_ENABLE_CRYPTODISK=y' >> /etc/default/grub
if [[ -f /etc/kernel/cmdline ]]; then
    sed -Ei 's/ ?resume=[^ ]+//g' /etc/kernel/cmdline
    sed -i "s|\$| $KERNEL_ARGS|" /etc/kernel/cmdline
fi

# ESP stub: unlock the disk before reading /boot/grub2/grub.cfg.
if ! grep -q '^cryptomount' "$STUB"; then
    sed -i "1i cryptomount -u ${LUKS_UUID//-/}" "$STUB"
fi

# grub2-efi-x64 overwrites the ESP stub on update; dnf hook below reinserts cryptomount.
# Kernel-install wrapper covers manual runs outside dnf. Keep copies in sync.
cat > /usr/local/bin/fix-cryptomount-stub.sh <<'EOS'
#!/bin/bash
# Reinsert cryptomount into the ESP stub; grub2-efi-x64 overwrites it on update.
# Installed by LUKS kickstart %post, run by the dnf actions hook. Keep copies in sync.

STUB=/boot/efi/EFI/fedora/grub.cfg
[[ -f "$STUB" ]] || exit 0
grep -q '^cryptomount' "$STUB" && exit 0
# Root entry is the first UUID= line written by the LUKS %post.
LUKS_UUID="$(awk '$1 !~ /^#/ && $2 ~ /^UUID=/ {sub(/^UUID=/, "", $2); print $2; exit}' \
    /etc/crypttab 2>/dev/null || true)"
[[ -n "$LUKS_UUID" ]] || exit 0
sed -i "1i cryptomount -u ${LUKS_UUID//-/}" "$STUB"
exit 0
EOS
chmod 755 /usr/local/bin/fix-cryptomount-stub.sh
mkdir -p /etc/dnf/libdnf5-plugins/actions.d
cat > /etc/dnf/libdnf5-plugins/actions.d/cryptomount.actions <<'EOF2'
post_transaction:::enabled=host-only raise_error=0:/usr/local/bin/fix-cryptomount-stub.sh
EOF2
mkdir -p /etc/kernel/install.d
cat > /etc/kernel/install.d/90-cryptomount.install <<'EOS2'
#!/bin/sh
exec /usr/local/bin/fix-cryptomount-stub.sh
EOS2
chmod 755 /etc/kernel/install.d/90-cryptomount.install

restorecon -RF /etc/crypttab "$DRACUT_CONF" \
    /usr/local/bin/fix-cryptomount-stub.sh \
    /etc/kernel/install.d/90-cryptomount.install \
    /etc/dnf/libdnf5-plugins/actions.d/cryptomount.actions
if [[ -d /etc/cryptsetup-keys.d ]]; then
    restorecon -RF /etc/cryptsetup-keys.d
fi
dracut --force --regenerate-all
# Also rewrites the BLS entries with the new command line.
grub2-mkconfig -o /boot/grub2/grub.cfg
rm -f /root/.luks-install.env
%end

reboot
