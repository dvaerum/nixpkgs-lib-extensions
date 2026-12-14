# A `loginFlakeRef` flake source's users build with what the source brings
# automatically (its own `rootPath`, its `specialArgs` recovered from its built
# homes, the modules of its own inputs) instead of the consuming flake's own.
# Reproduces the reported bug (a system-managed `loginFlakeRef` user whose
# source needs its own rootPath/specialArgs/auto-collected modules) both as a
# standalone home and as a system-managed one.
{
  lib,
  myLib,
  sharedInternal,
  inputs,
  system,
  mkProbeSystem,
  fixturesDir,
  exampleDir,
  ...
}:
let
  sourceDir = fixturesDir + "/tree-source-dennis";

  # An input present ONLY in the source's OWN `inputs`, never the
  # consumer's -- proves auto-collected homeModules come from the SOURCE, not
  # the caller. home.nix ONLY -- a trusted source's own NixOS modules are
  # deliberately never auto-collected for configuration.nix (see
  # mk-system.nix's userNixosConfigs).
  fakeSourceAutoInput = {
    outPath = "/nix/store/fake-source-auto-input";
    homeModules.default = {
      home.sessionVariables.SOURCE_AUTO_MODULE_MARKER = "yes";
    };
  };

  # The source's own `inputs`: the harness's real `nixpkgs`/`home-manager` (a
  # real cross-flake source usually pins the SAME ones via `follows`) plus
  # the marker input above.
  fakeSourceInputs = inputs // {
    inherit fakeSourceAutoInput;
  };

  # The source's own built home for dennis: only its `extraSpecialArgs` are
  # read (recovered), so a minimal home is enough.
  sourceHomeFor =
    extraSpecialArgs:
    inputs.home-manager.lib.homeManagerConfiguration {
      pkgs = inputs.nixpkgs.legacyPackages.${system};
      inherit extraSpecialArgs;
      modules = [
        {
          home.username = "dennis";
          home.homeDirectory = "/home/dennis";
          home.stateVersion = "24.05";
        }
      ];
    };

  # Shaped like a real flake input: an `outPath` (so `source + "/users"` in
  # registry.nix's `scanOne` resolves), its own `inputs` and its built
  # `homeConfigurations` -- what a real source flake (e.g.
  # home-manager-config) has.
  fakeSource = {
    outPath = toString sourceDir;
    inputs = fakeSourceInputs;
    homeConfigurations.dennis = sourceHomeFor { sourceMarker = "from-source"; };
  };

  standaloneHome =
    {
      loginFlakeRef,
      rootPath ? exampleDir,
    }:
    myLib.mkHomeConfiguration {
      inherit
        inputs
        system
        rootPath
        loginFlakeRef
        ;
      username = "dennis";
    };

  # A plain-path source -- the common, pre-existing case, and cycle 1's
  # regression fixture.
  plainSource = fixturesDir + "/tree-per";

  # A rootPath that exports the retired `nixpkgsLibExtensionsLoginContext`:
  # the consumer's own tree is never probed for it (no warning, no effect).
  selfExportingRootPath = {
    outPath = toString exampleDir;
    nixpkgsLibExtensionsLoginContext = {
      inherit inputs;
      specialArgs = {
        selfExportMarker = "should-not-apply-to-self";
      };
    };
  };

  systemManagedProbe = mkProbeSystem {
    inherit inputs system;
    hostname = "source-flake-system";
    users = [ "dennis" ];
    loginHomes = [ ]; # dennis is SYSTEM-managed: the reported bug's shape
    loginFlakeRef = fakeSource;
    rootPath = exampleDir; # the CONSUMER's own rootPath -- must NOT be used for dennis
  };

  # `allowNixosConfig = true`: configuration.nix is only ever imported
  # for a TRUSTED source (see registry.nix's loginFlakeRefSources) --
  # dennis's fixture configuration.nix (rootPath-relative, mirroring
  # home-manager-config's users/dvv/configuration.nix) needs a trusted
  # probe to be exercised at all.
  systemManagedTrustedProbe = mkProbeSystem {
    inherit inputs system;
    hostname = "source-flake-system-trusted";
    users = [ "dennis" ];
    loginHomes = [ ];
    loginFlakeRef = {
      source = fakeSource;
      allowNixosConfig = true;
    };
    rootPath = exampleDir;
  };
