# Per-user builder-argument overrides read from `users/<u>/_defaults.nix`
# and `users/<u>/hosts/<h>/_defaults.nix`. One of the concern-files
# aggregated by ./shared.nix (which documents the shared `{ lib, self, ... }`
# calling convention).
#
# Exists for one job the users tree could not do before: a host-less home
# (`homeConfigurations."<user>"`, no `hosts/<h>` directory) still needs a
# `system` to build against, and nothing about `home.nix` can say what it
# is -- `home.nix` is a MODULE, applied inside a fixed point that already
# has a `pkgs`. This file is read and merged BEFORE that fixed point
# exists, by the callers (hosts-args.nix for standalone homes, mk-system.nix
# for system-managed ones), which share `userOverridesFor` below: the base
# file, then the `hosts/<h>` file layered on top (a bare key replaces,
# `extra.<key>` adds). This file has no dependency on hosts-args.nix, to
# avoid an import cycle.
#
# Layers, lowest first: the arguments the builder was CALLED with, the base
# file, the `hosts/<h>` file. At each, a bare key REPLACES what is below and
# `extra.<key>` ADDS to it (`combine`: lists concatenate, attrsets merge);
# `extra` takes no scalar key (`scalarKeys`). `addExtra`/`layerUserOverrides`
# are the one implementation every caller shares.
#
# `isSystemUser`/`isNormalUser` (below) are a SEPARATE consumer of the base
# file, read by mk-system.nix and mk-home.nix for the user's NixOS ACCOUNT
# kind: unlike the home-shaping arguments above, this pair decides the
# account, which
# `normalUserModule` used to infer by reading the merged
# `config.users.users.<name>.uid` -- a cross-namespace read from inside
# account-creation modules that once caused a genuine infinite recursion
# on a real host (see normal-user-module.nix's own doc comment). Declaring
# it here instead keeps the decision entirely at builder time, before any
# module evaluation starts, the same way the rest of the users tree scan
# already does -- so it can never reintroduce that cycle.
{ lib, self, ... }:
let
  # What a user's `_defaults.nix` may set: home-shaping arguments (see the
  # file header above for why `system` is here), plus the account-kind
  # pair `isSystemUser`/`isNormalUser`. `system` (bare) is exactly what
  # this file exists to let a user set -- see build-home-configurations.nix's
  # own doc comment for why. Deliberately excludes: `rootPath`/
  # `loginFlakeRef`/`inputs` (circular -- they LOCATE this very file);
  # `users`/`loginHomes`/`group`/`hostFolder`/`userModule`/`modules`/
  # `systemAutoUpgrade`/`systemAutoUpgradeFlakeRef`/`systemGarbageCollect`/
  # `wrapHomeManagerSwitch`/`loginReactivate`/
  # `traceDiscoveredUsers` (host concerns, not a user's to set); and
  # `patches`/`nixpkgs`/`homeManager`/`inputContributions` (fleet
  # decisions -- `patches` is also IFD-heavy, which this file's own read
  # cannot absorb, see readUserDefaultsRaw below).
  allowedUserDefaultsArgs = [
    "system"
    "homeModules"
    "specialArgs"
    "tags"
    "homeAutoUpgrade"
    "homeAutoUpgradeFlakeRef"
    "overlays"
    "nixpkgsConfig"
    "allowedUnfreePackages"
    "permittedInsecurePackages"
    "isSystemUser"
    "isNormalUser"
  ];

  # The `hosts/<h>/_defaults.nix` form additionally accepts `extra`, the
  # same per-file layering slot the hosts attrset's own `_defaults` ->
  # host-entry merge uses (hosts-args.nix): a bare key here REPLACES the
  # base file's value, `extra.<key>` ADDS to it. The base file itself
  # rejects `extra` -- nothing precedes it to add to, same reasoning as
  # `_defaults` rejecting `extra` there.
  allowedUserHostDefaultsArgs = allowedUserDefaultsArgs ++ [ "extra" ];

  # `dir` is a user's own directory (base, or a `hosts/<h>` override);
  # `null` when nothing applies there (host-less lookups pass `dir`
  # unconditionally, so this must tolerate `null`). ONE `pathExists`
  # probe, same shape as registry.nix's own `entryFiles` checks -- never
  # `readDir`s the directory, so a stray unrelated file next to
  # `_defaults.nix` is not this function's concern.
  userDefaultsPath =
    dir:
    if dir != null && lib.pathExists (dir + "/_defaults.nix") then dir + "/_defaults.nix" else null;

  # BARE `import`, not `importIfNixOr`: that needs a `pkgs` to run its IFD
  # probe, and a `pkgs` needs a core -- which is exactly what this file
  # may decide the shape of (it can set `system`). So unlike `home.nix`/
  # `configuration.nix`, a malformed or still-encrypted `_defaults.nix`
  # ABORTS evaluation rather than degrading to a default. Document this
  # loudly wherever the file is introduced to a reader.
  #
  # Dispatch on `builtins.isFunction`, never `lib.isFunction` -- that also
  # accepts `__functor` attrsets, which must fall through to the
  # plain-attrset branch untouched (see inputs.nix's own note on the same
  # trap, `internal/inputs.nix`).
  readUserDefaultsRaw =
    path: context:
    let
      value = import path;
    in
    if builtins.isFunction value then value context else value;

  # Exposed as DATA, not just a throw: a bare `import`'s error message is
  # not observable in-language (unlike a throw's own text, `tryEval`
  # discards it), so tests pin this by calling it directly rather than by
  # catching the real throw -- same reason `stringFlakeRefWarning` and
  # `probeCoreOverrideMessage` are functions rather than inline strings.
  userDefaultsShapeMessage =
    path: raw:
    "${toString path}: must evaluate to an attribute set (or a function returning one), but evaluated to a ${builtins.typeOf raw}.";

  checkedShape =
    path: raw: if lib.isAttrs raw then raw else throw (userDefaultsShapeMessage path raw);

  # Problems-as-data + (the caller's own) throwing wrapper, same pairing
  # as builderArgProblems/validateBuilderArgs (hosts-args.nix) -- so tests
  # assert on the MESSAGE, not just "it threw". `allowed` is one of the
  # two lists above; `isHostLayer` only changes the `extra` rejection
  # wording for the base-file case.
  # Keys a base-file `extra` may NOT carry: `extra` ADDS (lists concatenate,
  # attrsets merge), which a single value cannot do -- set those bare.
  scalarKeys = [
    "system"
    "homeAutoUpgrade"
    "homeAutoUpgradeFlakeRef"
    "isSystemUser"
    "isNormalUser"
  ];

  # `isHostLayer` only changes how `extra` is checked: the host layer takes it
  # as it always did; the BASE file's `extra` (adds to the builder call's
  # value) must name settable, non-scalar keys.
  userDefaultsProblems =
    allowed: isHostLayer: path: overrides:
    let
      bad = lib.filter (k: !(lib.elem k allowed)) (lib.attrNames overrides);
      unknown =
        k:
        "${toString path}: \`${k}\` is not settable from a user's _defaults.nix (typo, or a host/fleet concern?). Accepted: ${lib.concatStringsSep ", " allowed}.";
      inExtra =
        k:
        if lib.elem k scalarKeys then
          "${toString path}: \`extra.${k}\` adds to a list or attrset, but \`${k}\` is a scalar -- set it directly (a bare key) instead."
        else if !(lib.elem k allowed) then
          "${toString path}: \`extra.${k}\` is not settable from a user's _defaults.nix (typo, or a host/fleet concern?). Accepted: ${
            lib.concatStringsSep ", " (lib.filter (x: !(lib.elem x scalarKeys)) allowed)
          }."
        else
          null;
      extraProblems =
        if isHostLayer || !(overrides ? extra) || !(lib.isAttrs overrides.extra) then
          [ ]
        else
          lib.filter (m: m != null) (map inExtra (lib.attrNames overrides.extra));
    in
    map unknown (lib.filter (k: k != "extra") bad) ++ extraProblems;

  validateUserDefaults =
    allowed: isHostLayer: path: overrides:
    let
      problems = userDefaultsProblems allowed isHostLayer path overrides;
    in
    if problems == [ ] then overrides else throw (lib.concatStringsSep "\n" problems);

  # The full read for ONE directory: `dir` -> the validated override
  # attrset, `{ }` when no `_defaults.nix` exists there. `context` (see
  # hosts-args.nix's construction of it) is only ever forced if the file
  # exists and is a function.
  readUserDefaults =
    allowed: isHostLayer: dir: context:
    let
      path = userDefaultsPath dir;
    in
    if path == null then
      { }
    else
      validateUserDefaults allowed isHostLayer path (
        checkedShape path (readUserDefaultsRaw path context)
      );

  # Resolves the account-kind pair from a user's (already validated)
  # `_defaults.nix` overrides. Both explicit and contradictory is a
  # BUILD-TIME throw -- clearer than NixOS's own runtime "exactly one of
  # `isSystemUser` and `isNormalUser` must be set" assertion, and
  # catchable before any module evaluation starts at all. Declaring only
  # one implies the other; declaring neither (the common case) defaults
  # to a normal account, matching `normalUserModule`'s own historical
  # default for a user with no uid pinned.
  accountKindMessage =
    path:
    "${toString path}: sets both \`isSystemUser = true\` and \`isNormalUser = true\` -- exactly one may be true (or neither, which defaults to a normal account).";

  resolveAccountKind =
    path: overrides:
    let
      declaredSystem = overrides.isSystemUser or false;
      declaredNormal = overrides.isNormalUser or false;
    in
    if declaredSystem && declaredNormal then
      throw (accountKindMessage path)
    else if declaredSystem then
      {
        isSystemUser = true;
        isNormalUser = false;
      }
    else
      {
        isSystemUser = false;
        isNormalUser = true;
      };

  # The full per-user account-kind read: the BASE `_defaults.nix` only --
  # deliberately not the `hosts/<h>` override layer `userOverridesFor`
  # (hosts-args.nix) applies for home-shaping arguments. An account's
  # fundamental kind is the same on every host it appears on, so this
  # does not replicate that file's full host-override-layering machinery
  # (which also cannot be imported here without a cycle -- see the file
  # header above). `context` is only forced if the file exists and is a
  # function (readUserDefaultsRaw).
  accountKindFor =
    dir: context:
    resolveAccountKind (userDefaultsPath dir) (
      readUserDefaults allowedUserDefaultsArgs false dir context
    );
  # A bare key replaces; `extra.<key>` adds to whatever the merge
  # produced. Lists concatenate, attrsets merge with `extra` winning a
  # key conflict, anything else is replaced.
  combine =
    fnName: hostname: key: base: add:
    if lib.isList base && lib.isList add then
      base ++ add
    else if lib.isAttrs base && lib.isAttrs add then
      # recursiveUpdate, not `//`: `inputContributions` is two levels
      # (input -> channel), so a shallow merge let
      # `extra.inputContributions.vendor.overlays = null;` replace the
      # whole per-input entry and silently drop a sibling
      # `nixosModules` selection -- the wrong modules got imported with
      # no error, because the fallback rule happens to succeed.
      lib.recursiveUpdate base add
    # `else add` is right for scalars (group, userModule, ...), but
    # base and add being DIFFERENT container kinds is never a
    # deliberate "add" -- falling through to `add` silently threw the
    # fleet-wide base away.
    else if lib.isList base != lib.isList add || lib.isAttrs base != lib.isAttrs add then
      throw "${fnName}: host `${hostname}`: `extra.${key}` is a ${builtins.typeOf add} but the value it must add to is a ${builtins.typeOf base}. `extra` ADDS to the merged value (lists concatenate, attrsets merge); to replace it outright, set `${key}` directly on the host."
    else
      add;
  applyExtra =
    fnName: hostname: merged: extra:
    lib.foldl' (
      acc: k:
      acc
      // {
        ${k} = if acc ? ${k} then combine fnName hostname k acc.${k} extra.${k} else extra.${k};
      }
    ) merged (lib.attrNames extra);

  # `extra.<key>` ADDS to `current.<key>` -- or to the builder call's
  # `callArgs.<key>` while no layer has set the key yet -- by `combine`;
  # a key nothing holds yet just takes the added value.
  addExtra =
    fnName: where: callArgs: current: extra:
    lib.foldl' (
      acc: k:
      acc
      // {
        ${k} =
          if acc ? ${k} then
            combine fnName where k acc.${k} extra.${k}
          else if callArgs ? ${k} then
            combine fnName where k callArgs.${k} extra.${k}
          else
            extra.${k};
      }
    ) current (lib.attrNames extra);

  # The per-user override attrset, fully resolved, over the arguments the
  # builder was CALLED with (`callArgs`; `{ }` where there is no per-user
  # call, as on a host): the base file (if any), then the `hosts/<h>` file (if
  # any) on top. At every layer a bare key REPLACES what the layers below hold
  # (a host-layer bare key therefore drops the base file's `extra` for that
  # key, and the call's value) and `extra.<key>` ADDS to it. `hostname ==
  # null` (a host-less home) reads only the base file: there is no override
  # directory to layer, by construction.
  userOverridesFor =
    fnName: contextFor: baseDir: hostname: callArgs:
    layerUserOverrides fnName contextFor baseDir hostname callArgs (
      readUserDefaults allowedUserDefaultsArgs false baseDir (contextFor hostname)
    );

  # The layering half, for a caller that already read the base file (to
  # share ONE read with another consumer of it).
  layerUserOverrides =
    fnName: contextFor: baseDir: hostname: callArgs: base:
    let
      afterBase = addExtra fnName (toString (userDefaultsPath baseDir)) callArgs (lib.removeAttrs base [
        "extra"
      ]) (base.extra or { });
    in
    if hostname == null || baseDir == null then
      afterBase
    else
      let
        hostDir = baseDir + "/hosts/${hostname}";
        hostOverrides = readUserDefaults allowedUserHostDefaultsArgs true hostDir (contextFor hostname);
      in
      addExtra fnName (toString hostDir) callArgs (
        afterBase // (lib.removeAttrs hostOverrides [ "extra" ])
      ) (hostOverrides.extra or { });

in
{
  inherit
    allowedUserDefaultsArgs
    allowedUserHostDefaultsArgs
    userDefaultsPath
    readUserDefaultsRaw
    userDefaultsShapeMessage
    userDefaultsProblems
    validateUserDefaults
    readUserDefaults
    accountKindMessage
    resolveAccountKind
    accountKindFor
    combine
    applyExtra
    addExtra
    layerUserOverrides
    userOverridesFor
    ;
}
