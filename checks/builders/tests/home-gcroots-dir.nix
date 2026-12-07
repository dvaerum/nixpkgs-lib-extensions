# /nix/var/nix/gcroots/per-user/<user>: the directory a STANDALONE home's
# activation writes its home-independent GC root into (see
# lib/nixos/internal/home-gc-root-script.nix). Only root can create it, so
# the system must, for every user who has a home.nix -- not just
# `loginHomes`: a system-managed user can still get a standalone home
# switched (hm-auto-upgrade, a manual `home-manager switch`).
{ lib, laptop, ... }:
let
  dirs = laptop.config.systemd.tmpfiles.settings."10-home-manager-gcroots" or { };
  # `{ }` rather than null for a missing entry: reading a field of null is
  # an uncatchable type error, a missing rule must be an ordinary failure
  dirFor = u: dirs."/nix/var/nix/gcroots/per-user/${u}".d or { };
in
{
  # loginHomes users (the bootstrap module's own rule must keep working,
  # and agree with the builder's -- both define the same path)
  gcroots-dir-login-user = dirFor "alice" != { };
  # system-managed users: dave/frank/grace have a home.nix but are not in
  # loginHomes
  gcroots-dir-system-managed-user = lib.all (u: dirFor u != { }) [
    "dave"
    "frank"
    "grace"
  ];
  # owned by the user, so their own home-manager can write into it
  gcroots-dir-owned-by-user = lib.all (u: (dirFor u).user or null == u) [
    "alice"
    "dave"
  ];
  gcroots-dir-mode = (dirFor "dave").mode or null == "0755";
  # eve has no home.nix: nothing will ever write a root for her
  gcroots-dir-skips-user-without-home = dirFor "eve" == { };
}
