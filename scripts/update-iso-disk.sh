#!/bin/sh
# update-iso-disk.sh -- put the newest loader on a disk that
# make-iso-disk.sh made.  Nothing is erased: the partitions, the images, the
# image chosen last and boot/loader.conf stay as they are.
# Runs on NextBSD and on Linux, as root:
#
#   update-iso-disk.sh           list the disks
#   update-iso-disk.sh disk      update the loader on the disk
#
# LOADER in the environment replaces the loader's archive (file or URL), and
# SCRIPTS the folder these two scripts come from (the same).
set -eu

LOADER=${LOADER:-https://github.com/probonopd/nextbsd-freebsd-compat/releases/download/isoboot-test/nextbsd-loader-amd64.tar.gz}
SCRIPTS=${SCRIPTS:-https://github.com/probonopd/nextbsd-freebsd-compat/releases/download/isoboot-test}
PATH=/sbin:/bin:/usr/sbin:/usr/bin:/usr/local/sbin:/usr/local/bin
export PATH

die() { echo "update-iso-disk: $*" >&2; exit 1; }
say() { echo "==> $*"; }

# disks              the whole disks
# describe DISK      a line about it
# data_type NAME     set DATA_TYPE to the file system on it
# mounted NAME       where /dev/NAME is mounted, if it is
# mount_it TYPE NAME DIRECTORY
# download URL FILE
case $(uname -s) in
NextBSD|FreeBSD)
	ESP_TYPE=msdosfs
	# UFS if the disk was made here, FAT32 if on Linux.
	data_type() {
		DATA_TYPE=$(fstyp "/dev/$1" 2>/dev/null) || DATA_TYPE=ufs
	}
	disks() {
		sysctl -n kern.disks | tr ' ' '\n' |
		    grep -vE '^cd[0-9]|boot|rpmb' | sort
	}
	describe() {
		geom disk list "$1" | awk -v d="$1" '
		    $1 == "Mediasize:" { size = $3 }
		    $1 == "descr:" { sub(/^ *descr: */, ""); descr = $0 }
		    END { gsub(/[()]/, "", size)
			printf "  %s  %s  %s\n", d, size, descr }'
	}
	mounted() {
		mount | sed -n "s,^/dev/$1 on \(.*\) ([^(]*)\$,\1,p" | head -1
	}
	download() { fetch -o "$2" "$1"; }
	;;
Linux)
	ESP_TYPE=vfat DATA_TYPE=vfat
	data_type() {
		[ "$(lsblk -dnro FSTYPE "/dev/$1")" != ufs ] ||
		    die "$DISK was made on NextBSD, and Linux can't write to its UFS; run this on NextBSD"
	}
	disks() {
		lsblk -dnro NAME,TYPE,RO |
		    awk '$2 == "disk" && $3 == 0 { print $1 }' |
		    grep -vE '^(zram|ram|loop|fd|nbd)[0-9]|boot|rpmb' | sort
	}
	describe() { echo "  $(lsblk -dno NAME,SIZE,MODEL "/dev/$1")"; }
	mounted() {
		# Spaces and the like are \040 there.
		printf '%b' "$(awk -v name="/dev/$1" '$1 == name {
		    print $2; exit }' /proc/mounts | sed 's/\\/\\0/g')"
	}
	if command -v curl >/dev/null; then
		download() { curl -fL -# -o "$2" "$1"; }
	else
		download() { wget -O "$2" "$1"; }
	fi
	;;
*)	die "this needs NextBSD or Linux" ;;
esac

if [ $# -ne 1 ]; then
	echo "usage: ${0##*/} disk" >&2
	echo "Disks:" >&2
	for d in $(disks); do
		describe "$d" >&2
	done
	exit 1
fi
DISK=${1#/dev/}
[ "$(id -u)" = 0 ] || die "run this as root"
disks | grep -qxF -- "$DISK" ||
    die "$DISK is not a whole disk; run this without arguments to list them"
case $(uname -s)$DISK in
Linux*[!0-9]) ESP=${DISK}1 DATA=${DISK}2 ;;
*) ESP=${DISK}p1 DATA=${DISK}p2 ;;
esac
OTHER="$DISK was not made by make-iso-disk.sh; nothing was changed"
[ -e "/dev/$ESP" ] && [ -e "/dev/$DATA" ] || die "$OTHER"
data_type "$DATA"

