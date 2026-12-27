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
