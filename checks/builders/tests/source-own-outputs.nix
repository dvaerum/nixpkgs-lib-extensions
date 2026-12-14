# A `loginFlakeRef` flake source's OWN standard outputs -- `homeModules.default`
# and `overlays.default` -- reach that source's users only: the module in each
# user's own list, the overlay on a pkgs private to that home
# (`sourceOverlayMode = "scoped"`, the default) or not at all, with a warning
# (`"shared"`). The wrapper's `inputContributions.self` narrows them.
# The interaction pinned most closely: the same flake being ALSO one of the
# consumer's own inputs, whose top-level collection already puts its overlay in
# the HOST's pkgs. Fixtures: tree-rootpath-{a,b,consumer} (users ana, ben, cora);
# a counter overlay makes "applied twice" visible as a count of 2.
{
  lib,
  myLib,
  inputs,
  system,
  fixturesDir,
  ...
}:
let
  treeA = fixturesDir + "/tree-rootpath-a";
  consumerDir = fixturesDir + "/tree-rootpath-consumer";
  selfModule = fixturesDir + "/origin-modules/self-module.nix";

  counterOverlay = final: prev: { ownCount = (prev.ownCount or 0) + 1; };
  ctxOverlay = final: prev: { ctxMarker = "ctx"; };

  # Reads what the home's own `pkgs` carries.
  probeModule =
    { pkgs, ... }:
    {
      home.sessionVariables.OWN_COUNT = toString (pkgs.ownCount or 0);
      home.sessionVariables.CTX_MARKER = pkgs.ctxMarker or "absent";
    };

  # A flake-shaped source with outputs of its own.
  source =
    {
      outputs ? { },
      sourceInputs ? { },
    }:
    {
      outPath = toString treeA;
      inputs = sourceInputs;
    }
    // outputs;

  ownModule.home.sessionVariables.OWN_MODULE = "yes";
  withModule = {
    homeModules.default = ownModule;
  };
  withOverlay = {
    overlays.default = counterOverlay;
  };

  host =
    {
      consumerInputs ? { },
      loginFlakeRef,
      users ? [
        "ana"
        "cora"
      ],
      extra ? { },
    }:
    myLib.mkNixosSystem (
      {
        inputs = inputs // consumerInputs;
        inherit system users;
        loginFlakeRef = if builtins.isList loginFlakeRef then loginFlakeRef else [ loginFlakeRef ];
        hostname = "own-outputs-probe";
        loginHomes = [ ];
        rootPath = consumerDir;
        traceDiscoveredUsers = false;
        homeModules = [ probeModule ];
      }
      // extra
    );

  vars = h: u: h.config.home-manager.users.${u}.home.sessionVariables;
  count = h: u: (vars h u).OWN_COUNT;
  ctxWarnings = h: lib.filter (lib.hasInfix "standard output `overlays.default`") h.config.warnings;

  standalone =
    {
      loginFlakeRef,
      consumerInputs ? { },
    }:
    myLib.mkHomeConfiguration {
      inputs = inputs // consumerInputs;
      inherit system;
      username = "ana";
      loginFlakeRef = [ loginFlakeRef ];
      rootPath = consumerDir;
      traceDiscoveredUsers = false;
      homeModules = [ probeModule ];
    };
  svars = home: home.config.home.sessionVariables;
