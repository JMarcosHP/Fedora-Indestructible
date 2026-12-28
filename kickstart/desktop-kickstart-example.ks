# Fedora Indestructible - Desktop kickstart
#
# Covers: UEFI partitioning (ESP + SYSTEM + 6 subvolumes), packages,
# user/network/locale, optional hibernation, and %pre-install /var NOCOW + fstab tuning.
#
# Before booting: replace every REPLACE_* marker in this file.
# Example VM disk; the real templates require a /dev/disk/by-id/... path.
#
# WARNING: This template ERASES the whole disk.
#
# Validate syntax first: ksvalidator desktop-kickstart-example.ks

graphical

# --- Storage Configuration ---

# Example: REPLACE_DISK=/dev/disk/by-id/wwn-0x43656rf4762367e6
ignoredisk --only-use=/dev/disk/by-id/virtio-fedora-disk
zerombr
clearpart --all --initlabel --disklabel=gpt --drives=/dev/disk/by-id/virtio-fedora-disk
bootloader --location=mbr --boot-drive=/dev/disk/by-id/virtio-fedora-disk
part /boot/efi --fstype=efi --label=ESP --size=1024 --ondisk=/dev/disk/by-id/virtio-fedora-disk --fsoptions="umask=0077,shortname=winnt"

# Disk swap is optional. To add it, uncomment the next line.
# For hibernation, uncomment SWAP_MODE in %pre.
# Size in MiB (RAM + 1 GiB or more to hibernate); SYSTEM gets the rest.
# part swap --fstype=swap --label=SWAP --size=REPLACE_SWAP_SIZE --ondisk=/dev/disk/by-id/virtio-fedora-disk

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

# Uncomment ONLY if the "part swap" line is uncommented and you want
# hibernation (requires Secure Boot disabled).
# SWAP_MODE=hibernate

SWAP_MODE="${SWAP_MODE:-plain}"
if [[ ! "$SWAP_MODE" =~ ^(plain|hibernate)$ ]]; then
    echo "ERROR: invalid SWAP_MODE (use plain or hibernate)." >&2
    exit 1
fi

# Private directory in RAM, shared with the %pre-install script.
umask 077
STATE_DIR=/run/fedora-indestructible
mkdir -p "$STATE_DIR"
printf 'SWAP_MODE=%s\n' "$SWAP_MODE" > "$STATE_DIR/settings"
%end

%pre-install --erroronfail --log=/tmp/fedora-indestructible-pre-install.log
# Anaconda has already mounted /mnt/sysimage and written fstab here, and
# packages have not populated the subvolumes yet.
set -euo pipefail

SYSROOT=/mnt/sysimage
FSTAB_FILE="$SYSROOT/etc/fstab"
STATE_DIR=/run/fedora-indestructible
source "$STATE_DIR/settings"

# Locate the optional swap partition on the target disk.
SYSTEM_DEV="$(findmnt -n -v -o SOURCE "$SYSROOT")"
DISK="/dev/$(lsblk -n -d -o PKNAME "$SYSTEM_DEV")"
SWAP_DEV="$(lsblk -n -l -p -o NAME,FSTYPE "$DISK" | awk '$2 == "swap" {print $1}')"
SWAP_FS_UUID=""

# Hibernation needs swap >= RAM + 1 GiB.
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
    SWAP_FS_UUID="$(blkid -c /dev/null -s UUID -o value "$SWAP_DEV")"
fi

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
        awk '{ printf "%-41s  %-10s  %-5s  %-66s  %s %s\n", $1, $2, $3, $4, $5, $6 }' <<< "$SWAP_ENTRIES"
    fi
} > "$FSTAB_FILE.tmp"
mv -f "$FSTAB_FILE.tmp" "$FSTAB_FILE"
# Btrfs shares compress across all mounts; remount now so all files are written with zstd:3.
mount -o remount,compress=zstd:3 "$SYSROOT"

# Hand the swap decision to %post.
mkdir -p "$SYSROOT/root"
chmod 550 "$SYSROOT/root"
cat > "$SYSROOT/root/.desktop-install.env" <<EOF
SWAP_MODE=$SWAP_MODE
SWAP_FS_UUID=$SWAP_FS_UUID
EOF
chmod 600 "$SYSROOT/root/.desktop-install.env"
%end

# --- accounts: root locked, wheel user with a pre-hashed password ---
# generate the hash locally, never commit plaintext:
#   mkpasswd -m yescrypt   (or: openssl passwd -6)

# root locked by default; to unlock replace with: rootpw --iscrypted <hash> [--allow-ssh]
rootpw --lock

# For this example, the encrypted password is demo; --iscrypted takes the hash only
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
# Uncomment exactly ONE environment: workstation (GNOME) or kde plasma:
#@^workstation-product-environment
@^kde-desktop-environment
%end

%post --erroronfail --log=/root/fedora-indestructible-post.log
set -euo pipefail

source /root/.desktop-install.env
RESUME_ARGS=""

if [[ "$SWAP_MODE" == hibernate && -n "$SWAP_FS_UUID" ]]; then
    RESUME_ARGS="resume=UUID=$SWAP_FS_UUID"
fi

# Kernel command line: drop Anaconda's resume=, add ours only for hibernation.
sed -Ei '/^GRUB_CMDLINE_LINUX=/ s/ ?resume=[^ "]+//g' /etc/default/grub
if [[ -n "$RESUME_ARGS" ]]; then
    sed -i "/^GRUB_CMDLINE_LINUX=/ s|\"\$| $RESUME_ARGS\"|" /etc/default/grub
fi
if [[ -f /etc/kernel/cmdline ]]; then
    sed -Ei 's/ ?resume=[^ ]+//g' /etc/kernel/cmdline
    if [[ -n "$RESUME_ARGS" ]]; then
        sed -i "s|\$| $RESUME_ARGS|" /etc/kernel/cmdline
    fi
fi

dracut --force --regenerate-all
# Also rewrites the BLS entries with the new command line.
grub2-mkconfig -o /boot/grub2/grub.cfg
rm -f /root/.desktop-install.env
%end

reboot
