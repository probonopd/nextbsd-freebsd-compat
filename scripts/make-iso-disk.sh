#!/bin/sh
# make-iso-disk.sh -- a disk that starts disc images from their files: a USB
# stick, an SSD, any whole disk that isn't in use.
# Runs on NextBSD, as root:
#
#   make-iso-disk.sh                     list the disks
#   make-iso-disk.sh [-y] da0 [image]    ERASE da0 and set it up
#
# The disk gets an EFI partition with the boot loader that has isoboot
# (patches/README.md, 0031), and a UFS partition with the loader's own files
# and one image in /Local/Library/Boot/Images.  The image is a file or a URL;
# without one it is the newest gershwin-on-nextbsd dev image.  More images can
# be copied into that folder later; the loader then asks which to start and
# remembers it, until a key is held at the start.  -y doesn't ask before erasing.
#
# LOADER in the environment replaces the loader's archive (file or URL).
set -eu

LOADER=${LOADER:-https://github.com/probonopd/nextbsd-freebsd-compat/releases/download/isoboot-test/nextbsd-loader-amd64.tar.gz}
RELEASE=https://api.github.com/repos/gershwin-desktop/gershwin-desktop/releases/tags/nextbsd-dev
IMAGES=/Local/Library/Boot/Images
# Not 64: there newfs_msdos -c 1 makes the FAT two entries too short.
ESP_MB=100
# FAT32 needs 65525 clusters, which have at least 4096 bytes on some disks.
ESP_MB_4K=300
PATH=/sbin:/bin:/usr/sbin:/usr/bin
export PATH

die() { echo "make-iso-disk: $*" >&2; exit 1; }
say() { echo "==> $*"; }

# A file or URL $1 to the file $2.
get() {
	case "$1" in
	http://*|https://*) fetch -o "$2" "$1" ;;
	*) cp "$1" "$2" ;;
	esac
}

# Every GEOM provider on the disk $1: itself, its partitions, their labels.
providers() {
	sysctl -n kern.geom.conftxt | awk -v disk="$1" '
	    $1 == 0 { on = ($2 == "DISK" && $3 == disk) }
	    on { print $3 }'
}

# "device<TAB>mount point" of what is mounted from the disk $1.
mounted() {
	for p in $(providers "$1"); do
		mount | sed -n "s,^/dev/$p on \(.*\) ([^(]*)\$,/dev/$p	\1,p"
	done
}

# Unmount everything from the disk; the desktop mounts what appears.
release() {
	mounted "$DISK" | while IFS='	' read -r dev at; do
		n=0
		until umount "$at" 2>/dev/null; do
			n=$((n + 1))
			[ "$n" -lt 10 ] || die "can't unmount $at: it is in use"
			sleep 1
		done
	done
}

# Mount the partition $1 of type $2 and set MNT.  The desktop may be faster.
attach() {
	n=0
	while :; do
		MNT=$(mounted "$DISK" | sed -n "s,^/dev/$1	,,p" | head -1)
		[ -z "$MNT" ] || return 0
		mkdir -p "$TMP/$1"
		if mount -t "$2" "/dev/$1" "$TMP/$1" 2>/dev/null; then
			MNT=$TMP/$1
			return 0
		fi
		n=$((n + 1))
		[ "$n" -lt 10 ] || die "can't mount /dev/$1"
		sleep 1
	done
}

# The disks that can be written to: no CDs, no boot areas of eMMC.
disks() {
	sysctl -n kern.disks | tr ' ' '\n' | grep -vE '^cd[0-9]|boot|rpmb' | sort
}

usage() {
	echo "usage: ${0##*/} [-y] disk [image file or URL]" >&2
	echo "Disks:" >&2
	for d in $(disks); do
		describe "$d" >&2
	done
	exit 1
}

describe() {
	geom disk list "$1" | awk -v d="$1" '
	    $1 == "Mediasize:" { size = $3 }
	    $1 == "descr:" { sub(/^ *descr: */, ""); descr = $0 }
	    END { gsub(/[()]/, "", size); printf "  %s  %s  %s\n", d, size, descr }'
}

YES=
while getopts y o; do
	case $o in y) YES=1 ;; *) usage ;; esac
