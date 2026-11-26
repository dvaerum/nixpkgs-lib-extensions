# Provision a user's standalone home-manager profile on login.
#
# Invoked by the `home-manager-bootstrap` systemd *user* service. Binaries
# (home-manager, coreutils) are provided on PATH via the wrapper's
# runtimeInputs; the wrapper (writeShellApplication) also provides the
# shebang and `set -euo pipefail`. Parameters are passed as CLI arguments:
#
#   --flake-ref <ref>          flake reference to build from
#   --hostname <name>          this host's name
#   --reactivate <mode>        when to re-activate on a later login, one of:
#                                never             (default) presence of
#                                                   the stamp alone is enough
#                                                   to skip -- "first login"
#                                                   means once ever
#                                on-target-change   re-activate when the
#                                                   resolved flake-ref/attr
#                                                   differs from the last
#                                                   recorded activation
#                                every-login         re-activate unconditionally
#   --user-attrs <user>=<attr>...  users to bootstrap and the flake
#                             attribute each activates (must come LAST)
#
# Runs in the background (oneshot service) so it never hard-blocks the login.

usage() {
  echo "usage: home-manager-bootstrap --flake-ref <ref> --hostname <name> [--reactivate never|on-target-change|every-login] --user-attrs <user>=<attr>..." >&2
}

# a missing VALUE after an option is a usage error (exit 64), not a
# nounset crash on "$2"
require_value() {
  echo "home-manager-bootstrap: $1 requires a value" >&2
  usage
  exit 64
}

flake_ref=""
hostname=""
reactivate_mode=never
user_attrs=()

while [ $# -gt 0 ]; do
  case "$1" in
    --flake-ref)
      [ $# -ge 2 ] || require_value --flake-ref
      flake_ref="$2"
      shift 2
      ;;
    --hostname)
      [ $# -ge 2 ] || require_value --hostname
      hostname="$2"
      shift 2
      ;;
    --reactivate)
      [ $# -ge 2 ] || require_value --reactivate
      case "$2" in
        never | on-target-change | every-login) reactivate_mode="$2" ;;
        *)
          echo "home-manager-bootstrap: --reactivate must be one of: never, on-target-change, every-login" >&2
          usage
          exit 64
          ;;
      esac
      shift 2
      ;;
    --user-attrs)
      shift
      user_attrs=("$@")
      break
      ;;
    *)
      echo "home-manager-bootstrap: unknown argument: $1" >&2
      usage
      exit 64
      ;;
  esac
done

if [ -z "${flake_ref}" ] || [ -z "${hostname}" ]; then
  echo "home-manager-bootstrap: --flake-ref and --hostname are required" >&2
  usage
  exit 64
fi

# Only act for users that have a resolved home configuration. Each entry
# is `<user>=<attr>`: the flake attribute to switch to, resolved at BUILD
# time by homeManagerBootstrapModule (see its `attrFor`) rather than
# reconstructed here -- this script cannot see the target flake's outputs,
# so a name guessed here would fail at login on one machine, invisibly.
attr=""
for pair in "${user_attrs[@]}"; do
  if [ "${pair%%=*}" = "${USER}" ]; then
    attr="${pair#*=}"
    break
  fi
done
if [ -z "${attr}" ]; then
  exit 0
fi

# "First login" means ONCE EVER for this user by default (--reactivate
# never) -- presence of the stamp is enough to skip, regardless of what
# it contains. Deliberately NOT a content comparison by default:
# `inputs.self` (the usual default flakeRef) gets a brand-new store path
# on every `nixos-rebuild switch`, even for a change with nothing to do
# with home.nix, so comparing stamp content made an ordinary rebuild
# indistinguishable from "this user needs re-provisioning" -- silently
# reverting anything switched to by hand since. The stamp still RECORDS
# the activation parameters (flake-ref#attr) regardless, both for
# operator visibility and for --reactivate on-target-change, which opts
# back into comparing them for whoever wants that as a standing policy
# -- note it reacts to ANY change in the resolved string, not
# specifically a deliberate migration; a routine rebuild looks the same
# to it as a real one would.
stamp="${XDG_STATE_HOME:-${HOME}/.local/state}/home-manager-bootstrap.stamp"
stamp_params="${flake_ref}#${attr}"
if [ -e "${stamp}" ]; then
  case "${reactivate_mode}" in
    never) exit 0 ;;
    on-target-change)
      [ "$(cat "${stamp}")" = "${stamp_params}" ] && exit 0
      ;;
    every-login) : ;; # fall through, always re-activates
  esac
fi

# A fixed backup suffix can itself collide on a second backup and abort
# activation, so give each run a unique one (date is on PATH via the
# wrapper's coreutils runtimeInput).
home-manager switch \
  --flake "${flake_ref}#${attr}" \
  -b "hm-backup-$(date +%Y%m%dT%H%M%S)"

mkdir -p "$(dirname "${stamp}")"
printf '%s' "${stamp_params}" > "${stamp}"
