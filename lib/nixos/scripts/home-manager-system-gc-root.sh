# Usage: hm-system-gc-root <user> <current-generation> <profiles-dir>
#
# Roots a user's home-manager generations from DIRECT symlinks under
# /nix/var/nix/gcroots/per-user/<user>/, which GC follows without touching
# the user's home.
#
# home-manager's own roots (~/.local/state/home-manager/gcroots/current-home
# and the profile links) are INDIRECT: /nix/var/nix/gcroots/auto/<hash>
# points at a symlink inside the home. A GC that runs while the home is not
# mounted (encrypted home unlocked at login, or any scheduled GC while
# logged out) cannot see that symlink, calls the root "stale", deletes the
# auto root permanently, and then deletes the generation.
#
# Roots written:
#   home-manager-current   the generation being activated
#   home-manager-<N>       a mirror of every <profiles-dir>/home-manager-<N>-link
# Mirrors whose profile link is gone are removed, so pruning old generations
# (hm-auto-upgrade's --keep-generations, nix-collect-garbage -d) still frees
# their space.
user=$1
current=$2
profiles=$3

case $current in
/nix/store/*) ;;
*)
  echo "hm-system-gc-root: not a store path: $current" >&2
  exit 2
  ;;
esac

dir=/nix/var/nix/gcroots/per-user/$user
mkdir -p "$dir"

# create-then-rename: there is no moment without a root
put() {
  ln -sfn "$2" "$dir/$1.new"
  mv -T "$dir/$1.new" "$dir/$1"
}

put home-manager-current "$current"

# Without a readable profiles directory nothing is known about which
# generations still exist, so nothing may be pruned either.
[ -d "$profiles" ] || exit 0

declare -A wanted=()
for link in "$profiles"/home-manager-*-link; do
  [ -L "$link" ] || continue
  name=${link##*/}
  name=${name%-link}
  target=$(readlink "$link")
  # a profile link whose generation is already gone cannot be rooted
  [ -e "$target" ] || continue
  put "$name" "$target"
  wanted[$name]=1
done

for root in "$dir"/home-manager-*; do
  [ -L "$root" ] || continue
  name=${root##*/}
  [ "$name" = home-manager-current ] && continue
  [ -n "${wanted[$name]:-}" ] || rm -f "$root"
done
