# `extra.<key>` in `users/<u>/_defaults.nix` ADDS to the builder call's value
# of that key; a bare key REPLACES it. Layers: the call < the base file < the
# `hosts/<h>` file, a bare key replacing everything below it and `extra`
# adding to what is there, at every layer. Fixtures: tree-userovr-a (users ug,
# uh, ui, uk, um, un, ul, ul2) and tree-userovr-consumer (ur); every home
# reports its sessionPath entries `ud-*` (sorted), `pkgs.udPkg`/`udCount`.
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
  userDefaultsLib = import ../../../lib/nixos/internal/user-defaults.nix {
    inherit lib;
    self = myLib;
  };

  callOverlay = final: prev: {
    udPkg = "call";
    udCount = (prev.udCount or 0) + 1;
  };
  callModule.home.sessionPath = [ "ud-call" ];
  callArgs = {
    overlays = [ callOverlay ];
    homeModules = [ callModule ];
    specialArgs.callArg = "c";
  };

  # the source's own builder call, standalone
  standalone =
    users:
    myLib.buildHomeConfigurations (
      {
        inherit inputs system users;
        rootPath = treeA;
        traceDiscoveredUsers = false;
      }
      // callArgs
    );
  planned =
    (myLib.buildConfigurations {
      _defaults = {
        inherit inputs system;
        rootPath = treeA;
        users = [
          "um"
          "un"
        ];
        loginHomes = [ ];
        traceDiscoveredUsers = false;
      }
      // callArgs;
      uo-host = { };
    }).homeConfigurations;
  plannedHostless =
    (myLib.buildConfigurations {
      _defaults = {
        inherit inputs system;
        rootPath = treeA;
        users = [ "ug" ];
        loginHomes = [ ];
        traceDiscoveredUsers = false;
      }
      // callArgs;
      uo-host = { };
    }).homeConfigurations;
  svars = home: home.config.home.sessionVariables;
  is = want: got: if got == want then true else "expected `${want}`, got `${got}`";
  summary = v: "${v.UDH_PATH or "absent"}|${v.UDH_PKG or "absent"}|${v.UDH_COUNT or "absent"}";

  # a source whose homes the library built (the record route) ...
  recSource = users: {
    outPath = toString treeA;
    inputs = inputs;
    homeConfigurations = standalone users;
  };
  # ... and one with no record, only the exported outputs (the fallback route)
  exportedSource = {
    outPath = toString treeA;
    inputs = inputs;
    overlays.default = callOverlay;
    homeModules.default = callModule;
  };
  host =
    loginFlakeRef: users:
    myLib.mkNixosSystem {
      inherit inputs system users;
      loginFlakeRef = [ loginFlakeRef ];
      hostname = "uo-host";
      loginHomes = [ ];
      rootPath = consumerDir;
      traceDiscoveredUsers = false;
      specialArgs.callArg = "c";
    };
  hvars = h: u: h.config.home-manager.users.${u}.home.sessionVariables;
