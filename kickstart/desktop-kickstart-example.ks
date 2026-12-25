# Fedora Indestructible - Desktop kickstart
#
# Covers: UEFI partitioning (ESP + SYSTEM + 6 subvolumes), packages,
# user/network/locale, and %pre-install /var NOCOW + fstab tuning.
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

# Optional swap: uncomment and set REPLACE_SWAP_SIZE in MiB (at least RAM size to hibernate); SYSTEM grows into the rest:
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

reboot
