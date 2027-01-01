# Starting ISO images from ZFS

The NextBSD loader can start an `.iso` or `.img` file that is in a ZFS pool,
as it can from FAT, exFAT and UFS. ZFS needs some preparation, **once per
pool**. This page has the commands.

`zroot` stands for the name of your pool everywhere below. `zpool list` shows
it.

- [In short](#in-short)
- [What works](#what-works)
- [Prepare the pool](#prepare-the-pool)
- [Put an ISO there](#put-an-iso-there)
- [Check it](#check-it)
- [Choose which ISO starts](#choose-which-iso-starts)
- [While a system runs from an ISO](#while-a-system-runs-from-an-iso)
- [Messages](#messages)
- [Why it is like this](#why-it-is-like-this)

## In short

1. The ISOs need **a dataset of their own, with compression off**.
2. Create it with the [three commands](#prepare-the-pool) below.
3. Copy ISOs that are already in the pool with **`dd`, not `cp`**: `cp` can
   leave them compressed.

## What works

| Pool or dataset | ISOs can be started |
| --- | --- |
| Pool on one disk | **Yes** |
| Mirror | **Yes** |
| Compressed (the NextBSD installer sets `lz4` for the whole pool) | No, but a dataset in the pool can have it off |
| Encrypted dataset | No, the loader doesn't list its ISOs |
| RAID-Z | No |
| Several disks or mirrors side by side (a stripe) | No, unless the whole ISO happens to be on one of them |
| A pool a disk was removed from (`zpool remove`) | Not ISOs from before that |

The system that is started doesn't need to know ZFS.

An image of NetBSD or OpenBSD often has to be in one piece on the disk, and on
ZFS it usually isn't. Use a FAT partition for those.

## Prepare the pool

This is for a pool you already have. To set up a whole disk just for ISOs,
`make-iso-disk.sh -f zfs` on NextBSD makes the pool as it has to be.

If `/Local/Library/Boot/Images` already has ISOs, move them out of the way
first. Otherwise the new dataset hides them:

```sh
sudo mkdir -p /Local/isos-old
```

```sh
sudo sh -c 'mv /Local/Library/Boot/Images/* /Local/isos-old/'
```

Then create the dataset, with these three commands in this order:

```sh
sudo zfs create -o canmount=off zroot/Local/Library
```

```sh
sudo zfs create -o canmount=off zroot/Local/Library/Boot
```

```sh
sudo zfs create -o compression=off -o recordsize=1M zroot/Local/Library/Boot/Images
```

What they do:

- `canmount=off`: the first two exist only for their names and are never
  mounted. The files in `/Local/Library` stay visible.
- `compression=off`: **required**.
- `recordsize=1M`: recommended. The ISO is in fewer pieces on the disk.

This expects a dataset `zroot/Local` that is mounted on `/Local`, as the
NextBSD installer makes it. `zfs list zroot/Local` shows it.

### The names matter

The loader doesn't read mount points. It finds a dataset **by its name**,
which has to be the path after the name of the pool:

| Dataset | Path in it | Found |
| --- | --- | --- |
| `zroot/Local/Library/Boot/Images` | `/nextbsd.iso` | Yes |
| `zroot/Local` | `/Library/Boot/Images/nextbsd.iso` | Yes |
| `zroot/isos` with `mountpoint=/Local/Library/Boot/Images` | `/nextbsd.iso` | **No** |

The same goes for the other folders the loader looks in:
`/System/Library/Boot/Images`, `/isos` and `/boot/isos`. The system's own
dataset (`zroot/ROOT/...`) is searched too, but is usually compressed.

## Put an ISO there

A download straight into the folder is fine.

Copy an ISO that is **already in the same pool** with `dd`:

```sh
sudo dd if=/Local/isos-old/nextbsd.iso of=/Local/Library/Boot/Images/nextbsd.iso bs=1m
```

> **Not `cp` or `cat`.** Within a pool they can let the new file share the old
> one's blocks ("block cloning"), and these stay compressed even in a dataset
> with `compression=off`.

Delete the old copy only when the new one starts.

Changing `compression` has no effect on files that are there already: they
have to be written again, with `dd`.

## Check it

The dataset, which should say `off`, `1M`, `off` and `yes`:

```sh
zfs get compression,recordsize,encryption,mounted zroot/Local/Library/Boot/Images
```

The file. Both sizes in megabytes should be the same, give or take 2:

```sh
ls -l /Local/Library/Boot/Images | awk 'NR > 1 { print int($5 / 1048576), $NF }'
```

```sh
sync; sleep 10; du -m /Local/Library/Boot/Images/*
```

If `du` shows clearly less, the file is compressed: write it again with `dd`.

The loader has the last word. At its prompt, `isoboot` lists the ISOs it
finds, and `isoboot nextbsd.iso` starts one or says why it can't.

## Choose which ISO starts

This is **the same as on every other file system**: the file
`/boot/isoboot.default` has the path of the ISO. It decides what starts on a disk
that has ISOs and no system of its own; otherwise the installed system starts.

- It is exactly **512 bytes** long.
- The first line is the path, without a disk, pool or dataset. It is the path
  as it is when everything is mounted:
  `/Local/Library/Boot/Images/nextbsd.iso`.
- The rest is line breaks. Only line breaks means that nothing is chosen.

To write it:

```sh
{ echo "/Local/Library/Boot/Images/nextbsd.iso"; yes ''; } | head -c 512 | sudo tee /boot/isoboot.default > /dev/null
```

The `/boot` that counts is the one of the disk the loader starts from:

| File system of that `/boot` | The loader reads the choice | The loader saves a choice made in the picker |
| --- | --- | --- |
| FAT, UFS | Yes | Yes |
| ZFS, exFAT | Yes | **No** |

On ZFS the running system has to write the file. The loader can't change it in
place: ZFS keeps a checksum of every block elsewhere, which would no longer
match.

## While a system runs from an ISO

The started system reads the ISO straight from the disk, past ZFS. It is safe
to import the pool there and to use it, but **don't delete, move or overwrite
the ISO the system runs from**: ZFS would give its place to other files.

A snapshot keeps that place reserved, even if the ISO is deleted:

```sh
sudo zfs snapshot zroot/Local/Library/Boot/Images@isos
```

Deleted ISOs take up room until the snapshot is gone:

```sh
sudo zfs destroy zroot/Local/Library/Boot/Images@isos
```

## Messages

| `isoboot` says it can't be started from where it is, as ... | What to do |
| --- | --- |
| `it is stored compressed` | Write it again with `dd`, into a dataset with `compression=off` |
| `it is encrypted` | Put it into a dataset that isn't encrypted |
| `its pool isn't on one disk or a mirror` | Use another pool or a FAT, exFAT or UFS partition |
| `its pool was too full for it` | Make room in the pool, then write it again with `dd` |

If an ISO isn't listed at all, see [the names](#the-names-matter), and whether
its dataset is encrypted.

## Why it is like this

When the ISO's own kernel starts, the loader is gone, and that kernel can't
read the pool. So the loader gives it a list of where on the disk the pieces of
the ISO are. This needs the bytes of the ISO on the disk as they are,
all of them on the same disk. In compressed or encrypted blocks they aren't,
and RAID-Z spreads them over several disks. In a mirror every disk has all of
them.

Nothing is unpacked or loaded into memory, and the loader writes nothing to
the pool.

## What was tested

In QEMU, on amd64: NextBSD, FreeBSD and Devuan live images from a pool on one
disk, and NextBSD from a mirror, all to the desktop; pools that are plugged in
and out while the picker is open; compressed and encrypted ones, which are
refused or not listed; and the commands on this page for making the dataset,
copying and choosing. Not tested: real hardware, a stripe, RAID-Z, a
pool that is too full, a removed disk, and deleting an ISO that has a
snapshot.
