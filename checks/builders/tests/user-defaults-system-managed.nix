# `users/<u>/_defaults.nix` (and its `hosts/<h>/_defaults.nix` layer) shapes a
# SYSTEM-managed home too, for that user only: `homeModules` after the
# source-level modules, `overlays` last in the one private-pkgs
# `appendOverlays`, `specialArgs` over the recovered ones. The keys only the
# host decides (`system`, `nixpkgsConfig`, `allowedUnfreePackages`,
# `permittedInsecurePackages`) warn once per source user. Fixtures:
# tree-userovr-a (source; users ua, ub, uc, ud, ue) and tree-userovr-consumer
# (users uz, uy); every home reports what reached it.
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
  consumerDir = fixturesDir + "/tree-userovr-consumer";

  markerInput = {
    outPath = "/nix/store/uds-onlyA";
    marker = "a";
  };
  sourceInputs = inputs // {
    uoOnlyA = markerInput;
  };

  # a flake value; `own` adds the source's own homeModules.default/overlays.default
  source =
    {
      own ? false,
      extra ? { },
    }:
    {
      outPath = toString treeA;
      inputs = sourceInputs;
    }
    // lib.optionalAttrs own {
      homeModules.default.home.sessionPath = [ "uo-source" ];
      overlays.default = final: prev: {
        uoPkg = "source";
        uoCount = (prev.uoCount or 0) + 1;
      };
    }
    // extra;
  srcA = source { };

  probeModule =
    { pkgs, config, ... }:
    {
      home.sessionVariables.UO_PKG = pkgs.uoPkg or "absent";
      home.sessionVariables.UO_COUNT = toString (pkgs.uoCount or 0);
      home.sessionVariables.UO_SEEN = pkgs.uoSeen or "absent";
      home.sessionVariables.UO_FROM_INPUT = pkgs.uoFromInput or "absent";
      home.sessionVariables.UO_FROM_ROOT = pkgs.uoFromRoot or "absent";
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
            outPath = "/nix/store/uds-consumer";
          };
        };
        inherit system users;
        loginFlakeRef = if builtins.isList loginFlakeRef then loginFlakeRef else [ loginFlakeRef ];
        hostname = "uo-host";
        loginHomes = [ ];
        rootPath = consumerDir;
        traceDiscoveredUsers = false;
        homeModules = [ probeModule ];
        # the host's own value: the baseline a per-user `specialArgs` must beat
        specialArgs.userArg = "host";
      }
      // extra
    );

  rawVars = h: u: h.config.home-manager.users.${u}.home.sessionVariables;
  # a missing variable reads "absent" so a regression is a named failure,
  # not an uncatchable missing-attribute error
  # The module system's order for list definitions: `inOrder [ a b ]` is
  # what a list option shows for modules a, b (in that order).
  inOrder =
    xs:
    let
      probe =
        (lib.evalModules {
          modules = [
            { options.x = lib.mkOption { type = lib.types.listOf lib.types.str; }; }
            { x = [ "first" ]; }
            { x = [ "second" ]; }
          ];
        }).config.x;
    in
    if
      probe == [
        "first"
        "second"
      ]
    then
      xs
    else
      lib.reverseList xs;
  vars =
    h: u:
    lib.genAttrs [
      "UO_MODULE"
      "UO_ARG"
      "UO_IN_IMPORTS"
      "UO_PKG"
      "UO_COUNT"
      "UO_SEEN"
      "UO_FROM_INPUT"
      "UO_FROM_ROOT"
      "UO_ROOT"
      "UO_PATH"
      "UOH_PKG"
      "UOH_COUNT"
      "UOH_PATH"
    ] (n: (rawVars h u).${n} or "absent");
  # reports what it saw, so a regression is a named failure with the value
  is = want: got: if got == want then true else "expected `${want}`, got `${got}`";
  hostOwnedWarnings =
    h: lib.filter (lib.hasInfix "which a system-managed home cannot apply") h.config.warnings;
  sharedWarnings =
    h: lib.filter (lib.hasInfix "comes from a loginFlakeRef source whose overlays") h.config.warnings;
