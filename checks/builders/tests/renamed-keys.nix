# `loginContextMode` -> `sourceOverlayMode` (a host-level builder argument AND a
# per-source key of the `{ source; ... }` loginFlakeRef wrapper) and
# `warnDroppedContext` -> `warnDroppedFromSource` (wrapper only). Only the new
# names exist: they work at every place, with the per-source value winning over
# the host's, and no deprecation warning appears. The old names are unknown
# names whose error says what they were renamed to. Fixture: tree-swk-source
# (user pd has an overlay in its `_defaults.nix`, which `scoped` applies and
# `shared` drops with a warning).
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

  source = {
    outPath = toString dir;
    inherit inputs;
  };
  wrapper = keys: { inherit source; } // keys;

  probe =
    { pkgs, ... }:
    {
      home.sessionVariables.RNK_PROBE = pkgs.swkDefaults or "absent";
    };

  common = {
    inherit inputs system;
    users = [ "pd" ];
    rootPath = consumerDir;
    loginHomes = [ ];
    traceDiscoveredUsers = false;
    homeModules = [ probe ];
  };

  # a host built directly
  direct =
    {
      hostArgs ? { },
      loginFlakeRef ? source,
    }:
    myLib.mkNixosSystem (
      common
      // {
        hostname = "rnk-host";
        inherit loginFlakeRef;
      }
      // hostArgs
    );

  # a host of a hosts attrset: `_defaults`, `_groups.g`, the entry and its `extra`
  fleet =
    {
      defaults ? { },
      group ? { },
      entry ? { },
      loginFlakeRef ? source,
    }:
    (myLib.buildNixosConfigurations (
      {
        _defaults = common // { inherit loginFlakeRef; } // defaults;
        rnk-host = {
          group = "g";
        }
        // entry;
      }
      // {
        _groups.g = group;
      }
    )).rnk-host;

  probeOf = h: h.config.home-manager.users.pd.home.sessionVariables.RNK_PROBE;
  deprecations = h: lib.filter (lib.hasInfix "deprecated") h.config.warnings;
  sharedWarnings =
    h: lib.filter (lib.hasInfix "comes from a loginFlakeRef source whose overlays") h.config.warnings;
  throws = v: !(builtins.tryEval (builtins.deepSeq v true)).success;

  # shared -> dropped (+ warning), scoped -> applied
  isShared = h: probeOf h == "absent";
  isScoped = h: probeOf h == "yes";

  msg = sharedInternal;