in
{
  # -- standalone ----------------------------------------------------------------

  ude-base-extra-adds-to-the-call =
    let
      v = svars (standalone [ "ug" ]).ug;
    in
    is "ud-call,ud-extra|extra|2|c+e" "${summary v}|${v.UDH_ARGS or "absent"}";

  ude-planned-host-less-home-adds-to-the-call = is "ud-call,ud-extra|extra|2|c+e" (
    let
      v = svars plannedHostless.ug;
    in
    "${summary v}|${v.UDH_ARGS or "absent"}"
  );

  ude-bare-key-still-replaces-the-call = is "ud-bare|bare|1" (
    summary (svars (standalone [ "uh" ]).uh)
  );

  ude-bare-then-extra-in-the-base-file = is "ud-bare,ud-extra|call|1" (
    summary (svars (standalone [ "ui" ]).ui)
  );

  ude-function-form-file-can-use-extra = is "ud-call,ud-fn|call|1" (
    summary (svars (standalone [ "uk" ]).uk)
  );

  ude-host-layer-extra-stacks-on-call-and-base = is "ud-base,ud-call,ud-host|call|1" (
    summary (svars planned."um@uo-host")
  );

  ude-host-layer-bare-key-drops-the-base-extra-and-the-call = is "ud-host|call|1" (
    summary (svars planned."un@uo-host")
  );

  ude-consumer-tree-user-standalone =
    let
      v =
        (myLib.buildHomeConfigurations (
          {
            inherit inputs system;
            rootPath = consumerDir;
            users = [ "ur" ];
            traceDiscoveredUsers = false;
          }
          // callArgs
        )).ur.config.home.sessionVariables;
    in
    is "ud-call,ud-extra|extra|2" (summary v);

  # -- validation --------------------------------------------------------------------

  ude-scalar-key-under-extra-is-rejected-with-a-message =
    let
      msgs = userDefaultsLib.userDefaultsProblems userDefaultsLib.allowedUserDefaultsArgs false (
        treeA + "/users/ul/_defaults.nix"
      ) { extra.system = "x86_64-linux"; };
    in
    lib.length msgs == 1
    && lib.all (s: lib.hasInfix s (lib.head msgs)) [
      "users/ul/_defaults.nix"
      "`extra.system`"
      "scalar"
      "bare key"
    ]
    && !(lib.hasInfix "never a default" (lib.head msgs))
    && !(builtins.tryEval (standalone [ "ul" ]).ul.activationPackage.drvPath).success
    && !(builtins.tryEval (standalone [ "ul2" ]).ul2.activationPackage.drvPath).success;

  # account-kind detection reads the same file: `extra.isSystemUser` is
  # rejected there too, never silently ignored
  ude-extra-isSystemUser-is-rejected-by-account-kind-detection =
    !(builtins.tryEval (
      builtins.deepSeq
        (host {
          outPath = toString treeA;
          inherit inputs;
        } [ "ul2" ]).config.nixpkgsLibExtensions.systemUsers
        true
    )).success;

  ude-unknown-key-under-extra-is-rejected =
    let
      msgs = userDefaultsLib.userDefaultsProblems userDefaultsLib.allowedUserDefaultsArgs false (
        treeA + "/x"
      ) { extra.homeModulez = [ ]; };
    in
    lib.length msgs == 1 && lib.hasInfix "`extra.homeModulez`" (lib.head msgs);

  ude-list-and-attrset-keys-under-extra-are-accepted =
    userDefaultsLib.userDefaultsProblems userDefaultsLib.allowedUserDefaultsArgs false (treeA + "/x") {
      extra = {
        homeModules = [ ];
        overlays = [ ];
        specialArgs = { };
        tags = [ ];
        nixpkgsConfig = { };
        allowedUnfreePackages = [ ];
        permittedInsecurePackages = [ ];
      };
    } == [ ];

  # -- the host (system-managed) path: the S4 scenario ----------------------------------

  # the source's builder-level overlay/module (call) AND the user's `extra`,
  # through the record: once each
  ude-host-record-route-keeps-the-call-and-adds-the-extra-once =
    let
      v = hvars (host (recSource [ "ug" ]) [ "ug" ]) "ug";
    in
    is "ud-call,ud-extra|extra|2|c+e" "${summary v}|${v.UDH_ARGS or "absent"}";

  # no record: the exported outputs stand for the call, the user's `extra` is
  # applied from the file, once
  ude-host-fallback-route-keeps-the-exported-and-adds-the-extra-once =
    let
      v = hvars (host exportedSource [ "ug" ]) "ug";
    in
    is "ud-call,ud-extra|extra|2|c+e" "${summary v}|${v.UDH_ARGS or "absent"}";

  ude-host-bare-key-in-the-base-file-through-the-record-replaces = is "ud-bare|bare|1" (
    summary (hvars (host (recSource [ "uh" ]) [ "uh" ]) "uh")
  );

  ude-host-layer-on-a-host-extra-stacks-and-bare-replaces = is "ud-base,ud-host|absent|0|ud-host" (
    let
      h =
        host
          {
            outPath = toString treeA;
            inherit inputs;
          }
          [
            "um"
            "un"
          ];
      m = hvars h "um";
      n = hvars h "un";
    in
    "${m.UDH_PATH}|${m.UDH_PKG or "absent"}|${m.UDH_COUNT or "0"}|${n.UDH_PATH}"
  );

  ude-host-consumer-tree-user-gets-its-extra = is "ud-extra|extra|1" (
    summary (hvars (host exportedSource [ "ur" ]) "ur")
  );
}