in
{
  # -- homeModules ------------------------------------------------------------

  uds-per-user-homemodule-reaches-that-user-only =
    let
      h = host {
        loginFlakeRef = srcA;
        users = [
          "ua"
          "ub"
        ];
      };
    in
    (vars h "ua").UO_MODULE == "yes" && (vars h "ub").UO_MODULE == "absent";

  uds-per-user-homemodule-comes-after-source-modules =
    let
      h = host {
        loginFlakeRef = source { own = true; };
        users = [ "ua" ];
      };
    in
    is (lib.concatStringsSep "," (inOrder [
      "uo-source"
      "uo-user"
    ])) (vars h "ua").UO_PATH;

  # -- overlays ---------------------------------------------------------------

  uds-per-user-overlay-is-private-and-applied-once =
    let
      h = host {
        loginFlakeRef = srcA;
        users = [
          "ua"
          "ub"
        ];
      };
    in
    (vars h "ua").UO_PKG == "user"
    && (vars h "ua").UO_COUNT == "1"
    && (vars h "ub").UO_PKG == "absent"
    && !(h.pkgs ? uoPkg);

  uds-per-user-overlay-comes-after-the-sources-own =
    let
      h = host {
        loginFlakeRef = source { own = true; };
        users = [ "ua" ];
      };
    in
    (vars h "ua").UO_PKG == "user"
    && (vars h "ua").UO_SEEN == "source"
    && (vars h "ua").UO_COUNT == "2";

  uds-user-without-file-gets-no-private-pkgs =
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
        u:
        lib.elem libraryFile
          (host {
            loginFlakeRef = srcA;
            users = [ u ];
            extra.homeModules = [
              probeModule
              pkgsDefinitions
            ];
          }).config.home-manager.users.${u}.nixpkgsLibExtensions.probePkgsDefinitions;
    in
    !(has "ub") && has "ua";

  # -- specialArgs ------------------------------------------------------------

  uds-per-user-specialargs-work-inside-imports-and-win-over-recovered =
    let
      built = inputs.home-manager.lib.homeManagerConfiguration {
        pkgs = inputs.nixpkgs.legacyPackages.${system};
        extraSpecialArgs.userArg = "recovered";
        modules = [
          {
            home.username = "ua";
            home.homeDirectory = "/home/ua";
            home.stateVersion = "24.05";
          }
        ];
      };
      h = host {
        loginFlakeRef = source { extra.homeConfigurations.ua = built; };
        users = [ "ua" ];
      };
    in
    (vars h "ua").UO_ARG == "from-defaults" && (vars h "ua").UO_IN_IMPORTS == "yes";

  # -- base file + hosts/<h> layer --------------------------------------------

  uds-host-layer-extra-adds-and-bare-key-replaces =
    let
      h = host {
        loginFlakeRef = srcA;
        users = [ "ue" ];
      };
    in
    is "${
      lib.concatStringsSep "," (inOrder [
        "uo-base"
        "uo-host-layer"
      ])
    }|host-layer" "${(vars h "ue").UO_PATH}|${(vars h "ue").UO_PKG}";

  # -- function form sees the SOURCE's rootPath and inputs ---------------------

  uds-function-form-defaults-see-the-sources-rootpath-and-inputs =
    let
      h = host {
        loginFlakeRef = srcA;
        users = [ "uc" ];
      };
    in
    (vars h "uc").UO_FROM_INPUT == "a" && (vars h "uc").UO_FROM_ROOT == "from-rootpath";

  uds-per-user-path-module-gets-the-sources-rootpath =
    is "tree-userovr-a"
      (vars (host {
        loginFlakeRef = srcA;
        users = [ "uc" ];
      }) "uc").UO_ROOT;

  uds-per-user-specialargs-may-not-redefine-reserved-names =
    !(builtins.tryEval (
      builtins.deepSeq (vars (host {
        loginFlakeRef = srcA;
        users = [ "uf" ];
      }) "uf") true
    )).success;

  # -- a consumer-tree user ----------------------------------------------------

  uds-consumer-tree-user-gets-its-own-defaults =
    let
      h = host {
        loginFlakeRef = srcA;
        users = [
          "uz"
          "uy"
        ];
      };
    in
    (vars h "uz").UO_MODULE == "yes"
    && (vars h "uz").UO_ARG == "from-consumer-defaults"
    && (vars h "uz").UO_PKG == "user"
    && (vars h "uz").UO_COUNT == "1"
    && (vars h "uz").UO_PATH == "uo-user"
    && (vars h "uy").UO_PKG == "absent"
    && !(h.pkgs ? uoPkg);

  # -- host-owned keys ----------------------------------------------------------

  uds-host-owned-keys-warn-once-per-user-naming-them =
    let
      h = host {
        loginFlakeRef = srcA;
        users = [
          "ud"
          "ub"
        ];
      };
      w = hostOwnedWarnings h;
    in
    lib.length w == 1
    && lib.all (s: lib.hasInfix s (lib.head w)) [
      "host `uo-host`"
      "users/ud/_defaults.nix"
      "`system`, `nixpkgsConfig`, `allowedUnfreePackages`, `permittedInsecurePackages`"
      "Unfree packages: the host decides"
    ]
    && !(lib.hasInfix "tags" (lib.head w))
    && !(lib.hasInfix "homeAutoUpgrade" (lib.head w));

  uds-host-owned-keys-warning-can-be-silenced =
    hostOwnedWarnings (host {
      loginFlakeRef = {
        source = srcA;
        warnDroppedFromSource = false;
      };
      users = [ "ud" ];
    }) == [ ];

  uds-consumer-tree-user-gets-no-host-owned-warning =
    hostOwnedWarnings (host {
      loginFlakeRef = srcA;
      users = [ "uz" ];
    }) == [ ];

  uds-ignored-keys-do-not-change-the-host =
    let
      h = host {
        loginFlakeRef = srcA;
        users = [ "ud" ];
      };
    in
    !(h.config.nixpkgs.config ? allowUnfreePredicate) && h.config.nixpkgsLibExtensions.tags == [ ];

  # -- shared mode ----------------------------------------------------------------

  uds-shared-mode-skips-user-overlay-keeps-modules-and-warns =
    let
      h = host {
        loginFlakeRef = {
          source = srcA;
          sourceOverlayMode = "shared";
        };
        users = [ "ua" ];
      };
    in
    (vars h "ua").UO_PKG == "absent"
    && (vars h "ua").UO_MODULE == "yes"
    && (vars h "ua").UO_ARG == "from-defaults"
    && lib.length (sharedWarnings h) == 1
    && lib.hasInfix "users/ua/_defaults.nix" (lib.head (sharedWarnings h))
    # only the user's own overlays apply here, so only they are named
    && !(lib.hasInfix "overlays of the source's inputs" (lib.head (sharedWarnings h)));

  uds-shared-mode-consumer-tree-user-warns-about-its-own-overlays =
    let
      h = host {
        loginFlakeRef = srcA;
        users = [
          "uz"
          "uy"
        ];
        extra.sourceOverlayMode = "shared";
      };
      w = lib.filter (lib.hasInfix "has `overlays` in users/") h.config.warnings;
    in
    (vars h "uz").UO_PKG == "absent"
    && (vars h "uz").UO_MODULE == "yes"
    && lib.length w == 1
    && lib.hasInfix "users/uz/_defaults.nix" (lib.head w);

  # -- one file, two mechanisms ----------------------------------------------------

  uds-standalone-and-system-managed-resolve-the-same-file-the-same-way =
    let
      h = host {
        loginFlakeRef = srcA;
        users = [ "ua" ];
      };
      standalone =
        (myLib.buildHomeConfigurations {
          inputs = inputs // {
            uoConsumerOnly = {
              outPath = "/nix/store/uds-consumer";
            };
          };
          inherit system;
          loginFlakeRef = [ srcA ];
          rootPath = consumerDir;
          users = [ "ua" ];
          traceDiscoveredUsers = false;
          homeModules = [ probeModule ];
          specialArgs.userArg = "host";
        }).ua.config.home.sessionVariables;
    in
    is "" (
      lib.concatStringsSep "; " (
        lib.filter (x: x != "") (
          map
            (
              n:
              if standalone.${n} or "absent" == (vars h "ua").${n} then
                ""
              else
                "${n}: standalone `${standalone.${n} or "absent"}`, host `${(vars h "ua").${n}}`"
            )
            [
              "UO_MODULE"
              "UO_ARG"
              "UO_IN_IMPORTS"
              "UOH_PKG"
              "UOH_COUNT"
              "UOH_PATH"
            ]
        )
      )
    );
}