in
{
  # -- the new names, at every place the old ones worked ---------------------------

  rnk-new-host-argument-direct =
    isShared (direct {
      hostArgs.sourceOverlayMode = "shared";
    })
    && isScoped (direct {
      hostArgs.sourceOverlayMode = "scoped";
    });

  rnk-new-host-argument-in-defaults = isShared (fleet {
    defaults.sourceOverlayMode = "shared";
  });
  rnk-new-host-argument-in-group = isShared (fleet {
    group.sourceOverlayMode = "shared";
  });
  rnk-new-host-argument-in-host-entry = isShared (fleet {
    entry.sourceOverlayMode = "shared";
  });
  rnk-new-host-argument-in-host-extra = isShared (fleet {
    entry.extra.sourceOverlayMode = "shared";
  });

  rnk-new-wrapper-key-sets-the-mode-and-the-warning-key-silences =
    let
      h = direct {
        loginFlakeRef = wrapper { sourceOverlayMode = "shared"; };
      };
      quiet = direct {
        loginFlakeRef = wrapper {
          sourceOverlayMode = "shared";
          warnDroppedFromSource = false;
        };
      };
    in
    isShared h && lib.length (sharedWarnings h) == 1 && isShared quiet && sharedWarnings quiet == [ ];

  rnk-new-names-emit-no-deprecation-warning =
    deprecations (direct {
      hostArgs.sourceOverlayMode = "shared";
      loginFlakeRef = wrapper {
        sourceOverlayMode = "shared";
        warnDroppedFromSource = true;
      };
    }) == [ ]
    &&
      deprecations (fleet {
        defaults.sourceOverlayMode = "shared";
      }) == [ ];

  # -- messages use the right name --------------------------------------------------

  rnk-invalid-host-value-fails-with-the-new-name =
    !(throws (direct { hostArgs.sourceOverlayMode = "shared"; }).config.warnings)
    && throws (direct { hostArgs.sourceOverlayMode = "bogus"; }).config.warnings;

  rnk-invalid-wrapper-value-fails =
    !(throws (direct { loginFlakeRef = wrapper { sourceOverlayMode = "shared"; }; }).config.warnings)
    && throws (direct { loginFlakeRef = wrapper { sourceOverlayMode = "bogus"; }; }).config.warnings;

  rnk-unknown-wrapper-key-still-throws =
    !(throws (direct { loginFlakeRef = wrapper { warnDroppedFromSource = true; }; }).config.warnings)
    && throws (direct { loginFlakeRef = wrapper { typo = true; }; }).config.warnings;

  # -- texts that mention the keys use the new names --------------------------------

  rnk-shared-mode-warning-uses-the-new-names =
    let
      h = direct { hostArgs.sourceOverlayMode = "shared"; };
      w = lib.head (sharedWarnings h);
    in
    lib.hasInfix "sourceOverlayMode" w
    && lib.hasInfix "warnDroppedFromSource" w
    && !(lib.hasInfix "loginContextMode" w)
    && !(lib.hasInfix "warnDroppedContext" w);

  rnk-retired-output-message-uses-the-new-names =
    let
      m = msg.retiredOutputWarningMessage {
        where = "host `h`";
        sourceRoot = source;
      };
    in
    lib.hasInfix "warnDroppedFromSource = false" m && !(lib.hasInfix "warnDroppedContext" m);

  # -- precedence: the per-source value wins over the host's -------------------------

  rnk-precedence-source-scoped-over-host-shared = isScoped (direct {
    hostArgs.sourceOverlayMode = "shared";
    loginFlakeRef = wrapper { sourceOverlayMode = "scoped"; };
  });

  rnk-precedence-host-entry-over-default = isScoped (fleet {
    defaults.sourceOverlayMode = "shared";
    entry.sourceOverlayMode = "scoped";
  });

  # -- messages ---------------------------------------------------------------------

  rnk-invalid-value-message-names-the-key = lib.hasInfix "host `h`: sourceOverlayMode must be one of \"scoped\", \"shared\" -- got `bogus`" (
    msg.invalidSourceOverlayModeMessage "host `h`" "bogus"
  );

  rnk-unknown-wrapper-key-message-lists-the-valid-keys =
    let
      m = msg.unknownWrapperKeysMessage [ "typo" ];
    in
    lib.all (k: lib.hasInfix k m) [
      "typo"
      "sourceOverlayMode"
      "warnDroppedFromSource"
      "allowNixosConfig"
      "inputContributions"
    ]
    && !(lib.hasInfix "deprecated" m)
    && !(lib.hasInfix "loginContextMode" m);

  rnk-old-names-are-not-allowed-arguments =
    lib.elem "sourceOverlayMode" msg.allowedDefaultArgs
    && !(lib.elem "loginContextMode" msg.allowedDefaultArgs);

  rnk-rename-hint-is-empty-for-other-names = msg.renameHint "typo" == "";

  # -- the old names are gone: an unknown-name error that says what they became ----

  rnk-old-host-argument-is-rejected-with-a-rename-hint =
    let
      problems = msg.builderArgProblems "mkNixosSystem" [ ] {
        inherit inputs system;
        hostname = "h";
        loginContextMode = "shared";
      };
    in
    lib.any (
      p:
      lib.hasInfix "unknown argument(s): loginContextMode" p
      && lib.hasInfix "`loginContextMode` was renamed to `sourceOverlayMode`" p
    ) problems;

  rnk-old-host-argument-is-rejected-with-a-hint-in-every-hosts-layer =
    let
      entry = {
        inherit inputs system;
      };
      old = {
        loginContextMode = "shared";
      };
      hinted = lib.any (lib.hasInfix "`loginContextMode` was renamed to `sourceOverlayMode`");
      problems = h: msg.hostsProblems "probe" h;
    in
    hinted (problems {
      _defaults = old;
      h = entry;
    })
    && hinted (problems {
      _groups.g = old;
      h = entry // {
        group = "g";
      };
    })
    && hinted (problems {
      h = entry // old;
    })
    && hinted (problems {
      h = entry // {
        extra = old;
      };
    })
    && hinted (problems {
      _groups.g.extra = old;
      h = entry // {
        group = "g";
      };
    });

  rnk-old-host-argument-throws-everywhere =
    throws (direct { hostArgs.loginContextMode = "shared"; }).config.warnings
    && throws (fleet { defaults.loginContextMode = "shared"; }).config.warnings
    && throws (fleet { group.loginContextMode = "shared"; }).config.warnings
    && throws (fleet { entry.loginContextMode = "shared"; }).config.warnings
    && throws (fleet { entry.extra.loginContextMode = "shared"; }).config.warnings
    && !(throws (direct { hostArgs.sourceOverlayMode = "shared"; }).config.warnings);

  rnk-old-wrapper-keys-throw-and-the-message-has-a-rename-hint =
    let
      m = msg.unknownWrapperKeysMessage [ "loginContextMode" ];
      n = msg.unknownWrapperKeysMessage [ "warnDroppedContext" ];
    in
    lib.hasInfix "unknown key(s) loginContextMode" m
    && lib.hasInfix "`loginContextMode` was renamed to `sourceOverlayMode`" m
    && lib.hasInfix "`warnDroppedContext` was renamed to `warnDroppedFromSource`" n
    && !(lib.hasInfix "renamed" (msg.unknownWrapperKeysMessage [ "typo" ]))
    && throws (direct { loginFlakeRef = wrapper { loginContextMode = "shared"; }; }).config.warnings
    && throws (direct { loginFlakeRef = wrapper { warnDroppedContext = false; }; }).config.warnings;
}
