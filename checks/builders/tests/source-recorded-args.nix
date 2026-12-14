# The `overlays` and `homeModules` a source passes to ITS OWN builder are
# recorded in the built home (`nixpkgsLibExtensions.sourceOverlays` /
# `.sourceHomeModules`, read-only) and applied by a consumer to that source's
# users, like the standard outputs `overlays.default` / `homeModules.default`
# -- which only apply when nothing is recorded (recorded wins, never both).
# Fixture: tree-userovr-a (users ua, ub), tree-userovr-consumer (uy); every
# home reports what reached it.
{
  lib,
  myLib,
  inputs,
  system,
  fixturesDir,
  ...
}:
let
  treeA = fixturesDir + "/tree-userovr-a";
  treeB = fixturesDir + "/tree-rootpath-b";
  consumerDir = fixturesDir + "/tree-userovr-consumer";

  sourceInputs = inputs // {
    uoOnlyA = {
      outPath = "/nix/store/rec-onlyA";
      marker = "a";
      # an input overlay: auto-collected, never part of the record
      overlays.default = final: prev: { recFromInput = "input"; };
    };
  };

  counter = marker: final: prev: {
    uoPkg = marker;
    uoCount = (prev.uoCount or 0) + 1;
  };
  recordedOverlay = counter "recorded";
  exportedOverlay = counter "exported";
  recordedModule.home.sessionPath = [ "uo-recorded" ];
  exportedModule.home.sessionPath = [ "uo-exported" ];

  # a source whose homes are built by the library's own builder
  recSource =
    {
      dir ? treeA,
      users ? [ "ub" ],
      overlays ? [ ],
      homeModules ? [ ],
      exported ? { },
    }:
    {
      outPath = toString dir;
      inputs = sourceInputs;
      homeConfigurations = myLib.buildHomeConfigurations {
        inputs = sourceInputs // {
          self = {
            outPath = toString dir;
          };
        };
        inherit
          system
          users
          overlays
          homeModules
          ;
        rootPath = dir;
        traceDiscoveredUsers = false;
      };
    }
    // exported;

  probeModule =
    { pkgs, config, ... }:
    {
      home.sessionVariables.UO_PKG = pkgs.uoPkg or "absent";
      home.sessionVariables.UO_COUNT = toString (pkgs.uoCount or 0);
      home.sessionVariables.REC_INPUT = pkgs.recFromInput or "absent";
      home.sessionVariables.UO_PATH = lib.concatStringsSep "," (
        lib.filter (lib.hasPrefix "uo-") config.home.sessionPath
      );
    };

  host =
    {
      loginFlakeRef,
      users,
      extra ? { },
    }:
    myLib.mkNixosSystem (
      {
        inputs = inputs // {
          uoConsumerOnly = {
            outPath = "/nix/store/rec-consumer";
          };
        };
        inherit system users;
        loginFlakeRef = if builtins.isList loginFlakeRef then loginFlakeRef else [ loginFlakeRef ];
        hostname = "rec-host";
        loginHomes = [ ];
        rootPath = consumerDir;
        traceDiscoveredUsers = false;
        homeModules = [ probeModule ];
        specialArgs.userArg = "host";
      }
      // extra
    );

  rawVars = h: u: h.config.home-manager.users.${u}.home.sessionVariables;
  # a missing variable reads "absent": a regression is a named failure, not
  # an uncatchable missing-attribute error
  vars =
    h: u:
    lib.genAttrs [
      "UO_PKG"
      "UO_COUNT"
      "UO_MODULE"
      "REC_INPUT"
      "REC_ROOT"
      "UO_PATH"
    ] (n: (rawVars h u).${n} or "absent");
  is = want: got: if got == want then true else "expected `${want}`, got `${got}`";
  recWarnings = h: lib.filter (lib.hasInfix "recorded") h.config.warnings;
  sharedWarnings = h: lib.filter (lib.hasInfix "overlays of the source's inputs") h.config.warnings;

  homeOf = src: u: src.homeConfigurations.${u};
