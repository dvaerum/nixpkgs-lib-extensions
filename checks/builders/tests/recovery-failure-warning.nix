# What a source's home yields to the consumer (its recovered specialArgs, the
# record of its builder arguments) is read under `tryEval`, so a home that
# throws there degrades to "nothing recovered". That used to show up only
# later as an unrelated missing-argument error; now one warning says that the
# recovery failed and for which source and user. A throw's message is not
# readable under `tryEval`, so the warning says so. Silenced with
# `warnDroppedFromSource = false;`. Fixture: tree-swk-source (pa, pd).
{
  lib,
  myLib,
  sharedInternal,
  inputs,
  system,
  fixturesDir,
  ...
}:
let
  dir = fixturesDir + "/tree-swk-source";
  consumerDir = fixturesDir + "/tree-userovr-consumer";
  pkgs0 = inputs.nixpkgs.legacyPackages.${system};

  goodHome = inputs.home-manager.lib.homeManagerConfiguration {
    pkgs = pkgs0;
    modules = [
      {
        home.username = "pa";
        home.homeDirectory = "/home/pa";
        home.stateVersion = "24.05";
      }
    ];
  };
  # a home whose specialArgs cannot be read
  brokenSpecialArgs = {
    _module.specialArgs = throw "boom";
    options = { };
  };
  # a home that declares the record option but cannot give its default
  brokenRecord = {
    _module.specialArgs = { };
    pkgs = pkgs0;
    options.nixpkgsLibExtensions = {
      sourceOverlays.default = throw "boom";
      sourceHomeModules.default = [ ];
    };
  };

  source = homes: {
    outPath = toString dir;
    inherit inputs;
    homeConfigurations = homes;
  };

  warnings =
    loginFlakeRef:
    lib.filter (lib.hasInfix "could not be recovered") (
      (myLib.mkNixosSystem {
        inherit inputs system loginFlakeRef;
        users = [ "pa" ];
        hostname = "rf-host";
        rootPath = consumerDir;
        loginHomes = [ ];
        traceDiscoveredUsers = false;
      }).config.warnings
    );
in
{
  rfw-unreadable-specialargs-warns-once-naming-source-and-home =
    let
      w = warnings (source {
        pa = brokenSpecialArgs;
      });
    in
    lib.length w == 1
    && lib.hasInfix "host `rf-host`" (lib.head w)
    && lib.hasInfix "the specialArgs" (lib.head w)
    && lib.hasInfix "`homeConfigurations.pa`" (lib.head w)
    && lib.hasInfix (toString dir) (lib.head w)
    && lib.hasInfix "cannot be shown" (lib.head w);

  rfw-unreadable-record-warns = lib.any (lib.hasInfix "the record of its builder arguments") (
    warnings (source {
      pa = brokenRecord;
    })
  );

  rfw-warning-is-silenced-per-source =
    warnings {
      source = source { pa = brokenSpecialArgs; };
      warnDroppedFromSource = false;
    } == [ ];

  rfw-healthy-home-no-warning =
    warnings (source {
      pa = goodHome;
    }) == [ ];

  rfw-no-homeconfigurations-no-warning =
    warnings {
      outPath = toString dir;
      inherit inputs;
    } == [ ];

  rfw-home-of-another-user-is-not-read =
    warnings (source {
      other = brokenSpecialArgs;
    }) == [ ];
}
