# PRIVATE, per the calling convention documented in ./shared.nix.
#
# `mkHome` is the mkHomeConfiguration implementation, with the same
# explicit `core` parameter as ./mk-system.nix -- see the note there.
{ lib, self, ... }:
let
  inherit (import ./context.nix { inherit lib self; }) mkContext;
  inherit (import ./ext-options.nix { inherit lib self; })
    extHomeOptionsModule
    homeStateVersionModule
    ;
  inherit (import ./registry.nix { inherit lib self; })
    resolveUser
    usersFromRegistry
    resolveUsers
    loginFlakeRefSources
    loginContextForUser
    ;
  inherit (import ./user-defaults.nix { inherit lib self; }) accountKindFor;
in
{
  mkHome =
    core:
    {
      inputs,
      hostname ? null,
      system,
      username,
      homeModules ? [ ],
      tags ? [ ],
      group ? null,
      ...
    }@args:
    let
      # The users tree: scanned from `loginFlakeRef` when the homes live
      # in another flake (loginFlakeRefSources handles its null/list/
      # replace forms the same way mk-system.nix does), else `rootPath`
      # (this flake). `registryResult` may also be handed in
      # already-resolved by a plan, which is how a fleet shares one scan
      # across every host and home. A home.nix never gets
      # configuration.nix's NixOS module authority, so the trust
      # dimension (untrustedUsers) is meaningless here.
      registryResult =
        if args ? usersTree then
          args.usersTree
        else
          resolveUsers {
            sources = loginFlakeRefSources (args.loginFlakeRef or null) (
              args.rootPath or (inputs.self or null)
            );
            label = if hostname == null then "${username}" else "${username}@${hostname}";
            traceDiscoveredUsers = args.traceDiscoveredUsers or true;
          };
      userTree = registryResult.tree;

      # `null` unless `username` was discovered from a source that
      # declared its OWN builder context (`nixpkgsLibExtensionsLoginContext`,
      # registry.nix) -- the fix for a `loginFlakeRef` source's home.nix
      # otherwise being built with the CONSUMING flake's own `rootPath`/
      # `specialArgs`/auto-collected modules instead of its own (see
      # mk-nixos-system.nix's `loginFlakeRef` entry).
      sourceLoginContext = loginContextForUser (registryResult.userLoginContext or { }) username;

      # `system`/`hostname` are always forced from the ACTUAL call, never
      # from the source: a home builds for the machine the CONSUMER is
      # deploying, regardless of which flake its home.nix came from.
      ctx =
        if sourceLoginContext == null then
          mkContext core args
        else
          mkContext null (sourceLoginContext // { inherit system hostname; });
      inherit (ctx)
        lib
        pkgs
        mySpecialArguments
        home-manager
        autoHomeModules
        ;

      registryHomeModules = (resolveUser userTree hostname username).homeModules;

      # Same resolution mk-system.nix uses for the `nixpkgsLibExtensions.*`
      # options -- see its own comment on why this is builder-time only
      # (never `config.users.users`) and why `root` is special-cased.
      hostUsers = usersFromRegistry userTree hostname;
      accountKindForUser =
        u:
        if u == "root" then
          {
            isSystemUser = true;
            isNormalUser = false;
          }
        else
          accountKindFor (userTree.${u} or null) {
            inherit
              inputs
              hostname
              lib
              ;
            username = u;
            extLib = self;
            rootPath = mySpecialArguments.rootPath;
          };
      systemUsers = lib.filter (u: (accountKindForUser u).isSystemUser) hostUsers;
      normalUsers = lib.filter (u: (accountKindForUser u).isNormalUser) hostUsers;
    in
    (
      if home-manager == null then
        throw ''
          mkHomeConfiguration: no home-manager input found (detected
          by capability: an input whose `lib` has `homeManagerConfiguration`).
        ''
      else if registryHomeModules == [ ] then
        throw ''
          mkHomeConfiguration: `${username}` has no home.nix in the users
          tree${
            if hostname == null then "" else " for host `${hostname}`"
          } (no such user directory, or a system-only one shipping just a
          configuration.nix).
        ''
      else
        home-manager.lib.homeManagerConfiguration {
          # `lib` explicitly: home-manager re-fixes the module lib via
          # lib.extend, so it must start from the context lib (extLib,
          # input lib overlays and namespaced input libs are all inside its
          # fixed point) -- with the default pkgs.lib the namespaced input
          # libs would be lost in that re-fix
          inherit pkgs lib;
          extraSpecialArgs = mySpecialArguments;
          modules =
            autoHomeModules
            # the source's own loginContext modules, then the call's
            ++ (if sourceLoginContext == null then [ ] else sourceLoginContext.homeModules or [ ])
            ++ homeModules
            # every matched home.nix: the user's own, plus their
            # hosts/<hostname> override when this home is built for a host
            ++ registryHomeModules
            ++ [
              # the same `nixpkgsLibExtensions.*` options a SYSTEM-managed
              # home gets via home-manager.sharedModules (mk-system.nix)
              (extHomeOptionsModule {
                inherit hostname group tags;
                allUsers = hostUsers;
                inherit systemUsers normalUsers;
                inherit (ctx) inputPkgs channels;
              })
              # home.stateVersion default (current release) -- with a
              # warning for any home that RELIES on it
              (homeStateVersionModule hostname)
              # scheduled refresh from a LIVE ref. STANDALONE homes only
              # -- mk-system.nix injects the same module for its
              # system-managed homes with `systemManaged = true`, which
              # declares the options (one home.nix is evaluated by both
              # mechanisms) but produces no unit.
              # `loginFlakeRef` is deliberately NOT reused as a fallback
              # here, despite naming the same repo in the obvious setup:
              # a flake INPUT is an immutable /nix/store path (can never
              # pick up a new commit), and the one shape that IS live --
              # a bare string -- cannot be scanned for users at all, so a
              # home built that way does not exist to carry a timer.
              (self.homeManagerAutoUpgradeModule {
                enable = args.homeAutoUpgrade or true;
                flakeRef = args.homeAutoUpgradeFlakeRef or null;
                acceptFlakeConfig = args.homeAutoUpgradeAcceptFlakeConfig or false;
                # the timer's run builds the newly fetched commit, so
                # during a run inputs.self IS the flake being switched to
                flakeNixConfig = (import ./flake-nix-config.nix { inherit lib; }).read (inputs.self or null);
                homeManagerPackage = home-manager.packages.${system}.home-manager or null;
              })
              # Roots the current AND every kept generation OUTSIDE the home. home-manager's
              # own roots are indirect (/nix/var/nix/gcroots/auto -> a
              # symlink in the home), so a GC that runs while the home is
              # not mounted -- a persistent nix-gc catching up right after
              # boot, with the home unlocked only at login -- drops them as
              # "stale" for good and deletes the live generation. See
              # checks/gc-unmounted-home-vm.nix. Best effort: a failure
              # warns and never fails the activation.
              (
                { lib, config, ... }:
                {
                  _file = ../mk-home-configuration.nix;
                  home.activation.systemGcRoot = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
                    ${(import ./home-gc-root-script.nix { inherit pkgs; })}/bin/hm-system-gc-root \
                      "$USER" "$newGenPath" "${config.xdg.stateHome}/nix/profiles" \
                      || warnEcho "could not root the home-manager generation under /nix/var/nix/gcroots/per-user/$USER"
                  '';
                }
              )
              {
                _file = ../mk-home-configuration.nix;
                home.username = lib.mkDefault username;
                home.homeDirectory = lib.mkDefault "/home/${username}";
                # the `home-manager` command, so the user can re-switch
                # without `nix run`; a home.nix can opt out
                programs.home-manager.enable = lib.mkDefault true;
                # `username` stays a per-home module argument, like the
                # system-managed mechanism wires it (extraSpecialArgs cannot
                # vary per user there; _module.args can)
                _module.args.username = username;
              }
            ];
        }
    );
}