in
{
  # -- 1: regression -----------------------------------------------------
  # A `loginFlakeRef` source without a flake value (a plain path) is
  # unaffected: no source root, no retired-output flag, and the OLD code
  # path (mkContext core args / no per-user override) runs exactly as before.
  path-source-has-no-source-root =
    let
      r = sharedInternal.resolveUsers {
        sources = sharedInternal.loginFlakeRefSources plainSource null;
        label = "t";
        traceDiscoveredUsers = false;
      };
    in
    r.userSourceRoot.per == null && !r.userSourceOptions.per.retiredOutput;

  path-source-home-builds-unaffected =
    (mkProbeSystem {
      inherit inputs system;
      hostname = "source-flake-regression";
      users = [ "per" ];
      loginFlakeRef = plainSource;
    }).config.home-manager.users.per.home.stateVersion == "26.11";

  # -- 2..6: standalone ----------------------------------------------------

  standalone-specialargs-from-source =
    (standaloneHome { loginFlakeRef = fakeSource; })
    .config.home.sessionVariables.SOURCE_SPECIALARG_MARKER == "from-source";

  standalone-rootpath-from-source =
    (standaloneHome { loginFlakeRef = fakeSource; }).config.home.sessionVariables.SOURCE_ROOTPATH_MARKER
    == "reached-via-source-rootpath";

  standalone-auto-modules-from-source =
    (standaloneHome { loginFlakeRef = fakeSource; })
    .config.home.sessionVariables.SOURCE_AUTO_MODULE_MARKER == "yes";

  # A source's marker must not leak into a home built from the consumer's
  # own tree, and vice versa.
  standalone-no-cross-contamination =
    let
      sourced = standaloneHome { loginFlakeRef = fakeSource; };
      plain = myLib.mkHomeConfiguration {
        inherit inputs system;
        rootPath = exampleDir;
        username = "alice";
      };
    in
    (sourced.config.home.sessionVariables ? SOURCE_SPECIALARG_MARKER)
    && !(plain.config.home.sessionVariables ? SOURCE_SPECIALARG_MARKER);

  # A `users/<u>/_defaults.nix` function-form file gets the SAME
  # rootPath override home.nix/configuration.nix get.
  user-defaults-nix-rootpath-from-source =
    let
      built = myLib.buildHomeConfigurations {
        inherit inputs system;
        rootPath = exampleDir;
        loginFlakeRef = fakeSource;
        users = [ "hugo" ];
      };
    in
    built."hugo".config.home.sessionVariables.SOURCE_ROOTPATH_MARKER == "reached-via-source-rootpath";

  # -- 7..10: system-managed -----------------------------------------------

  system-managed-specialargs-from-source =
    systemManagedProbe.config.home-manager.users.dennis.home.sessionVariables.SOURCE_SPECIALARG_MARKER
    == "from-source";

  system-managed-auto-modules-from-source =
    systemManagedProbe.config.home-manager.users.dennis.home.sessionVariables.SOURCE_AUTO_MODULE_MARKER
    == "yes";

  system-managed-rootpath-from-source =
    systemManagedProbe.config.home-manager.users.dennis.home.sessionVariables.SOURCE_ROOTPATH_MARKER
    == "reached-via-source-rootpath";

  # A SAME-NAMED input in consumer and source, unfollowed (two different
  # store paths, one option): each home gets the modules of its own origin
  # only, so the two copies never meet in one home -- the clash the old
  # exclude-by-name rule existed to stop (found live as "option already
  # declared"). The source's user gets the source's copy.
  no-clash-same-named-home-input-in-consumer-and-source =
    let
      sharedModuleShape =
        origin:
        { lib, ... }:
        {
          options.programs.sharedHomeModuleProbe.enable = lib.mkEnableOption "shared home module regression probe";
          config.home.sessionVariables.SHARED_PROBE_ORIGIN = origin;
        };
      consumerSharedInput = {
        outPath = "/nix/store/consumer-shared-home-module-probe";
        homeModules.default = sharedModuleShape "consumer";
      };
      sourceSharedInput = {
        outPath = "/nix/store/source-shared-home-module-probe-DIFFERENT";
        homeModules.default = sharedModuleShape "source";
      };
      probe = myLib.mkNixosSystem {
        inputs = inputs // {
          sharedHomeModuleProbeInput = consumerSharedInput;
        };
        inherit system;
        hostname = "source-flake-no-duplicate-home-module";
        users = [ "dennis" ];
        loginHomes = [ ];
        loginFlakeRef = fakeSource // {
          inputs = fakeSourceInputs // {
            sharedHomeModuleProbeInput = sourceSharedInput;
          };
        };
        rootPath = exampleDir;
      };
    in
    probe.config.home-manager.users.dennis.home.sessionVariables.SHARED_PROBE_ORIGIN == "source";

  # the system's own pkgs build the home -- never a separate nixpkgs eval
  # from the source.
  system-managed-shares-host-pkgs =
    systemManagedProbe.config.home-manager.users.dennis.home.stateVersion == "24.05"
    && systemManagedProbe.pkgs.stdenv.hostPlatform.system == system
    && systemManagedProbe.config.home-manager.useGlobalPkgs;

  # A trusted source's configuration.nix needs the SAME rootPath
  # override home.nix already gets -- userNixosConfigs (mk-system.nix)
  # is a separate code path from the per-user home-manager submodule. Found
  # live: home-manager-config's users/dvv/configuration.nix imports a
  # sibling's configuration.nix via `rootPath`, which broke the moment
  # nixos-developer-system (a consumer with no users/ tree of its own)
  # built dvv system-managed from it.
  system-managed-configuration-nix-rootpath-from-source =
    systemManagedTrustedProbe.config.users.groups ? source-rootpath-nixos-marker;

  # Regression: a trusted source's NixOS modules are NEVER
  # auto-collected (unlike home.nix's autoHomeModules) -- found live
  # (home-manager-config/celler, both pulled in independently, no
  # `follows` tying them to one resolved copy) as "option already
  # declared", the instant a consumer's own top-level input and a
  # source's happened to overlap. Two DIFFERENT store
  # paths exporting the SAME option, mirroring that exactly -- must not
  # throw, because the source's copy must simply never be imported.
  no-duplicate-nixos-module-from-source =
    let
      sharedModuleShape =
        { lib, ... }:
        {
          options.services.sharedModuleProbe.enable = lib.mkEnableOption "shared module regression probe";
        };
      consumerSharedInput = {
        outPath = "/nix/store/consumer-shared-module-probe";
        nixosModules.default = sharedModuleShape;
      };
      sourceSharedInput = {
        outPath = "/nix/store/source-shared-module-probe-DIFFERENT";
        nixosModules.default = sharedModuleShape;
      };
      probe = myLib.mkNixosSystem {
        inputs = inputs // {
          sharedModuleProbeInput = consumerSharedInput;
        };
        inherit system;
        hostname = "source-flake-no-duplicate-module";
        users = [ "dennis" ];
        loginHomes = [ ];
        loginFlakeRef = {
          source = fakeSource // {
            inputs = fakeSourceInputs // {
              sharedModuleProbeInput = sourceSharedInput;
            };
          };
          allowNixosConfig = true;
        };
        rootPath = exampleDir;
      };
    in
    (builtins.tryEval probe.config.services.sharedModuleProbe.enable).success;

  # -- 11: untrusted source, ungated ---------------------------------------

  untrusted-source-still-gets-its-own-context =
    (mkProbeSystem {
      inherit inputs system;
      hostname = "source-flake-untrusted";
      users = [ "dennis" ];
      loginHomes = [ ];
      loginFlakeRef = [ fakeSource ]; # list form: untrusted unless wrapped
    }).config.home-manager.users.dennis.home.sessionVariables.SOURCE_SPECIALARG_MARKER == "from-source";

  # -- 13: a self-exporting rootPath is never probed -------------------------

  self-exporting-rootpath-keeps-shared-core-overlays =
    (myLib.mkHomeConfiguration {
      inherit inputs system;
      rootPath = selfExportingRootPath;
      username = "alice";
      overlays = [ (final: prev: { selfRootPathOverlayMarker = "present"; }) ];
    }).pkgs.selfRootPathOverlayMarker or null == "present";

  self-exporting-rootpath-shares-core-with-plain-rootpath =
    let
      withExport = myLib.mkHomeConfiguration {
        inherit inputs system;
        rootPath = selfExportingRootPath;
        username = "alice";
      };
      plain = myLib.mkHomeConfiguration {
        inherit inputs system;
        rootPath = exampleDir;
        username = "alice";
      };
    in
    withExport.pkgs.hello.outPath == plain.pkgs.hello.outPath;

  # the retired-output probe skips the consumer's own tree
  self-exporting-rootpath-is-not-flagged =
    let
      r = sharedInternal.resolveUsers {
        sources = sharedInternal.loginFlakeRefSources null selfExportingRootPath;
        label = "t";
        traceDiscoveredUsers = false;
      };
    in
    r.userSourceOptions != { } && lib.all (o: !o.retiredOutput) (lib.attrValues r.userSourceOptions);

  # -- 12: laziness ---------------------------------------------------------

  # A plain-path source (no `nixpkgsLibExtensions` attribute at all, the
  # common today's-fleet case) must never be attribute-probed in a way
  # that throws.
  plain-path-source-scan-does-not-throw =
    (builtins.tryEval (
      sharedInternal.resolveUsers {
        sources = sharedInternal.loginFlakeRefSources plainSource null;
        label = "t";
        traceDiscoveredUsers = false;
      }
    )).success;
}
