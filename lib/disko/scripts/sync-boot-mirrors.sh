# Usage: sync-boot-mirrors <primary-boot-dir> <mirror-boot-dir>...
#
# Makes every mirror an exact copy of the primary boot partition, after the
# bootloader installer has written to the primary. systemd-boot installs to
# one ESP only; the copy is what lets the machine boot from any surviving
# disk.
primary=$1
shift

for mirror in "$@"; do
  # A mirror whose disk is gone is not mounted (nofail). Skipping it must not
  # fail the rebuild -- it would then fail exactly when a disk has died, the
  # moment it has to work. Any other failure below is NOT swallowed: a stale
  # copy that looks current is worse than a failed rebuild.
  if ! mountpoint -q "$mirror"; then
    echo "sync-boot-mirrors: $mirror is not mounted (its disk missing?); not updated" >&2
    continue
  fi
  # --checksum: FAT timestamps are 2 s granular, so mtime comparison can call a
  # changed file unchanged. --delete drops entries of removed generations.
  # The random seed is rewritten on whichever ESP booted; copying it would
  # leave two disks holding the same seed, so each ESP keeps its own.
  rsync --recursive --checksum --delete --exclude=/loader/random-seed "$primary"/ "$mirror"/
done

sync