# Everything that is removed again is named from /tmp/iso-disk. on, so that
# it can't be anything else.
TMP=$(mktemp -d /tmp/iso-disk.XXXXXX)
ID=${TMP#/tmp/iso-disk.}
mkdir "$TMP/files" "$TMP/esp" "$TMP/data"
finish() {
	rc=$?
	trap - EXIT
	# Only what this mounted; what the desktop did stays.
	umount "/tmp/iso-disk.$ID/esp" 2>/dev/null || true
	umount "/tmp/iso-disk.$ID/data" 2>/dev/null || true
	rm -rf "/tmp/iso-disk.$ID/files" "/tmp/iso-disk.$ID/scripts"
	rm -f "/tmp/iso-disk.$ID/loader.tgz"
	# These fail, and nothing is lost, if one is still mounted.
	rmdir "/tmp/iso-disk.$ID/esp" "/tmp/iso-disk.$ID/data" \
	    "/tmp/iso-disk.$ID" 2>/dev/null || true
	exit $rc
}
trap finish EXIT
trap 'exit 1' INT TERM HUP

# Set MNT to where the partition $1 of type $2 is mounted, if need be on $3.
attach() {
	MNT=$(mounted "$1")
	[ -z "$MNT" ] || return 0
	# The desktop may be faster.
	if ! why=$(mount -t "$2" "$4" "/dev/$1" "$3" 2>&1); then
		sleep 2
		MNT=$(mounted "$1")
		[ -n "$MNT" ] || die "can't mount /dev/$1: $why"
		return 0
	fi
	MNT=$3
}

# Look before anything is written.
attach "$DATA" "$DATA_TYPE" "$TMP/data" -r
# The file with the choice was called isoboot.last at first.
{ [ -f "$MNT/boot/isoboot.default" ] || [ -f "$MNT/boot/isoboot.last" ]; } &&
    [ -f "$MNT/boot/lua/iso.lua" ] &&
    [ ! -e "$MNT/boot/kernel/kernel" ] &&
    [ ! -e "$MNT/boot/kernel/kernel.gz" ] || die "$OTHER"
umount "$TMP/data" 2>/dev/null || true
attach "$ESP" "$ESP_TYPE" "$TMP/esp" -r
[ -f "$MNT/EFI/BOOT/BOOTX64.EFI" ] || die "$OTHER"
umount "$TMP/esp" 2>/dev/null || true

# These scripts themselves, in their newest version, go to this folder: on the
# disk, and on the system this runs on if that has a /System/Library.
SCRIPT_DIR=/System/Library/Scripts
SCRIPT_NAMES="make-iso-disk.sh update-iso-disk.sh"

# Get them into $TMP/scripts.  The loader is what matters: without them it
# goes on.
get_scripts() {
	mkdir "$TMP/scripts"
	for s in $SCRIPT_NAMES; do
		get "$SCRIPTS/$s" "$TMP/scripts/$s" &&
		    head -1 "$TMP/scripts/$s" | grep -qx '#!/bin/sh' &&
		    sh -n "$TMP/scripts/$s" || {
			say "can't get $s from $SCRIPTS: going on without it"
			rm -f "$TMP/scripts/$s"
		}
	done
}

# put_scripts ROOT [NAME]: replace them there.  By renaming: one may be running.
put_scripts() {
	ls "$TMP/scripts/"*.sh >/dev/null 2>&1 || return 0
	say "putting these scripts into $SCRIPT_DIR on ${2:-this system}"
	for s in $SCRIPT_NAMES; do
		[ -f "$TMP/scripts/$s" ] || continue
		mkdir -p "$1$SCRIPT_DIR" 2>/dev/null &&
		    cp "$TMP/scripts/$s" "$1$SCRIPT_DIR/$s.new" 2>/dev/null &&
		    { chmod 755 "$1$SCRIPT_DIR/$s.new" 2>/dev/null || true; } &&
		    cmp "$TMP/scripts/$s" "$1$SCRIPT_DIR/$s.new" &&
		    mv -f "$1$SCRIPT_DIR/$s.new" "$1$SCRIPT_DIR/$s" || {
			rm -f "$1$SCRIPT_DIR/$s.new" 2>/dev/null || true
			say "can't write $1$SCRIPT_DIR/$s"
		}
	done
}

get() {
	case $1 in
	http://*|https://*) download "$1" "$2" ;;
	*) cp "$1" "$2" ;;
	esac
}

