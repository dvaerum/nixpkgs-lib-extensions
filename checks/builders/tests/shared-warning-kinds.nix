# In `sourceOverlayMode = "shared"` a source user's overlays are not applied,
# and the warning says so: it names only the kinds of overlay that were really
# dropped for that user (the source's standard output `overlays.default`, the
# overlays of the source's inputs, the user's own `_defaults.nix`, or those
# recorded from the source's own builder call), and nothing is said when no
# kind applies. Fixture: tree-swk-source (pa has no `_defaults.nix`, pd has
# one with an overlay); every source is a plain value, no record, except
# the library-built one.
{
  lib,
  myLib,
  inputs,
  system,
  fixturesDir,
  ...
}:
let
  dir = fixturesDir + "/tree-swk-source";
  consumerDir = fixturesDir + "/tree-userovr-consumer";

  inputOverlay = final: prev: { swkFromInput = "yes"; };
  outputOverlay = final: prev: { swkFromOutput = "yes"; };
  recordedOverlay = final: prev: { swkRecorded = "yes"; };

  withInputOverlay = inputs // {
    swkInput = {
      outPath = "/nix/store/swk-input";
      overlays.default = inputOverlay;
    };
  };

  source =
    {
      fromInput ? false,
      fromOutput ? false,
    }:
    {
      outPath = toString dir;
      inputs = if fromInput then withInputOverlay else inputs;
    }
    // lib.optionalAttrs fromOutput { overlays.default = outputOverlay; };

  recordedSource = {
    outPath = toString dir;
    inherit inputs;
    homeConfigurations = myLib.buildHomeConfigurations {
      inputs = inputs // {
        self.outPath = toString dir;
      };
      inherit system;
      users = [ "pa" ];
      overlays = [ recordedOverlay ];
      traceDiscoveredUsers = false;
    };
  };

  warningsOf =
    loginFlakeRef: user:
    lib.filter (lib.hasInfix "comes from a loginFlakeRef source whose overlays") (
      (myLib.mkNixosSystem {
        inherit inputs system loginFlakeRef;
        users = [ user ];
        hostname = "swk-host";
        rootPath = consumerDir;
        loginHomes = [ ];
        sourceOverlayMode = "shared";
        traceDiscoveredUsers = false;
      }).config.warnings
    );

  # one warning naming exactly these kinds
  names =
    ws: want:
    let
      kinds = {
        output = "its standard output `overlays.default`";
        inputs = "the overlays of the source's inputs";
        defaults = "the overlays set in users/";
        recorded = "recorded from the source's own builder call";
      };
      mentioned = lib.filterAttrs (_: text: lib.length ws == 1 && lib.hasInfix text (lib.head ws)) kinds;
    in
    if lib.attrNames mentioned == lib.sort lib.lessThan want then
      true
    else
      "expected kinds ${builtins.toJSON want}, got ${builtins.toJSON (lib.attrNames mentioned)} in ${builtins.toJSON ws}";
in
{
  swk-only-input-overlays-names-only-those = names (warningsOf (source { fromInput = true; }) "pa") [
    "inputs"
  ];

  swk-only-own-overlays-default-names-only-it = names (warningsOf (source {
    fromOutput = true;
  }) "pa") [ "output" ];

  swk-only-users-defaults-overlays-names-only-them = names (warningsOf (source { }) "pd") [
    "defaults"
  ];

  swk-only-recorded-overlays-names-only-them = names (warningsOf recordedSource "pa") [ "recorded" ];

  swk-all-kinds-name-all-of-them =
    names
      (warningsOf (source {
        fromInput = true;
        fromOutput = true;
      }) "pd")
      [
        "inputs"
        "output"
        "defaults"
      ];

  swk-no-overlays-no-warning = warningsOf (source { }) "pa" == [ ];
}
