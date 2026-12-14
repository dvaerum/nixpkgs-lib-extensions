# A source whose homes are built by home-manager's own `homeManagerConfiguration`
# (not this library's builder) has no record of what was passed to it. What it
# still brings, and what it does not, is the "Limits: a source built with plain
# home-manager" table in docs/getting-started.md.
# Fixtures: tree-plain-source (users pa, pd, pq; pd has a _defaults.nix),
# tree-plain-nousers (no users/ at all), tree-userovr-consumer (uy, uz, ur).
{
  lib,
  myLib,
  inputs,
  system,
  fixturesDir,
  ...
}:
let
  src = fixturesDir + "/tree-plain-source";
  noUsers = fixturesDir + "/tree-plain-nousers";
  consumerDir = fixturesDir + "/tree-userovr-consumer";
  pkgs0 = inputs.nixpkgs.legacyPackages.${system};

  sourceInputs = inputs // {
    pxInput = {
      outPath = "/nix/store/px-input";
      marker = "from-input";
      overlays.default = final: prev: { pxFromInput = "yes"; };
      homeModules.default.home.sessionPath = [ "px-input" ];
    };
  };
  builderOverlay = final: prev: { pxBuilder = "yes"; };
  exportedOverlay = final: prev: { pxExported = "yes"; };
  builderModule.home.sessionPath = [ "px-builder" ];
  exportedModule.home.sessionPath = [ "px-exported" ];

  # plain home-manager, with an overlay and a module given ONLY to its own call
  plain =
    user: extraSpecialArgs:
    inputs.home-manager.lib.homeManagerConfiguration {
      pkgs = pkgs0.appendOverlays [ builderOverlay ];
      inherit extraSpecialArgs;
      modules = [
        {
          home.username = user;
          home.homeDirectory = "/home/${user}";
          home.stateVersion = "24.05";
        }
        builderModule
      ];
    };

  source =
    dir: homes: exported:
    {
      outPath = toString dir;
      inputs = sourceInputs;
      homeConfigurations = homes;
    }
    // exported;

  probe =
    { pkgs, config, ... }:
    {
      home.sessionVariables.PX_PKGS =
        lib.concatStringsSep "," (
          lib.filter (n: pkgs ? ${n}) [
            "pxBuilder"
            "pxExported"
            "pxFromInput"
            "pxDefaults"
          ]
        )
        + "|"
        + toString (pkgs.pxCount or 0);
      home.sessionVariables.PX_PATH = lib.concatStringsSep "," (
        lib.filter (lib.hasPrefix "px-") config.home.sessionPath
      );
    };

  host =
    {
      loginFlakeRef,
      users ? null,
      loginHomes ? [ ],
    }:
    myLib.mkNixosSystem (
      {
        inherit inputs system loginHomes;
        inherit loginFlakeRef;
        hostname = "px-host";
        rootPath = consumerDir;
        traceDiscoveredUsers = false;
        homeModules = [ probe ];
      }
      // lib.optionalAttrs (users != null) { inherit users; }
    );

  vars =
    h: u:
    let
      v = h.config.home-manager.users.${u}.home.sessionVariables;
    in
    lib.concatStringsSep "|" (
      map (n: v.${n} or "absent") [
        "PX_ROOT"
        "PX_INPUTS"
        "PX_ARG"
        "PX_MODULES_PATH"
        "PX_PKGS"
        "PX_PATH"
      ]
    );
  is = want: got: if got == want then true else "expected `${want}`, got `${got}`";

  recoveredArgs = {
    probeArg = "recovered";
    modulesPath = "/recovered-bad";
    username = "reserved";
  };
  bootstrapExecStart =
    h: h.config.systemd.user.services.home-manager-bootstrap.serviceConfig.ExecStart;
in
{
  # -- what the flake value brings, with no record ---------------------------------

  plain-built-source-brings-rootpath-inputs-input-modules-and-specialargs =
    is "tree-plain-source|from-input|recovered|ok|pxFromInput|0|px-input"
      (
        vars (host {
          loginFlakeRef = source src { pa = plain "pa" recoveredArgs; } { };
          users = [ "pa" ];
        }) "pa"
      );

  plain-built-source-builder-level-overlays-and-modules-do-not-reach-the-host =
    let
      v = vars (host {
        loginFlakeRef = source src { pa = plain "pa" recoveredArgs; } { };
        users = [ "pa" ];
      }) "pa";
    in
    !(lib.hasInfix "pxBuilder" v) && !(lib.hasInfix "px-builder" v);

  plain-built-source-exported-outputs-reach-the-host =
    is "tree-plain-source|from-input|recovered|ok|pxExported,pxFromInput|0|px-exported,px-input"
      (
        vars (host {
          loginFlakeRef = source src { pa = plain "pa" recoveredArgs; } {
            homeModules.default = exportedModule;
            overlays.default = exportedOverlay;
          };
          users = [ "pa" ];
        }) "pa"
      );

  # -- the source's own _defaults.nix is read from its users tree --------------------

  plain-built-source-user-defaults-apply-once-on-the-host =
    let
      v = vars (host {
        loginFlakeRef = source src { pd = plain "pd" { probeArg = "recovered"; }; } { };
        users = [ "pd" ];
      }) "pd";
    in
    # modules, overlays (once) and specialArgs (over the recovered ones)
    is "absent|absent|from-defaults|absent|pxFromInput,pxDefaults|1|px-defaults,px-input" v;

  # -- discovery is by layout --------------------------------------------------------

  source-with-homeconfigurations-but-no-users-tree-adds-no-users =
    let
      h = host {
        loginFlakeRef = [ (source noUsers { zz = plain "zz" { }; } { }) ];
      };
    in
    lib.attrNames h.config.home-manager.users == [
      "ur"
      "uy"
      "uz"
    ];

  # -- the loginHomes route for a plain-built source -----------------------------------

  plain-built-login-home-is-bootstrapped-from-its-own-output =
    lib.hasInfix ''"--user-attrs" "pq=pq"''
      (
        bootstrapExecStart (host {
          loginFlakeRef = source src { pq = plain "pq" { }; } { };
          users = [ "pq" ];
          loginHomes = [ "pq" ];
        })
      );

  plain-built-login-home-needs-a-users-tree-entry =
    !(builtins.tryEval (
      builtins.deepSeq (bootstrapExecStart (host {
        loginFlakeRef = source noUsers { zz = plain "zz" { }; } { };
        users = [ "zz" ];
        loginHomes = [ "zz" ];
      })) true
    )).success;

  plain-built-login-home-needs-an-output-for-the-user =
    !(builtins.tryEval (
      builtins.deepSeq (bootstrapExecStart (host {
        loginFlakeRef = source src { other = plain "other" { }; } { };
        users = [ "pq" ];
        loginHomes = [ "pq" ];
      })) true
    )).success;

  plain-built-login-home-with-a-list-loginflakeref-throws =
    !(builtins.tryEval (
      builtins.deepSeq (bootstrapExecStart (host {
        loginFlakeRef = [ (source src { pq = plain "pq" { }; } { }) ];
        users = [ "pq" ];
        loginHomes = [ "pq" ];
      })) true
    )).success;
}