say "getting the loader"
get "$LOADER" "$TMP/loader.tgz"
get_scripts
tar -C "$TMP/files" -xzf "$TMP/loader.tgz"
grep -q 'isoboot\.default' "$TMP/files/boot/lua/iso.lua" 2>/dev/null &&
    [ -s "$TMP/files/boot/loader.efi" ] ||
    die "$LOADER is not a loader that starts images by itself"
# These are the disk's own.
rm -f "$TMP/files/boot/loader.conf" "$TMP/files/boot/isoboot.default" \
    "$TMP/files/boot/isoboot.last"

say "updating the loader's files on $DATA"
# A UFS that was unplugged without being ejected can only be mounted
# read-only until it was checked, and the desktop does that.
MNT=$(mounted "$DATA")
if [ -z "$MNT" ] || ! touch "$MNT/boot/lua/iso.lua" 2>/dev/null; then
	if [ -n "$MNT" ]; then
		say "$MNT is read-only: unmounting it"
		umount "$MNT" || die "can't unmount $MNT: it is in use"
	fi
	if [ "$DATA_TYPE" = ufs ]; then
		say "checking $DATA"
		fsck_ffs -p "/dev/$DATA" || fsck_ffs -y "/dev/$DATA" ||
		    die "/dev/$DATA has errors; nothing was changed"
	fi
	attach "$DATA" "$DATA_TYPE" "$TMP/data" -w
fi
TO=$MNT
touch "$TO/boot/lua/iso.lua" 2>/dev/null ||
    die "can't write to /dev/$DATA; nothing was changed"
# FAT has no links and no owners.
cp -RL "$TMP/files/boot" "$TO/"
sync
(cd "$TMP/files" && find -L boot -type f) | while read -r f; do
	cmp "$TMP/files/$f" "$TO/$f" || die "$f was not written properly"
done || exit 1
# The new loader is there: give the file with the choice its new name.
if [ -f "$TO/boot/isoboot.last" ]; then
	if [ -f "$TO/boot/isoboot.default" ]; then
		rm -f "$TO/boot/isoboot.last"
	else
		mv "$TO/boot/isoboot.last" "$TO/boot/isoboot.default" ||
		    die "can't rename /boot/isoboot.last"
	fi
fi

# Filer hides the names listed in the root's .hidden, one to a line.  Its
# folder boot/ is the loader's: add "boot" once, and leave the rest alone.
H="$TO/.hidden"
if [ ! -f "$H" ] || ! tr -d '\r' < "$H" | grep -qx boot; then
	# A last line without its newline would get "boot" on the end.
	[ ! -s "$H" ] || [ "$(tail -c 1 "$H" | wc -l | tr -d ' ')" = 1 ] ||
	    echo >> "$H"
	echo boot >> "$H"
fi
put_scripts "$TO" "$DATA"

say "updating the boot program on $ESP"
attach "$ESP" "$ESP_TYPE" "$TMP/esp" -w
# The old one stays until the new one is there.
cp "$TMP/files/boot/loader.efi" "$MNT/EFI/BOOT/BOOTX64.NEW"
sync
cmp "$TMP/files/boot/loader.efi" "$MNT/EFI/BOOT/BOOTX64.NEW"
mv -f "$MNT/EFI/BOOT/BOOTX64.NEW" "$MNT/EFI/BOOT/BOOTX64.EFI"
sync
[ ! -d /System/Library ] || put_scripts ""
say "done. The images on $DISK and the choice among them are as before."
