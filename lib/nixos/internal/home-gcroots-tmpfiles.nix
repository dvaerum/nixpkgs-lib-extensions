# The per-user directory for the home-independent GC root that a standalone
# home's activation writes (home-gc-root-script.nix). Only root can create
# it, and it must exist from boot: the GC it protects against can run before
# the user's home is available.
#
# `tmpfiles.settings` (keyed by path), not `tmpfiles.rules` (a plain list):
# both mkNixosSystem and homeManagerBootstrapModule declare it for a
# loginHomes user, and identical settings merge where identical rules would
# be written out twice.
users: {
  "10-home-manager-gcroots" = builtins.listToAttrs (
    map (u: {
      name = "/nix/var/nix/gcroots/per-user/${u}";
      value.d = {
        mode = "0755";
        user = u;
      };
    }) users
  );
}
