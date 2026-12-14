# Whose `specialArgs` win for a flake source's home.nix: the source's recovered
# ones (from its `homeConfigurations`) lose to the user's own `_defaults.nix`
# `specialArgs` -- the same in a system-managed home and a consumer-built
# standalone one, however the source was built. Fixtures: tree-spp-source
# (pe: `extra.specialArgs` in the base file; pf: base file, then a
# `hosts/spp-host` layer; pg: a reserved name), tree-plain-source (pd).
{
  lib,
  myLib,
  inputs,
  system,
  fixturesDir,
  ...
}:
let
  tree = fixturesDir + "/tree-spp-source";
  plainTree = fixturesDir + "/tree-plain-source";
  consumerDir = fixturesDir + "/tree-userovr-consumer";
  pkgs0 = inputs.nixpkgs.legacyPackages.${system};

  plain =
    user: extraSpecialArgs:
    inputs.home-manager.lib.homeManagerConfiguration {
      pkgs = pkgs0;
      inherit extraSpecialArgs;
      modules = [
        {
          home.username = user;
          home.homeDirectory = "/home/${user}";
          home.stateVersion = "24.05";
        }
      ];
    };
  recovered = {
    probeArg = "recovered";
  };

  source = dir: homes: {
    outPath = toString dir;
    inherit inputs;
    homeConfigurations = homes;
  };
  plainSource =
    dir: users:
    source dir (
      lib.genAttrs users (u: plain u recovered)
      // lib.genAttrs (map (u: "${u}@spp-host") users) (u: plain u recovered)
    );

  # the source built by this library: its record already holds the user's layers
  libBuilt =
    dir: users:
    source dir (
      myLib.buildHomeConfigurations {
        inherit inputs system users;
        rootPath = dir;
        specialArgs = recovered;
        traceDiscoveredUsers = false;
      }
    );

  host =
    loginFlakeRef: users:
    myLib.mkNixosSystem {
      inherit
        inputs
        system
        users
        loginFlakeRef
        ;
      hostname = "spp-host";
      rootPath = consumerDir;
      loginHomes = [ ];
      traceDiscoveredUsers = false;
    };
  onHost =
    loginFlakeRef: u:
    (host loginFlakeRef [ u ]).config.home-manager.users.${u}.home.sessionVariables.PX_ARG;

  standalone =
    loginFlakeRef: user: attr:
    (myLib.buildHomeConfigurations {
      inherit inputs system loginFlakeRef;
      users = [ user ];
      rootPath = consumerDir;
      traceDiscoveredUsers = false;
    }).${attr}.config.home.sessionVariables.PX_ARG;

  is = want: got: if got == want then true else "expected `${want}`, got `${got}`";
  throws = v: !(builtins.tryEval (builtins.deepSeq v true)).success;
in
{
  # -- a plain-built source: the user's layer wins over the recovered value --------

  spp-plain-source-host-path-defaults-win = is "from-defaults" (
    onHost (source plainTree { pd = plain "pd" recovered; }) "pd"
  );

  spp-plain-source-standalone-path-defaults-win = is "from-defaults" (
    standalone [ (source plainTree { pd = plain "pd" recovered; }) ] "pd" "pd"
  );

  spp-plain-source-extra-specialargs-win-host-path = is "extra-base" (
    onHost (plainSource tree [ "pe" ]) "pe"
  );

  spp-plain-source-extra-specialargs-win-standalone-path = is "extra-base" (
    standalone [ (plainSource tree [ "pe" ]) ] "pe" "pe"
  );

  spp-plain-source-host-layer-wins-host-path = is "host-layer" (
    onHost (plainSource tree [ "pf" ]) "pf"
  );

  spp-plain-source-host-layer-wins-standalone-path = is "host-layer" (
    standalone [ (plainSource tree [ "pf" ]) ] "pf" "pf@spp-host"
  );

  spp-plain-source-base-layer-wins-standalone-path = is "base" (
    standalone [ (plainSource tree [ "pf" ]) ] "pf" "pf"
  );

  # -- a source built by this library behaves as before ----------------------------

  spp-library-built-source-host-path-unchanged = is "from-defaults" (
    onHost (libBuilt plainTree [ "pd" ]) "pd"
  );

  spp-library-built-source-standalone-path-unchanged = is "from-defaults" (
    standalone [ (libBuilt plainTree [ "pd" ]) ] "pd" "pd"
  );

  # -- the reserved-name rule is unchanged -----------------------------------------
  # (not asserted for the standalone path: its message interpolates the null
  # hostname, so it dies with an uncatchable "cannot coerce null to a string")

  spp-reserved-name-in-user-specialargs-throws-host-path = throws (
    onHost (plainSource tree [ "pg" ]) "pg"
  );
}
