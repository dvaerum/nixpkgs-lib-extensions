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
    sourceRootForUser
    sourceOptionsForUser
    sourceFileArgs
    contextInputsAndRootPathFor
    sourceHomeModules
    sourceScopedOverlays
    recoverSpecialArgs
    recoverRecorded
    recoveryFailures
    recoveryFailureMessage
    recordedUse
    recoveryWarningMessage
    retiredOutputWarningMessage
    wrapModuleWithOverrides
    spliceArgs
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
      # the user's own `_defaults.nix` `specialArgs` layers (hosts-args.nix)
      userSpecialArgs ? { },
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

      # The flake value of the source `username` was discovered in; `null`
      # for the consumer's own tree and for path/string sources.
      sourceRoot = sourceRootForUser (registryResult.userSourceRoot or { }) username;
      sourceOptions = sourceOptionsForUser (registryResult.userSourceOptions or { }) username;

      # `system`/`hostname` are always forced from the ACTUAL call, never
      # from the source: a home builds for the machine the CONSUMER is
      # deploying, regardless of which flake its home.nix came from.
      recovered = recoverSpecialArgs {
        inherit
          sourceRoot
          username
          hostname
          system
          ;
      };

      ctx = mkContext core args;
      inherit (ctx)
        lib
        mySpecialArguments
        home-manager
        ;

      # What the source adds on this home's pkgs only: its inputs' overlays,
      # then its own `overlays.default`, less what the consumer's own
      # collection already put in the package set (registry.nix's
      # `sourceScopedOverlays`, shared with the system-managed path).
      ownOverlays =
        (sourceScopedOverlays {
          inherit sourceRoot recorded;
          inherit (sourceOptions) inputContributions;
          consumerInputs = inputs;
          consumerContributions = args.inputContributions or { };
        }).overlays;

      # What the source passed to ITS builder for this user (null: no record),
      # and which of it applies here: it replaces the source's exported
      # `overlays.default`/`homeModules.default` (registry.nix's `recordedUse`).
      recorded = recoverRecorded { inherit sourceRoot username hostname; };
      recordedNow = recordedUse {
        inherit recorded;
        inherit (sourceOptions) inputContributions;
      };
      pkgs = if ownOverlays == [ ] then ctx.pkgs else ctx.pkgs.appendOverlays ownOverlays;

      # The same per-origin rule as the system-managed path: a flake
      # source's user gets its own inputs' modules, not the consumer's.
      autoHomeModules =
        let
          fromSource = sourceHomeModules sourceRoot sourceOptions.inputContributions recordedNow.homeModules;
        in
        if fromSource == null then ctx.autoHomeModules else fromSource;

      # Spliced into the source's files (the user's `specialArgs` over the recovered ones).
      fileArgs = spliceArgs (
        {
          inherit username;
        }
        // lib.optionalAttrs (sourceRoot != null) (
          sourceFileArgs sourceRoot // lib.optionalAttrs (recovered != null) recovered.args
        )
      ) userSpecialArgs;

      # The source's recorded modules, spliced like its other files.
      recordedHomeModules =
        if recordedNow.homeModules then
          map (wrapModuleWithOverrides fileArgs) recorded.homeModules
        else
          [ ];

      # The context stays the consumer's, so a flake source's own files get
      # their `rootPath`, `inputs` (and recovered specialArgs) spliced in directly.
      registryHomeModules =
        let
          modules = (resolveUser userTree hostname username).homeModules;
        in
        map (wrapModuleWithOverrides fileArgs) modules;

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
          accountKindFor (userTree.${u} or null) (
            contextInputsAndRootPathFor registryResult u inputs mySpecialArguments.rootPath
            // {
              inherit hostname lib;
              username = u;
              extLib = self;
            }
          );
      systemUsers = lib.filter (u: (accountKindForUser u).isSystemUser) hostUsers;
      normalUsers = lib.filter (u: (accountKindForUser u).isNormalUser) hostUsers;

      # Same warnings as the system-managed path (mk-system.nix): the
      # recovered specialArgs cross systems, or the source still exports the
      # retired `nixpkgsLibExtensionsLoginContext`.
      warningText = lib.concatStringsSep "\n" (
        lib.optional (recovered != null && recovered.differs && sourceOptions.warnDroppedFromSource)
          (recoveryWarningMessage {
            where = "home `${username}`";
            inherit sourceRoot;
            inherit (recovered) sourceSystem dropped;
            inherit system;
          })
        ++ lib.optionals (sourceRoot != null && sourceOptions.warnDroppedFromSource) (
          map
            (
              failure:
              recoveryFailureMessage {
                where = "home `${username}`";
                inherit sourceRoot failure;
              }
            )
            (recoveryFailures {
              inherit sourceRoot username hostname;
            })
        )
        ++
          lib.optional
            (sourceRoot != null && sourceOptions.retiredOutput && sourceOptions.warnDroppedFromSource)
            (retiredOutputWarningMessage {
              where = "home `${username}`";
              inherit sourceRoot;
            })
      );
    in
    lib.warnIf (warningText != "") warningText (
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
            ++ recordedHomeModules
            # the call's own
            ++ homeModules
            # every matched home.nix: the user's own, plus their
            # hosts/<hostname> override when this home is built for a host
            ++ registryHomeModules
            ++ [
              # the same `nixpkgsLibExtensions.*` options a SYSTEM-managed
              # home gets via home-manager.sharedModules (mk-system.nix)
              (extHomeOptionsModule {
                inherit hostname group tags;
                # the builder's own arguments, for a consumer to recover
                sourceOverlays = args.overlays or [ ];
                sourceHomeModules = homeModules;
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