in
{
  # -- homeModules.default ---------------------------------------------------

  loo-own-home-module-reaches-source-user-only =
    let
      h = host { loginFlakeRef = source { outputs = withModule; }; };
    in
    (vars h "ana") ? OWN_MODULE && !((vars h "cora") ? OWN_MODULE);

  # -- overlays.default ------------------------------------------------------

  loo-own-overlay-applies-to-source-user-only =
    let
      h = host { loginFlakeRef = source { outputs = withOverlay; }; };
    in
    count h "ana" == "1" && count h "cora" == "0" && !(h.pkgs ? ownCount);

  # no own overlay: the library defines no `pkgs` for the home
  loo-no-own-overlay-leaves-pkgs-alone =
    let
      pkgsDefinitions =
        { options, ... }:
        {
          options.nixpkgsLibExtensions.probePkgsDefinitions = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = map (d: toString d.file) (
              lib.filter (d: d.value ? pkgs) options._module.args.definitionsWithLocations
            );
          };
        };
      libraryFile = toString (../../../lib/nixos/internal/mk-system.nix);
      has =
        s:
        lib.elem libraryFile
          (host {
            loginFlakeRef = s;
            extra.homeModules = [
              probeModule
              pkgsDefinitions
            ];
          }).config.home-manager.users.ana.nixpkgsLibExtensions.probePkgsDefinitions;
    in
    !(has (source {
      outputs = withModule;
    }))
    && has (source {
      outputs = withOverlay;
    });

  # -- shared mode -----------------------------------------------------------

  loo-shared-mode-does-not-apply-own-overlay-and-warns =
    let
      h = host {
        loginFlakeRef = {
          source = source { outputs = withOverlay; };
          sourceOverlayMode = "shared";
        };
      };
    in
    count h "ana" == "0"
    && lib.length (ctxWarnings h) == 1
    && lib.hasInfix "getting-started.md" (lib.head (ctxWarnings h));

  loo-shared-mode-warning-can-be-silenced =
    let
      h = host {
        loginFlakeRef = {
          source = source { outputs = withOverlay; };
          sourceOverlayMode = "shared";
          warnDroppedFromSource = false;
        };
      };
    in
    ctxWarnings h == [ ];

  # -- narrowing the source's own outputs ------------------------------------

  loo-wrapper-contributions-can-switch-off-own-outputs =
    let
      h = host {
        loginFlakeRef = {
          source = source { outputs = withOverlay // withModule; };
          inputContributions.self = {
            overlays = null;
            homeModules = null;
          };
        };
      };
    in
    count h "ana" == "0" && !((vars h "ana") ? OWN_MODULE);

  # several entries and no `default`: the collector refuses to guess
  loo-own-overlay-catalog-without-default-throws-unless-switched-off =
    let
      catalog = {
        overlays = {
          one = final: prev: { };
          two = final: prev: { };
        };
      };
      probe =
        s: (host { loginFlakeRef = s; }).config.home-manager.users.ana.home.sessionVariables.OWN_COUNT;
    in
    !(builtins.tryEval (
      probe (source {
        outputs = catalog;
      })
    )).success
    &&
      (builtins.tryEval (probe {
        source = source { outputs = catalog; };
        inputContributions.self.overlays = null;
      })).value == "0";

  # -- the same flake is ALSO one of the consumer's own inputs ---------------

  # (a) homeModules: the consumer's collection reaches the consumer's own
  # users, the source's own output reaches the source's users -- once each.
  loo-source-also-consumer-input-homemodule-applied-once-each =
    let
      s = source { outputs.homeModules.default = selfModule; };
      h = host {
        consumerInputs.srcflake = s;
        loginFlakeRef = s;
      };
    in
    (vars h "ana").ORIGIN_SELF_MODULE or "absent" == "yes"
    && (vars h "cora").ORIGIN_SELF_MODULE or "absent" == "yes"
    && h.config.home-manager.users.ana.programs.originSelf.enable == false
    && h.config.home-manager.users.cora.programs.originSelf.enable == false;

  # (b) overlays: already in the host's pkgs (host-wide), so not applied again.
  loo-source-also-consumer-input-overlay-is-not-applied-twice =
    let
      s = source { outputs = withOverlay; };
      h = host {
        consumerInputs.srcflake = s;
        loginFlakeRef = s;
      };
    in
    (h.pkgs.ownCount or 0) == 1 && count h "ana" == "1" && count h "cora" == "1";

  # ... and the consumer can opt out of the host-wide part; the source's
  # users keep it, scoped.
  loo-consumer-can-opt-out-of-host-wide-overlay =
    let
      s = source { outputs = withOverlay; };
      h = host {
        consumerInputs.srcflake = s;
        loginFlakeRef = s;
        extra.inputContributions.srcflake.overlays = null;
      };
    in
    !(h.pkgs ? ownCount) && count h "ana" == "1" && count h "cora" == "0";

  # an unrelated consumer input does not count as the source
  loo-other-consumer-input-does-not-suppress-own-overlay =
    let
      h = host {
        consumerInputs.other = {
          outPath = "/nix/store/own-outputs-other";
          overlays.default = final: prev: { ctxMarker = "other"; };
        };
        loginFlakeRef = source { outputs = withOverlay; };
      };
    in
    count h "ana" == "1";

  loo-shared-mode-quiet-when-host-already-has-the-overlay =
    let
      s = source { outputs = withOverlay; };
      h = host {
        consumerInputs.srcflake = s;
        loginFlakeRef = {
          source = s;
          sourceOverlayMode = "shared";
        };
      };
    in
    ctxWarnings h == [ ];

  # -- standalone (login-managed) --------------------------------------------

  loo-standalone-gets-own-module-and-overlay =
    let
      home = standalone { loginFlakeRef = source { outputs = withOverlay // withModule; }; };
    in
    (svars home) ? OWN_MODULE && (svars home).OWN_COUNT == "1";

  loo-standalone-does-not-apply-overlay-twice-when-source-is-consumer-input =
    let
      s = source { outputs = withOverlay; };
      home = standalone {
        consumerInputs.srcflake = s;
        loginFlakeRef = s;
      };
    in
    (svars home).OWN_COUNT == "1";
}
