# Sandboxed behaviour test for scripts/nixos-upgrade-policy.sh and
# scripts/nixos-upgrade-status.sh, run by `nix flake check`. Stub
# `loginctl`/`systemctl`/`systemd-run`/`wall`/`shutdown` binaries record
# their invocations, so every branch of the reboot policy -- including
# the forced one -- is exercised without a VM, a guest, or an actual
# reboot. Same arrangement as checks/auto-upgrade/script.nix.
{ pkgs }:
let
  # Sessions come from $SESSIONS as "id:class:state:name:uid" words, so a
  # test can describe exactly who is logged in.
  stub-systemd = pkgs.runCommand "stub-systemd" { } ''
    mkdir -p $out/bin

    cat > $out/bin/loginctl <<'EOF'
    #!/bin/sh
    case "$1" in
      list-sessions)
        for s in ''${SESSIONS:-}; do echo "''${s%%:*}"; done
        ;;
      show-session)
        for s in ''${SESSIONS:-}; do
          id=$(echo "$s" | cut -d: -f1)
          [ "$id" = "$2" ] || continue
          echo "Class=$(echo "$s" | cut -d: -f2)"
          echo "State=$(echo "$s" | cut -d: -f3)"
          echo "Name=$(echo "$s" | cut -d: -f4)"
          echo "User=$(echo "$s" | cut -d: -f5)"
        done
        ;;
    esac
    EOF

    cat > $out/bin/systemctl <<'EOF'
    #!/bin/sh
    case "$*" in
      *--property=LoadState*)                 echo "''${UPGRADE_LOADSTATE:-loaded}" ;;
      *--property=Result*)                    echo "''${UPGRADE_RESULT:-success}" ;;
      *--property=ExecMainExitTimestampMonotonic*) echo "''${UPGRADE_STAMP:-0}" ;;
      *is-active*nixos-upgrade-policy-wake*)  exit "''${WAKE_ACTIVE:-1}" ;;
      *) echo "systemctl $*" >> "$RECORD" ;;
    esac
    EOF

    for b in systemd-run wall shutdown notify-send; do
      cat > $out/bin/$b <<EOF
    #!/bin/sh
    echo "$b \$*" >> "\$RECORD"
    EOF
    done

    chmod +x $out/bin/*
  '';

  scripts = import ../../lib/nixos/internal/system-auto-upgrade-script.nix {
    inherit pkgs;
    systemdPackage = stub-systemd;
    utilLinuxPackage = stub-systemd;
    extraInputs = [ stub-systemd ];
  };
  # The same wrappers with NO stubs: the packages production uses.
  realScripts = import ../../lib/nixos/internal/system-auto-upgrade-script.nix { inherit pkgs; };
in
pkgs.runCommand "nixos-upgrade-policy-script-test" { } ''
  set -x
  export RECORD=$TMPDIR/record
  policy=${scripts.policy}/bin/nixos-upgrade-policy
  status=${scripts.status}/bin/nixos-upgrade-status

  # Two fake system trees. `gen1` is what we booted, `gen2` what
  # nixos-upgrade staged; pointing the flags at one or the other is how
  # each branch below is selected.
  mkdir -p $TMPDIR/gen1/bin $TMPDIR/gen2/bin $TMPDIR/store
  for g in gen1 gen2; do
    for c in kernel initrd kernel-modules; do
      echo "$g-$c" > $TMPDIR/store/$g-$c
      ln -s $TMPDIR/store/$g-$c $TMPDIR/$g/$c
    done
    cat > $TMPDIR/$g/bin/switch-to-configuration <<EOF
  #!/bin/sh
  echo "switch-to-configuration($g) \$*" >> "\$RECORD"
  EOF
    chmod +x $TMPDIR/$g/bin/switch-to-configuration
  done
  # a same-kernel generation: only kernel-modules moved (the nvidia/ZFS
  # case that makes kernel-modules the noisy trigger)
  mkdir -p $TMPDIR/gen3/bin
  ln -s $TMPDIR/store/gen1-kernel  $TMPDIR/gen3/kernel
  ln -s $TMPDIR/store/gen1-initrd  $TMPDIR/gen3/initrd
  echo gen3-mods > $TMPDIR/store/gen3-kernel-modules
  ln -s $TMPDIR/store/gen3-kernel-modules $TMPDIR/gen3/kernel-modules
  cat > $TMPDIR/gen3/bin/switch-to-configuration <<'EOF'
  #!/bin/sh
  echo "switch-to-configuration(gen3) $*" >> "$RECORD"
  EOF
  chmod +x $TMPDIR/gen3/bin/switch-to-configuration

  rt=$TMPDIR/run
  state=$TMPDIR/state/last-run
  base=(--runtime-dir "$rt" --state-file "$state" --shutdown-scheduled "$TMPDIR/no-shutdown")

  reset() { : > "$RECORD"; }

  # ── argument handling ──
  rc=0; "$policy" --bogus || rc=$?
  [ "$rc" -eq 64 ]
  rc=0; msg=$("$policy" --profile 2>&1) || rc=$?
  [ "$rc" -eq 64 ]
  echo "$msg" | grep -q "usage:"

  # ── booted == staged, but not yet activated -> adopt it ──
  reset
  SESSIONS="" "$policy" "''${base[@]}" \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen1
  ! grep -q "switch-to-configuration" "$RECORD"
  # current points at an OLDER generation than the profile: activate
  reset
  ln -sfn $TMPDIR/gen1 $TMPDIR/current
  SESSIONS="" "$policy" "''${base[@]}" \
    --booted-system $TMPDIR/gen2 --current-system $TMPDIR/current --profile $TMPDIR/gen2
  grep -q "switch-to-configuration(gen2) switch" "$RECORD"
  ! grep -q "reboot" "$RECORD"

  # ... and a second consecutive poll must NOT re-activate
  reset
  ln -sfn $TMPDIR/gen2 $TMPDIR/current
  SESSIONS="" "$policy" "''${base[@]}" \
    --booted-system $TMPDIR/gen2 --current-system $TMPDIR/current --profile $TMPDIR/gen2
  [ ! -s "$RECORD" ]

  # ── --no-activate: stage only, never `switch` the running system ──
  # same shape as the "activate" case above, but nothing may be switched
  # and nothing rebooted: the staged generation just waits for the next boot
  reset
  ln -sfn $TMPDIR/gen1 $TMPDIR/current
  SESSIONS="" "$policy" "''${base[@]}" --no-activate \
    --booted-system $TMPDIR/gen2 --current-system $TMPDIR/current --profile $TMPDIR/gen2
  [ ! -s "$RECORD" ]
  # booted == staged here, so nothing is waiting for the next boot
  [ ! -e "$rt/staged" ]
  rm -rf "$rt"
  # a kernel-modules-only change that the triggers ignore is "no reboot
  # needed" -- exactly the branch that normally activates -- so it must
  # stay staged too
  reset
  SESSIONS="" "$policy" "''${base[@]}" --no-activate --reboot-triggers kernel,initrd \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen3
  ! grep -q "switch-to-configuration" "$RECORD"
  # a config-only update is announced as staged for the next boot, in a
  # marker that is information only: no reboot is pending and nothing reboots
  grep -q "^generation=$TMPDIR/gen3$" "$rt/staged"
  grep -q "^since=" "$rt/staged"
  [ ! -e "$rt/pending" ]
  ! grep -q "reboot\|shutdown" "$RECORD"
  # ... while an update that DOES need a reboot is still reported as pending
  reset
  rm -rf "$rt"
  SESSIONS="" "$policy" "''${base[@]}" --no-activate \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  ! grep -q "switch-to-configuration" "$RECORD"
  [ -e "$rt/pending" ]
  rm -rf "$rt"

  # the marker is keyed to "staged but not booted": it goes away once the
  # staged generation is the booted one, and the DEFAULT mode (which
  # activates) never writes it
  reset
  mkdir -p "$rt"; printf 'since=1\ngeneration=old\n' > "$rt/staged"
  SESSIONS="" "$policy" "''${base[@]}" --no-activate \
    --booted-system $TMPDIR/gen2 --current-system $TMPDIR/gen2 --profile $TMPDIR/gen2
  [ ! -e "$rt/staged" ]
  reset
  rm -rf "$rt"
  ln -sfn $TMPDIR/gen1 $TMPDIR/current
  SESSIONS="" "$policy" "''${base[@]}" \
    --booted-system $TMPDIR/gen2 --current-system $TMPDIR/current --profile $TMPDIR/gen2
  [ ! -e "$rt/staged" ]
  rm -rf "$rt"

  # the marker's "since" belongs to ONE staged generation: a newer
  # generation must not inherit an older one's age...
  stage_flags=(--no-activate --reboot-triggers kernel,initrd
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen3)
  reset
  mkdir -p "$rt"; printf 'since=1\ngeneration=%s\n' "$TMPDIR/gen2" > "$rt/staged"
  SESSIONS="" "$policy" "''${base[@]}" --now 5000 "''${stage_flags[@]}"
  grep -q "^since=5000$" "$rt/staged"
  grep -q "^generation=$TMPDIR/gen3$" "$rt/staged"
  # ...while polling the SAME generation again keeps its original age
  printf 'since=1\ngeneration=%s\n' "$TMPDIR/gen3" > "$rt/staged"
  SESSIONS="" "$policy" "''${base[@]}" --now 9000 "''${stage_flags[@]}"
  grep -q "^since=1$" "$rt/staged"
  # a marker with no generation line (hand-edited, or from before the field
  # existed) cannot vouch for its age: it starts a new clock, never an
  # empty or inherited one
  printf 'since=1\n' > "$rt/staged"
  SESSIONS="" "$policy" "''${base[@]}" --now 7000 "''${stage_flags[@]}"
  grep -q "^since=7000$" "$rt/staged"
  # a matching generation with an empty since also falls back to now
  printf 'since=\ngeneration=%s\n' "$TMPDIR/gen3" > "$rt/staged"
  SESSIONS="" "$policy" "''${base[@]}" --now 8000 "''${stage_flags[@]}"
  grep -q "^since=8000$" "$rt/staged"
  # --dry-run guards destructive actions only; the marker is bookkeeping
  # (like `pending`), so a dry run still reports a staged update
  rm -rf "$rt"
  SESSIONS="" "$policy" "''${base[@]}" --dry-run --now 5000 "''${stage_flags[@]}"
  grep -q "^since=5000$" "$rt/staged"
  rm -rf "$rt"

  # ── rebootTriggers actually selects what is compared ──
  # gen3 differs from gen1 ONLY in kernel-modules
  reset
  SESSIONS="" "$policy" "''${base[@]}" --reboot-triggers kernel,initrd \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen3
  grep -q "switch-to-configuration(gen3) switch" "$RECORD"   # not pending -> adopted
  [ ! -e "$rt/pending" ]

  reset
  res=$(SESSIONS="" "$policy" "''${base[@]}" --reboot-window 23:00-23:01 --now 0 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen3 2>&1)
  echo "$res" | grep -q "reboot needed (changed: kernel-modules)"
  ! grep -q "switch-to-configuration" "$RECORD"
  rm -f "$rt/pending"

  # ── reboot needed, nobody here, no window -> reboot ──
  reset
  SESSIONS="" "$policy" "''${base[@]}" \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "shutdown -r +1" "$RECORD"
  ! grep -q "switch-to-configuration" "$RECORD"
  rm -f "$rt/pending"

  # ── ... outside the window -> wait ──
  reset
  # --now 0 is 00:00 UTC; the sandbox has no TZ, so this is stable
  SESSIONS="" "$policy" "''${base[@]}" --reboot-window 04:00-06:00 --now 0 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  ! grep -q "reboot" "$RECORD"
  grep -q "since=0" "$rt/pending"
  # ... and inside it, the same call reboots
  reset
  SESSIONS="" "$policy" "''${base[@]}" --reboot-window 04:00-06:00 --now 18000 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "shutdown -r +1" "$RECORD"
  rm -f "$rt/pending"

  # ── who counts as logged in ──
  # a LINGERING user's manager session alone must not block
  reset
  SESSIONS="c1:manager:active:dennis:1000" "$policy" "''${base[@]}" \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "shutdown -r +1" "$RECORD"
  rm -f "$rt/pending"

  # neither does a background session -- which is what our OWN
  # systemd-run --machine creates, so notifying must not make the
  # machine believe someone showed up
  reset
  SESSIONS="c1:background:active:dennis:1000" "$policy" "''${base[@]}" \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "shutdown -r +1" "$RECORD"
  rm -f "$rt/pending"

  # nor a session on its way out
  reset
  SESSIONS="c1:user:closing:dennis:1000" "$policy" "''${base[@]}" \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "shutdown -r +1" "$RECORD"
  rm -f "$rt/pending"

  # ... but a real login alongside that same lingering manager DOES
  reset
  SESSIONS="c1:manager:active:dennis:1000 5:user:active:dennis:1000" \
    "$policy" "''${base[@]}" --now 100 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  ! grep -q "reboot" "$RECORD"
  grep -q "wall " "$RECORD"          # no bus in the sandbox -> wall
  grep -q "changed=kernel,initrd,kernel-modules" "$rt/pending"

  # ── notification cadence ──
  # a second run inside notifyIntervalSec is silent
  reset
  SESSIONS="5:user:active:dennis:1000" "$policy" "''${base[@]}" --now 200 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  [ ! -s "$RECORD" ]
  # ... and after it, it nags again
  reset
  SESSIONS="5:user:active:dennis:1000" "$policy" "''${base[@]}" --now 90000 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "wall " "$RECORD"

  # ── desktop delivery when the user's bus is reachable ──
  mkdir -p $TMPDIR/user/1000
  touch $TMPDIR/user/1000/bus
  rm -f "$rt/pending"
  reset
  SESSIONS="5:user:active:dennis:1000" "$policy" "''${base[@]}" --desktop-notify --now 300 \
    --user-runtime-dir $TMPDIR/user \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q -- "--machine=dennis@.host" "$RECORD"
  # notify-send must go over as an ABSOLUTE path: systemd-run resolves the
  # command in the TARGET manager's PATH, where this unit's runtimeInputs
  # do not exist. A bare name fails with 203/EXEC after systemd-run has
  # already reported success.
  grep -qE "/bin/notify-send" "$RECORD"
  # ... and --wait, so that 203/EXEC is something we can actually see
  grep -q -- "--wait" "$RECORD"
  ! grep -q "wall " "$RECORD"

  # ... and with no bus for that uid, the same call falls back to wall
  rm -f "$rt/pending"
  reset
  SESSIONS="5:user:active:dennis:1000" "$policy" "''${base[@]}" --desktop-notify --now 400 \
    --user-runtime-dir $TMPDIR/empty-user \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "wall " "$RECORD"
  rm -f "$rt/pending"

  # ── consent: a user can waive their own block ──────────────────────
  # Logging out is otherwise the ONLY way to say "go ahead", which is a
  # silly thing to have to do to a machine you are using.
  waive() { mkdir -p "$TMPDIR/user/$2"; echo "until=$1" > "$TMPDIR/user/$2/nixos-allow-reboot"; }
  unwaive() { rm -f "$TMPDIR/user/$2/nixos-allow-reboot" 2>/dev/null || true; }
  wbase=(--runtime-dir "$rt" --state-file "$state" --shutdown-scheduled "$TMPDIR/no-shutdown"
         --user-runtime-dir "$TMPDIR/user" --system-allow-file "$TMPDIR/no-sys-allow")

  rm -f "$rt/pending"; reset
  waive 9999999999 1000
  SESSIONS="5:user:active:dennis:1000" "$policy" "''${wbase[@]}" --now 1000 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "shutdown -r +1" "$RECORD"

  # ... and it bypasses the reboot window: everyone present has said yes,
  # so there is nobody left for the window to protect
  rm -f "$rt/pending"; reset
  SESSIONS="5:user:active:dennis:1000" "$policy" "''${wbase[@]}" --now 1000 \
    --reboot-window 04:00-04:01 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "shutdown -r +1" "$RECORD"

  # an EXPIRED waiver is no waiver -- this is the whole point of the
  # timestamp, so consent from this morning cannot fire this afternoon
  rm -f "$rt/pending"; reset
  waive 500 1000
  SESSIONS="5:user:active:dennis:1000" "$policy" "''${wbase[@]}" --now 1000 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  ! grep -q "shutdown -r +1" "$RECORD"

  # `until=session` never expires
  rm -f "$rt/pending"; reset
  waive session 1000
  SESSIONS="5:user:active:dennis:1000" "$policy" "''${wbase[@]}" --now 99999999 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "shutdown -r +1" "$RECORD"

  # consent is PER USER: one of two waiving is not enough
  rm -f "$rt/pending"; reset
  waive session 1000; unwaive x 1001
  SESSIONS="5:user:active:dennis:1000 6:user:active:per:1001" "$policy" "''${wbase[@]}" --now 1000 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  ! grep -q "shutdown -r +1" "$RECORD"
  # ... and when the second one waives too, it goes
  rm -f "$rt/pending"; reset
  waive session 1001
  SESSIONS="5:user:active:dennis:1000 6:user:active:per:1001" "$policy" "''${wbase[@]}" --now 1000 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "shutdown -r +1" "$RECORD"
  unwaive x 1000; unwaive x 1001

  # a waiver with NOTHING pending must not invent a reboot
  rm -f "$rt/pending"; reset
  waive session 1000
  SESSIONS="5:user:active:dennis:1000" "$policy" "''${wbase[@]}" --now 1000 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen1
  ! grep -q "shutdown -r +1" "$RECORD"
  unwaive x 1000

  # the ordinary reboot announces itself too -- permission is not the same
  # as wanting the screen to go black mid-sentence
  rm -f "$rt/pending"; reset
  mkdir -p "$TMPDIR/user/1000"; touch "$TMPDIR/user/1000/bus"
  waive session 1000
  SESSIONS="5:user:active:dennis:1000" "$policy" "''${wbase[@]}" --desktop-notify --now 1000 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "shutdown -r +1" "$RECORD"
  # ... and the person who GAVE permission is still notified: they are the
  # one most likely to be sitting there
  grep -q -- "--machine=dennis@.host" "$RECORD"
  # a configurable countdown
  rm -f "$rt/pending"; reset
  SESSIONS="5:user:active:dennis:1000" "$policy" "''${wbase[@]}" --reboot-grace 3 --now 1000 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "shutdown -r +3" "$RECORD"
  # and it does not stack a second one
  rm -f "$rt/pending"; reset
  touch "$TMPDIR/sched2"
  SESSIONS="5:user:active:dennis:1000" "$policy" \
    --runtime-dir "$rt" --state-file "$state" --shutdown-scheduled "$TMPDIR/sched2" \
    --user-runtime-dir "$TMPDIR/user" --system-allow-file "$TMPDIR/no-sys-allow" --now 1000 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  ! grep -q "shutdown -r" "$RECORD"
  rm -f "$TMPDIR/sched2"; unwaive x 1000; rm -f "$rt/pending"

  # ── the system-wide admin override ─────────────────────────────────
  # ignores sessions entirely -- for a remote admin who cannot ask each
  # user, and for maintenance scripts
  rm -f "$rt/pending"; reset
  echo "until=session" > "$TMPDIR/sys-allow"
  SESSIONS="5:user:active:dennis:1000 6:user:active:per:1001" "$policy" \
    --runtime-dir "$rt" --state-file "$state" --shutdown-scheduled "$TMPDIR/no-shutdown" \
    --user-runtime-dir "$TMPDIR/user" --system-allow-file "$TMPDIR/sys-allow" \
    --reboot-window 04:00-04:01 --now 1000 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "shutdown -r +1" "$RECORD"
  # ... and it expires like any other waiver
  rm -f "$rt/pending"; reset
  echo "until=500" > "$TMPDIR/sys-allow"
  SESSIONS="5:user:active:dennis:1000" "$policy" \
    --runtime-dir "$rt" --state-file "$state" --shutdown-scheduled "$TMPDIR/no-shutdown" \
    --user-runtime-dir "$TMPDIR/user" --system-allow-file "$TMPDIR/sys-allow" --now 1000 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  ! grep -q "shutdown -r +1" "$RECORD"
  rm -f "$TMPDIR/sys-allow"; rm -f "$rt/pending"

  # ── the two window-bypass reasons must not be confused ─────────────
  # The machine-wide override reported "everyone present has waived the
  # reboot", which is false twice over: nobody consented (an admin
  # overrode), and "waived" is jargon this project already removed from
  # its user-facing text.
  rm -f "$rt/pending"; reset
  waive session 1000
  res=$(SESSIONS="5:user:active:dennis:1000" "$policy" "''${wbase[@]}" --dry-run --now 1000 \
    --reboot-window 04:00-04:01 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2 2>&1)
  echo "$res" | grep -q "everyone logged in has allowed the reboot"
  ! echo "$res" | grep -qi "waive"

  rm -f "$rt/pending"; reset
  echo "until=session" > "$TMPDIR/sys-allow"
  res=$(SESSIONS="5:user:active:dennis:1000 6:user:active:per:1001" "$policy" \
    --runtime-dir "$rt" --state-file "$state" --shutdown-scheduled "$TMPDIR/no-shutdown" \
    --user-runtime-dir "$TMPDIR/user" --system-allow-file "$TMPDIR/sys-allow" --dry-run \
    --reboot-window 04:00-04:01 --now 1000 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2 2>&1)
  echo "$res" | grep -q "machine-wide permission is active"
  # it must NOT claim the people present consented -- they did not
  ! echo "$res" | grep -q "everyone logged in has allowed"
  ! echo "$res" | grep -qi "waive"
  rm -f "$TMPDIR/sys-allow"; unwaive x 1000; rm -f "$rt/pending"

  # ── the deadline is OFF by default ──
  reset
  for t in 400 1000000 100000000; do
    SESSIONS="5:user:active:dennis:1000" "$policy" "''${base[@]}" --now "$t" \
      --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  done
  ! grep -q "shutdown" "$RECORD"
  rm -f "$rt/pending"

  # ── the reminder ladder, walked with a fake clock ──
  # pending starts at 0, deadline at +48h
  deadline=(--force-after 172800 --now)
  reset
  SESSIONS="5:user:active:dennis:1000" "$policy" "''${base[@]}" "''${deadline[@]}" 0 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "automatically in ~48h" "$RECORD"
  # 30h remaining -> still the daily rung, so 1h later is silent
  reset
  SESSIONS="5:user:active:dennis:1000" "$policy" "''${base[@]}" "''${deadline[@]}" 68400 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  [ ! -s "$RECORD" ]
  # 20h remaining -> the 6h rung; last notify was at 0, so it fires
  reset
  SESSIONS="5:user:active:dennis:1000" "$policy" "''${base[@]}" "''${deadline[@]}" 100800 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "automatically in ~20h" "$RECORD"
  # 40 min remaining -> critical, and an exact wakeup is armed because
  # the next rung (15 min) lands before a 2h poll
  reset
  SESSIONS="5:user:active:dennis:1000" "$policy" "''${base[@]}" "''${deadline[@]}" 170400 \
    --poll-interval 7200 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "systemd-run --on-active=900" "$RECORD"
  # ... at the default 15-minute poll, nothing needs arming
  reset
  SESSIONS="5:user:active:dennis:1000" "$policy" "''${base[@]}" "''${deadline[@]}" 171300 \
    --poll-interval 900 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  ! grep -q -- "--on-active" "$RECORD"
  # ... and with polling disabled entirely, the armed wakeup is the ONLY
  # thing that would ever fire, so it is armed regardless of distance
  reset
  SESSIONS="5:user:active:dennis:1000" "$policy" "''${base[@]}" "''${deadline[@]}" 172000 \
    --poll-interval 0 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q -- "--on-active" "$RECORD"

  # ── past the deadline -> shutdown -r +5, once, window ignored ──
  reset
  SESSIONS="5:user:active:dennis:1000" "$policy" "''${base[@]}" "''${deadline[@]}" 172800 \
    --reboot-window 04:00-04:01 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "shutdown -r +5" "$RECORD"
  # a second poll with systemd's marker present must not stack another
  touch $TMPDIR/scheduled
  reset
  SESSIONS="5:user:active:dennis:1000" "$policy" \
    --runtime-dir "$rt" --state-file "$state" --shutdown-scheduled "$TMPDIR/scheduled" \
    "''${deadline[@]}" 173000 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  ! grep -q "shutdown" "$RECORD"
  # ... and it fires with NOBODY logged in too: the deadline is the
  # backstop for the unattended host, not only the occupied one
  reset
  SESSIONS="" "$policy" "''${base[@]}" "''${deadline[@]}" 172800 --reboot-window 04:00-04:01 \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "shutdown -r +5" "$RECORD"

  # ── --dry-run logs destructive actions instead of doing them ──
  reset
  res=$(SESSIONS="" "$policy" "''${base[@]}" --dry-run \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2 2>&1)
  echo "$res" | grep -q "DRY-RUN: would run: shutdown -r +1"
  ! grep -q "shutdown -r +1" "$RECORD"
  rm -f "$rt/pending"

  # ── the result is recorded ONCE per engine run, not once per poll ──
  reset
  UPGRADE_STAMP=111 SESSIONS="" "$policy" "''${base[@]}" --dry-run --now 500 \
    --on-result ${pkgs.writeShellScript "hook" ''echo "HOOK result=$RESULT pending=$REBOOT_PENDING" >> "$RECORD"''} \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "HOOK result=success pending=1" "$RECORD"
  grep -q "result=success" "$state"
  reset
  UPGRADE_STAMP=111 SESSIONS="" "$policy" "''${base[@]}" --dry-run --now 600 \
    --on-result ${pkgs.writeShellScript "hook2" ''echo "HOOK again" >> "$RECORD"''} \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  ! grep -q "HOOK" "$RECORD"
  # a NEW engine run is a new result
  reset
  UPGRADE_STAMP=222 UPGRADE_RESULT=failed SESSIONS="" "$policy" "''${base[@]}" --dry-run --now 700 \
    --on-result ${pkgs.writeShellScript "hook3" ''echo "HOOK result=$RESULT" >> "$RECORD"''} \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen2
  grep -q "HOOK result=failed" "$RECORD"

  # ── a unit that does not exist is not a success ────────────────────
  # `systemctl show` reports Result=success for a name that was never
  # loaded, so a typo in --upgrade-unit would look like a permanent
  # string of successful upgrades. The timestamp guard happens to stop
  # anything being recorded, but that is a side effect, not a decision.
  reset
  : > "$state"
  res=$(UPGRADE_LOADSTATE=not-found UPGRADE_STAMP=0 SESSIONS="" "$policy" "''${wbase[@]}" --dry-run \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen1 2>&1)
  echo "$res" | grep -qi "not loaded"
  ! grep -q "^result=" "$state"
  # ... and a loaded unit still records normally
  reset
  res=$(UPGRADE_LOADSTATE=loaded UPGRADE_STAMP=777 SESSIONS="" "$policy" "''${wbase[@]}" --dry-run \
    --booted-system $TMPDIR/gen1 --current-system $TMPDIR/gen1 --profile $TMPDIR/gen1 2>&1)
  grep -q "^result=success" "$state"

  # ── the status command ──
  # Sets up its own state rather than inheriting whatever the runs above
  # happened to leave. Depending on leftovers made this break the moment
  # a test was inserted before it -- the failure it asserted on had been
  # overwritten by an unrelated success.
  printf 'since=1000\nlast-notified=1000\nchanged=kernel\n' > "$rt/pending"
  printf 'time=T\nepoch=1000\nresult=exit-code\nupgrade-stamp=1\n' > "$state"
  # pending + a recorded failure
  res=$("$status" --pending-file "$rt/pending" --state-file "$state" --now 3600) || rc=$?
  echo "$res" | grep -q "FAILED"
  echo "$res" | grep -q "reboot required"
  rc=0; "$status" --only-news --pending-file "$rt/pending" --state-file "$state" || rc=$?
  [ "$rc" -eq 1 ]
  # ── status also answers "have I already allowed this?" ─────────────
  # Otherwise the two commands disagree about the same situation: one
  # says a reboot is pending, the other says you allowed it, and nothing
  # puts them together.
  printf 'since=1000\nlast-notified=1000\nchanged=kernel\n' > "$TMPDIR/pending-x"
  echo "until=9999999999" > "$TMPDIR/allow-x"
  res=$("$status" --pending-file "$TMPDIR/pending-x" --state-file "$TMPDIR/absent" \
        --allow-file "$TMPDIR/allow-x" --now 2000)
  echo "$res" | grep -q "reboot required"
  echo "$res" | grep -qi "you have allowed"
  # ... and an EXPIRED permission must not claim it is allowed
  echo "until=1500" > "$TMPDIR/allow-x"
  res=$("$status" --pending-file "$TMPDIR/pending-x" --state-file "$TMPDIR/absent" \
        --allow-file "$TMPDIR/allow-x" --now 2000)
  ! echo "$res" | grep -qi "you have allowed"
  # no permission file at all: silent about it, not an error
  res=$("$status" --pending-file "$TMPDIR/pending-x" --state-file "$TMPDIR/absent" \
        --allow-file "$TMPDIR/absent" --now 2000)
  echo "$res" | grep -q "reboot required"
  ! echo "$res" | grep -qi "you have allowed"

  # clean: --only-news says nothing at all
  echo "result=success" > $TMPDIR/clean-state
  echo "time=now" >> $TMPDIR/clean-state
  # a staged update is news, and says it waits for the next boot
  printf 'since=0\ngeneration=g\n' > "$TMPDIR/staged-x"
  res=$("$status" --only-news --pending-file "$TMPDIR/absent" --staged-file "$TMPDIR/staged-x" \
    --state-file "$TMPDIR/clean-state" --now 7200)
  echo "$res" | grep -q "update staged"
  echo "$res" | grep -q "next boot"
  echo "$res" | grep -q "2h"
  # ... but a pending reboot already says it all: no second line
  printf 'since=0\nlast-notified=0\nchanged=kernel\n' > "$TMPDIR/pending-y"
  res=$("$status" --pending-file "$TMPDIR/pending-y" --staged-file "$TMPDIR/staged-x" \
    --state-file "$TMPDIR/clean-state" --now 7200)
  echo "$res" | grep -q "reboot required"
  ! echo "$res" | grep -q "update staged"
  # a clock that stepped backwards puts "since" in the future: an age is
  # never negative, for the staged line or the pending one
  printf 'since=9000\ngeneration=g\n' > "$TMPDIR/staged-future"
  res=$("$status" --pending-file "$TMPDIR/absent" --staged-file "$TMPDIR/staged-future" \
    --state-file "$TMPDIR/clean-state" --now 5000)
  echo "$res" | grep -q "staged 0h ago"
  ! echo "$res" | grep -q -- "-[0-9]h"
  printf 'since=9000\nlast-notified=9000\nchanged=kernel\n' > "$TMPDIR/pending-future"
  res=$("$status" --pending-file "$TMPDIR/pending-future" \
    --state-file "$TMPDIR/clean-state" --now 5000)
  echo "$res" | grep -q "pending for 0h"
  ! echo "$res" | grep -q -- "-[0-9]h"
  [ -z "$("$status" --only-news --pending-file "$TMPDIR/absent" --state-file "$TMPDIR/clean-state")" ]
  "$status" --pending-file "$TMPDIR/absent" --state-file "$TMPDIR/clean-state" | grep -q "no reboot pending"
  # never run is not a failure
  rc=0; "$status" --only-news --pending-file "$TMPDIR/absent" --state-file "$TMPDIR/absent" || rc=$?
  [ "$rc" -eq 0 ]

  # ── the REAL wrapper: every binary the policy script calls must be on its own PATH ──
  # Everything above runs against stubs that replace systemd wholesale, so it
  # cannot notice a binary the real package lacks. `wall` ships in util-linux,
  # not systemd, and `wall: command not found` was found in production (the
  # script's `|| true` hid it). Keep this list in step with the script.
  real=${realScripts.policy}/bin/nixos-upgrade-policy
  wrapper_path=$(sed -n 's/^export PATH="\(.*\):\$PATH"$/\1/p' "$real")
  [ -n "$wrapper_path" ]
  for b in wall shutdown loginctl systemctl systemd-run; do
    grep -qw -- "$b" ${../../lib/nixos/scripts/nixos-upgrade-policy.sh}  # still a real call
    PATH="$wrapper_path" command -v "$b" > /dev/null || {
      echo "the real nixos-upgrade-policy wrapper has no '$b' on its PATH" >&2
      exit 1
    }
  done

  touch $out
''
