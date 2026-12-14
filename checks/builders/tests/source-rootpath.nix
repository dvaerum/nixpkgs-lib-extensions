# The `rootPath` a `loginFlakeRef` flake source's own files see: the source's
# own tree, never the consumer's. Fixtures: tree-rootpath-{a,b} are sources, each
# with a `marker/` reachable only through its own `rootPath`;
# tree-rootpath-consumer has the same `marker/` names with different
# values, so using the wrong tree shows up as a wrong value.
{
  myLib,
  inputs,
  system,
  mkProbeSystem,
  fixturesDir,
  ...
}:
let
  treeA = fixturesDir + "/tree-rootpath-a";
  treeB = fixturesDir + "/tree-rootpath-b";
  consumerDir = fixturesDir + "/tree-rootpath-consumer";

  flakeValue = dir: { outPath = toString dir; };
  sourceA = flakeValue treeA;
  sourceB = flakeValue treeB;

  host =
    {
      loginFlakeRef,
      users,
    }:
    mkProbeSystem {
      inherit
        inputs
        system
        users
        loginFlakeRef
        ;
      hostname = "default-rootpath-probe";
      loginHomes = [ ];
      rootPath = consumerDir;
      traceDiscoveredUsers = false;
    };

  marker = h: u: h.config.home-manager.users.${u}.home.sessionVariables.TREE_MARKER;

  standalone =
    loginFlakeRef: username:
    (myLib.mkHomeConfiguration {
      inherit
        inputs
        system
        loginFlakeRef
        username
        ;
      rootPath = consumerDir;
      traceDiscoveredUsers = false;
    }).config.home.sessionVariables.TREE_MARKER;

  defaultsMarker =
    loginFlakeRef: username:
    (myLib.buildHomeConfigurations {
      inherit inputs system loginFlakeRef;
      users = [ username ];
      rootPath = consumerDir;
      traceDiscoveredUsers = false;
    }).${username}.config.home.sessionVariables.TREE_DEFAULTS_MARKER;

  trustedHost =
    loginFlakeRef:
    host {
      loginFlakeRef = {
        source = loginFlakeRef;
        allowNixosConfig = true;
      };
      users = [ "ana" ];
    };
in
{
  lcr-system-managed-home-uses-source-rootpath =
    marker (host {
      loginFlakeRef = sourceA;
      users = [ "ana" ];
    }) "ana" == "tree-a";

  lcr-standalone-home-uses-source-rootpath = standalone sourceA "ana" == "tree-a";

  lcr-configuration-nix-uses-source-rootpath =
    (trustedHost sourceA).config.users.groups ? tree-a-nixos-marker;

  lcr-configuration-nix-not-given-consumer-rootpath =
    !((trustedHost sourceA).config.users.groups ? consumer-nixos-marker);

  lcr-defaults-nix-uses-source-rootpath = defaultsMarker sourceA "ana" == "tree-a";

  lcr-untrusted-source-uses-source-rootpath =
    marker (host {
      loginFlakeRef = [ sourceA ];
      users = [ "ana" ];
    }) "ana" == "tree-a";

  lcr-two-sources-each-use-their-own-rootpath =
    let
      h = host {
        loginFlakeRef = [
          sourceA
          sourceB
        ];
        users = [
          "ana"
          "ben"
        ];
      };
    in
    marker h "ana" == "tree-a" && marker h "ben" == "tree-b";

  lcr-consumer-own-user-keeps-consumer-rootpath =
    let
      h = host {
        loginFlakeRef = [ sourceA ];
        users = [
          "ana"
          "cora"
        ];
      };
    in
    marker h "cora" == "consumer" && marker h "ana" == "tree-a";

  # A plain path is not a flake value: nothing says it is the root of its
  # own tree, so its files keep the consumer's rootPath.
  lcr-path-source-keeps-consumer-rootpath =
    marker (host {
      loginFlakeRef = [ treeA ];
      users = [ "ana" ];
    }) "ana" == "consumer";
}