in
{
  # -- what is recorded -----------------------------------------------------------

  rec-record-holds-exactly-the-builder-arguments =
    let
      home = homeOf (recSource {
        overlays = [ recordedOverlay ];
        homeModules = [ recordedModule ];
      }) "ub";
      r = home.config.nixpkgsLibExtensions;
    in
    # the input's auto-collected overlay and the library's own modules are not in it
    lib.length (r.sourceOverlays or [ ]) == 1 && (r.sourceHomeModules or [ ]) == [ recordedModule ];

  rec-record-is-read-only =
    let
      declared =
        (homeOf (recSource { overlays = [ recordedOverlay ]; }) "ub")
        .options.nixpkgsLibExtensions.sourceOverlays or { };
      redefined = homeOf (recSource {
        homeModules = [ { nixpkgsLibExtensions.sourceOverlays = [ ]; } ];
      }) "ub";
    in
    (declared.readOnly or false)
    && !(builtins.tryEval (
      builtins.deepSeq (redefined.config.nixpkgsLibExtensions.sourceOverlays or [ ]) true
    )).success;

  rec-record-does-not-change-the-activation-derivation =
    let
      home = o: homeOf (recSource { overlays = [ o ]; }) "ub";
      drv = o: (home o).activationPackage.drvPath;
    in
    # two different recorded functions of the same effect: same derivation
    lib.length ((home (final: prev: { })).config.nixpkgsLibExtensions.sourceOverlays or [ ]) == 1
    && drv (final: prev: { }) == drv (final: prev: { });

  # -- applied on a host ---------------------------------------------------------

  rec-recorded-overlay-and-module-reach-source-user-only =
    let
      h = host {
        loginFlakeRef = recSource {
          overlays = [ recordedOverlay ];
          homeModules = [ recordedModule ];
        };
        users = [
          "ub"
          "uy"
        ];
      };
    in
    is "recorded|1|uo-recorded|absent||false" (
      let
        v = vars h "ub";
        o = vars h "uy";
      in
      "${v.UO_PKG}|${v.UO_COUNT}|${v.UO_PATH}|${o.UO_PKG}|${o.UO_PATH}|${
        lib.boolToString (h.pkgs ? uoPkg)
      }"
    );

  rec-recorded-path-module-gets-the-sources-rootpath =
    is "tree-userovr-a"
      (vars (host {
        loginFlakeRef = recSource { homeModules = [ (treeA + "/rec-module.nix") ]; };
        users = [ "ub" ];
      }) "ub").REC_ROOT;

  rec-input-overlays-still-reach-the-source-user =
    is "input"
      (vars (host {
        loginFlakeRef = recSource { overlays = [ recordedOverlay ]; };
        users = [ "ub" ];
      }) "ub").REC_INPUT;

  rec-per-user-defaults-are-recorded-and-applied-once =
    let
      h = host {
        loginFlakeRef = recSource {
          users = [
            "ua"
            "ub"
          ];
          overlays = [ recordedOverlay ];
        };
        users = [
          "ua"
          "ub"
        ];
      };
      a = vars h "ua";
      b = vars h "ub";
    in
    # ua's file replaced the call-level overlays in the source's own build, so
    # that is what was recorded; the host does not add the file's again
    is "user|1|yes|uo-user|recorded|1|absent"
      "${a.UO_PKG}|${a.UO_COUNT}|${a.UO_MODULE}|${a.UO_PATH}|${b.UO_PKG}|${b.UO_COUNT}|${b.UO_MODULE}";

  # -- recorded vs exported ----------------------------------------------------------

  rec-recorded-wins-over-exported-never-both =
    let
      h = host {
        loginFlakeRef = recSource {
          overlays = [ recordedOverlay ];
          homeModules = [ recordedModule ];
          exported = {
            overlays.default = exportedOverlay;
            homeModules.default = exportedModule;
          };
        };
        users = [ "ub" ];
      };
      v = vars h "ub";
    in
    is "recorded|1|uo-recorded" "${v.UO_PKG}|${v.UO_COUNT}|${v.UO_PATH}";

  rec-exported-applies-when-nothing-is-recorded =
    let
      h = host {
        loginFlakeRef = recSource {
          exported = {
            overlays.default = exportedOverlay;
            homeModules.default = exportedModule;
          };
        };
        users = [ "ub" ];
      };
      v = vars h "ub";
    in
    is "exported|1|uo-exported" "${v.UO_PKG}|${v.UO_COUNT}|${v.UO_PATH}";

  rec-wrapper-can-switch-the-recorded-ones-off =
    let
      h = host {
        loginFlakeRef = {
          source = recSource {
            overlays = [ recordedOverlay ];
            homeModules = [ recordedModule ];
          };
          inputContributions.self = {
            overlays = null;
            homeModules = null;
          };
        };
        users = [ "ub" ];
      };
      v = vars h "ub";
    in
    is "absent|" "${v.UO_PKG}|${v.UO_PATH}";

  rec-explicit-wrapper-selection-picks-the-exported-entries =
    let
      h = host {
        loginFlakeRef = {
          source = recSource {
            overlays = [ recordedOverlay ];
            exported.overlays.default = exportedOverlay;
          };
          inputContributions.self.overlays = [ "default" ];
        };
        users = [ "ub" ];
      };
    in
    is "exported|1" "${(vars h "ub").UO_PKG}|${(vars h "ub").UO_COUNT}";

  # the consumer collects the source's exported overlay host-wide as before; the
  # recorded ones are still added for the source's users (a different overlay
  # here, so nothing is applied twice)
  rec-source-that-is-also-a-consumer-input-still-gets-its-record =
    let
      s = recSource {
        overlays = [ recordedOverlay ];
        exported.overlays.default = final: prev: { recExported = "yes"; };
      };
      h = host {
        loginFlakeRef = s;
        users = [ "ub" ];
        extra.inputs = inputs // {
          srcflake = s;
        };
      };
    in
    is "recorded|1|yes" "${(vars h "ub").UO_PKG}|${(vars h "ub").UO_COUNT}|${h.pkgs.recExported or "absent"}";

  # -- shared mode -----------------------------------------------------------------

  rec-shared-mode-skips-recorded-overlays-keeps-modules-and-names-them =
    let
      h = host {
        loginFlakeRef = {
          source = recSource {
            overlays = [ recordedOverlay ];
            homeModules = [ recordedModule ];
          };
          sourceOverlayMode = "shared";
        };
        users = [ "ub" ];
      };
      v = vars h "ub";
    in
    is "absent|uo-recorded|1" "${v.UO_PKG}|${v.UO_PATH}|${toString (lib.length (recWarnings h))}";

  # -- no record: the exported route ---------------------------------------------------

  rec-hand-rolled-home-falls-back-to-exported-without-warning =
    let
      built = inputs.home-manager.lib.homeManagerConfiguration {
        pkgs = inputs.nixpkgs.legacyPackages.${system};
        modules = [
          {
            home.username = "ub";
            home.homeDirectory = "/home/ub";
            home.stateVersion = "24.05";
          }
        ];
      };
      h = host {
        loginFlakeRef = {
          outPath = toString treeA;
          inputs = sourceInputs;
          homeConfigurations.ub = built;
          overlays.default = exportedOverlay;
          homeModules.default = exportedModule;
        };
        users = [ "ub" ];
      };
      v = vars h "ub";
    in
    is "exported|1|uo-exported|0" "${v.UO_PKG}|${v.UO_COUNT}|${v.UO_PATH}|${toString (lib.length (recWarnings h))}";

  rec-home-from-an-older-library-falls-back-to-exported =
    let
      # a namespace without the record options, like an older library's
      built = inputs.home-manager.lib.homeManagerConfiguration {
        pkgs = inputs.nixpkgs.legacyPackages.${system};
        modules = [
          {
            options.nixpkgsLibExtensions.hostname = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            config = {
              home.username = "ub";
              home.homeDirectory = "/home/ub";
              home.stateVersion = "24.05";
            };
          }
        ];
      };
      h = host {
        loginFlakeRef = {
          outPath = toString treeA;
          inputs = sourceInputs;
          homeConfigurations.ub = built;
          overlays.default = exportedOverlay;
        };
        users = [ "ub" ];
      };
    in
    is "exported|1" "${(vars h "ub").UO_PKG}|${(vars h "ub").UO_COUNT}";

  # -- two sources ---------------------------------------------------------------------------

  rec-two-sources-each-get-their-own-record =
    let
      srcB = recSource {
        dir = treeB;
        users = [ "ben" ];
        overlays = [ (counter "from-b") ];
      };
      h = host {
        loginFlakeRef = [
          (recSource { overlays = [ (counter "from-a") ]; })
          srcB
        ];
        users = [
          "ub"
          "ben"
        ];
      };
    in
    is "from-a|from-b" "${(vars h "ub").UO_PKG}|${(vars h "ben").UO_PKG}";

  # -- the consumer-built standalone path ---------------------------------------------------------

  rec-standalone-mkhomeconfiguration-applies-the-record =
    let
      home =
        (myLib.mkHomeConfiguration {
          inputs = inputs // {
            uoConsumerOnly = {
              outPath = "/nix/store/rec-consumer";
            };
          };
          inherit system;
          username = "ub";
          loginFlakeRef = [
            (recSource {
              overlays = [ recordedOverlay ];
              homeModules = [ recordedModule ];
            })
          ];
          rootPath = consumerDir;
          traceDiscoveredUsers = false;
          homeModules = [ probeModule ];
          specialArgs.userArg = "host";
        }).config.home.sessionVariables;
    in
    is "recorded|1|uo-recorded" "${home.UO_PKG}|${home.UO_COUNT}|${home.UO_PATH}";

  rec-standalone-build-with-user-defaults-applies-them-once =
    let
      home =
        (myLib.buildHomeConfigurations {
          inputs = inputs // {
            uoConsumerOnly = {
              outPath = "/nix/store/rec-consumer";
            };
          };
          inherit system;
          loginFlakeRef = [
            (recSource {
              users = [ "ua" ];
              overlays = [ recordedOverlay ];
            })
          ];
          rootPath = consumerDir;
          users = [ "ua" ];
          traceDiscoveredUsers = false;
        }).ua.config.home.sessionVariables;
    in
    # ua's file overlay is in the record AND merged by the consumer's own
    # per-user read: it must come out once
    is "user|1" "${home.UOH_PKG or "absent"}|${home.UOH_COUNT or "absent"}";
}