done
shift $((OPTIND - 1))
[ $# -ge 1 ] && [ $# -le 2 ] || usage
DISK=${1#/dev/}
IMAGE=${2:-}

# --- Before anything is changed ------------------------------------------
[ "$(id -u)" = 0 ] || die "run this as root"
[ "$(uname -s)" = NextBSD ] || [ "$(uname -s)" = FreeBSD ] ||
    die "this needs NextBSD"
disks | grep -qxF -- "$DISK" ||
    die "$DISK is not a whole disk; run this without arguments to list them"

# Never a disk in use: the running system's disc image, a partition mounted
# for the system, swap, or part of a ZFS pool.
providers "$DISK" | grep -qx nbiso &&
    die "the running system's image is on $DISK"
mounted "$DISK" | while IFS='	' read -r dev at; do
	case $at in
	/Volumes/*|/media/*|/mnt|/mnt/*) ;;
	*) die "$dev is in use, as $at" ;;
	esac
done || exit 1
for p in $(providers "$DISK"); do
	! swapinfo 2>/dev/null | grep -q "^/dev/$p " || die "$p is swap space"
	! zpool status -P 2>/dev/null | awk '{ print $1 }' |
	    grep -qxF "/dev/$p" || die "$p is part of a ZFS pool in use"
done

TMP=$(mktemp -d /tmp/iso-disk.XXXXXX)
finish() {
	rc=$?
	trap - EXIT
	for m in "$TMP"/*; do
		[ ! -d "$m" ] || umount "$m" 2>/dev/null || true
	done
	# Never through something still mounted there.
	rm -f "$TMP/loader.tgz" "$TMP/release"
	rmdir "$TMP"/* "$TMP" 2>/dev/null || true
	exit $rc
}
trap finish EXIT
trap 'exit 1' INT TERM HUP

if [ -z "$IMAGE" ]; then
	say "looking for the newest gershwin-on-nextbsd dev image"
	fetch -q -o "$TMP/release" "$RELEASE"
	IMAGE=$(tr ',' '\n' < "$TMP/release" |
	    sed -n 's/.*"browser_download_url": *"\([^"]*-x86_64\.iso\)".*/\1/p' |
	    sort | tail -1)
	[ -n "$IMAGE" ] || die "no x86_64 image in the nextbsd-dev release"
fi
NAME=${IMAGE%%\?*}
NAME=${NAME##*/}
case $NAME in
*.[iI][sS][oO]|*.[iI][mM][gG]) ;;
*) die "$IMAGE is not an .iso or .img file" ;;
esac
case $IMAGE in
http://*|https://*) SIZE=$(fetch -s "$IMAGE") ;;
*)
	[ -f "$IMAGE" ] || die "there is no file $IMAGE"
	for p in $(mounted "$DISK" | cut -f2 | tr ' ' '?'); do
		case $(realpath "$IMAGE") in
		$p/*) die "$IMAGE is on $DISK, which would be erased" ;;
		esac
	done
	SIZE=$(stat -f %z "$IMAGE")
	;;
esac
case $SIZE in ''|*[!0-9]*) die "can't get the size of $IMAGE" ;; esac
HAVE=$(diskinfo "/dev/$DISK" | awk '{ print $3 }')
[ "$(diskinfo "/dev/$DISK" | awk '{ print $2 }')" = 512 ] || ESP_MB=$ESP_MB_4K
# UFS keeps 8% free, and has its own tables.
[ "$HAVE" -gt $((SIZE / 100 * 115 + (ESP_MB + 64) * 1048576)) ] ||
    die "$DISK is too small for $IMAGE"

say "getting the loader"
get "$LOADER" "$TMP/loader.tgz"
# An older one stops at its prompt on a disk without a system.
tar -xOzf "$TMP/loader.tgz" boot/lua/iso.lua 2>/dev/null |
    grep -q '^function iso.only' ||
    die "$LOADER is not a loader that starts images by itself"

echo
describe "$DISK"
echo "  image: $IMAGE"
gpart show -p "$DISK" 2>/dev/null || echo "  (no partitions)"
echo
if [ -z "$YES" ]; then
	printf 'EVERYTHING on %s will be erased. Type "erase %s" to go on: ' \
	    "$DISK" "$DISK"
	read -r answer
	[ "$answer" = "erase $DISK" ] || die "nothing was changed"
fi

# --- From here the disk is erased ----------------------------------------
say "partitioning $DISK"
release
gpart destroy -F "$DISK" >/dev/null 2>&1 || true
gpart create -s gpt "$DISK"
gpart add -t efi -a 1m -s "${ESP_MB}m" "$DISK"
gpart add -t freebsd-ufs -a 1m "$DISK"
say "clearing what was in the new partitions"
# What was there before may be found, and mounted, in the new partitions.
sleep 2
release
for p in 1 2; do
	dd if=/dev/zero of="/dev/${DISK}p$p" bs=1m count=1 2>/dev/null
done
say "formatting ${DISK}p1 (EFI)"
newfs_msdos -F 32 -c 1 -L EFISYS "/dev/${DISK}p1" >/dev/null
say "formatting ${DISK}p2 (UFS); a large or slow disk takes a while"
newfs -U -L ISOS "/dev/${DISK}p2" >/dev/null

say "installing the loader"
attach "${DISK}p2" ufs
UFS=$MNT
tar -C "$UFS" -xzf "$TMP/loader.tgz"
# There is no system on the disk, only images, so the loader starts one of
# them.  It keeps the last choice in this file, whose size it can't change.
dd if=/dev/zero bs=512 count=1 2>/dev/null | tr '\0' '\n' \
    > "$UFS/boot/isoboot.last"
cat > "$UFS/boot/loader.conf" <<'CONF'
autoboot_delay="0"
beastie_disable="YES"
boot_splash="YES"
splash=""
CONF
attach "${DISK}p1" msdosfs
mkdir -p "$MNT/EFI/BOOT"
cp "$UFS/boot/loader.efi" "$MNT/EFI/BOOT/BOOTX64.EFI"
cmp "$UFS/boot/loader.efi" "$MNT/EFI/BOOT/BOOTX64.EFI"

say "copying the image (this takes a while)"
mkdir -p "$UFS$IMAGES"
get "$IMAGE" "$UFS$IMAGES/$NAME"
say "writing the rest to the disk; don't unplug it yet"
sync
[ "$(stat -f %z "$UFS$IMAGES/$NAME")" = "$SIZE" ] ||
    die "the image on the disk is incomplete"

release
say "checking the UFS partition"
fsck_ffs -n "/dev/${DISK}p2" >/dev/null || die "the UFS partition has errors"
say "done. Start the computer from $DISK (UEFI): the image starts by itself."
echo "    With more images in $IMAGES it asks which one, and"
echo "    remembers it.  Hold Option (Alt) or Space at the start to choose again."
