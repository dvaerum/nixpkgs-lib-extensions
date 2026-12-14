# The users tree for the lib/nixos builders: matching a user's directory
# (and its `hosts/<host>` override) to a user on a host, validating those
# directories, and deriving a host's user lists. One of the concern-files
# aggregated by ./shared.nix (which documents the shared `{ lib, self, ... }`
# calling convention).
{ lib, self, ... }:
let
  inherit (import ./inputs.nix { inherit lib self; })
    collectFromInputs
    detectHomeManager
    isNixpkgsTree
    ;
  inherit (import ./context.nix { inherit lib self; }) reservedSpecialArgNames;

  # Registry values must be directories: a path literal or an absolute string
  # pointing at an existing directory.
  isDirEntry =
    entry:
    (lib.isPath entry || (lib.isString entry && lib.substring 0 1 entry == "/"))
    && lib.pathExists entry
    && builtins.readFileType entry == "directory";

  # The directories that apply for `username` on `hostname`, in merge order.
  #
  # A user is ONE directory under the users tree; there are no registry
  # keys and no key forms. The base directory applies everywhere, and its
  # `hosts/<hostname>` subdirectory -- when one exists -- merges on top,
  # host-specific config layered over the shared config. `hostname == null`
  # means a HOST-LESS home (`homeConfigurations."<user>"`): the base
  # directory alone, never descending into `hosts/`, because a host-less
  # home by definition has no host whose overrides could apply.
  #
  # A user with ONLY `hosts/<h>` subdirectories (no home.nix or
  # configuration.nix of their own) exists on those hosts and nowhere
  # else -- that is how "this user is only on this machine" is spelled.
  entryDirsFor =
    users: hostname: username:
    let
      base = users.${username} or null;
      hostDir = if base != null && hostname != null then base + "/hosts/${hostname}" else null;
      # A directory contributes only if it actually carries config. A base
      # directory that is just a container for `hosts/` (a user who exists
      # only on specific machines) contributes nothing here rather than
      # being an error -- entryFiles still throws for a directory that
      # carries neither file AND has no hosts/ reason to exist.
      carriesConfig =
        d:
        d != null
        && isDirEntry d
        && (lib.pathExists (d + "/home.nix") || lib.pathExists (d + "/configuration.nix"));
    in
    lib.filter carriesConfig [
      base
      hostDir
    ];

  # The `hosts/<hostname>` subdirectories a user's directory carries --
  # the hostnames that user has machine-specific config for. Same
  # classification rules as `discoverUserRegistry`'s scan of the users tree
  # (see the table in its doc comment) with ONE exception: a subdirectory
  # counts only when it ships `home.nix` and/or `configuration.nix`. In the
  # users tree a bare `hosts/` is enough to make a user; nothing makes a
  # host but those two files.
  discoverHostsForUser =
    userDir:
    let
      hostsDir = userDir + "/hosts";
      entriesProbe = builtins.tryEval (
        if isDirEntry userDir && lib.pathExists hostsDir then builtins.readDir hostsDir else { }
      );
      entries = if entriesProbe.success then entriesProbe.value else { };

      # readDir reports "symlink" without following it, so a link is
      # reclassified by what it resolves to -- same rule as
      # discoverUserRegistry/discoverPatches. `toString ... + "/."`, NOT
      # `... + "/."`: the latter stays a Nix PATH value and Nix silently
      # normalizes away a trailing "/." when constructing one.
      resolvedType =
        name: rawType:
        if rawType != "symlink" then
          rawType
        else if builtins.pathExists (toString (hostsDir + "/${name}") + "/.") then
          "directory"
        else
          "regular";

      classify =
        name:
        if lib.hasPrefix "." name then
          "dotfile"
        else if resolvedType name entries.${name} != "directory" then
          "notDirectory"
        else if
          lib.pathExists (hostsDir + "/${name}/home.nix")
          || lib.pathExists (hostsDir + "/${name}/configuration.nix")
        then
          "host"
        else
          "malformed";

      classified = map (name: {
        inherit name;
        class = classify name;
      }) (builtins.attrNames entries);

      hosts = map (e: e.name) (lib.filter (e: e.class == "host") classified);
      malformed = lib.filter (e: e.class == "malformed") classified;

      warnMsg =
        e:
        "nixpkgs-lib-extensions: ${toString hostsDir}/${e.name}: a directory with neither home.nix nor configuration.nix, ignoring it as a per-host override.";
    in
    lib.foldl' (acc: e: lib.warn (warnMsg e) acc) hosts malformed;

  # `loginFlakeRef` as a STRING (not a flake input) is a deliberate escape
  # hatch for a MUTABLE ref home-manager reads LIVE at login, not the
  # immutable store copy an input gives -- see mk-nixos-system.nix's own
  # doc comment. Warned rather than rejected, and the message is exported
  # as data so tests can pin the TEXT (a warning is not observable
  # in-language, unlike a throw).
  stringFlakeRefWarning =
    hostname: ref:
    "nixpkgs-lib-extensions: host `${hostname}`: loginFlakeRef is a string (\"${ref}\"), not a flake input -- home-manager will read it LIVE at login (a mutable checkout, or whatever a remote ref currently resolves to), not the immutable store copy an input gives, and the users tree cannot be scanned from it at evaluation time either, since a raw string has no attributes to read. Intended? No action needed. Otherwise pass a flake input instead (e.g. `loginFlakeRef = inputs.self;`, the default).";

  # Validate one user directory and return its parts. Every directory that
  # counts as a user (or as a per-host override) must ship `home.nix`
  # (home-manager config) and/or `configuration.nix` (NixOS config for that
  # user: account, groups, ...).
  entryFiles =
    username: entry:
    let
      shown = toString entry;
      hasHome = lib.pathExists (entry + "/home.nix");
      hasConf = lib.pathExists (entry + "/configuration.nix");
    in
    if !(isDirEntry entry) then
      throw ''
        The users-tree directory for `${username}` must be an existing
        directory, but got: ${shown}
      ''
    else if !hasHome && !hasConf then
      throw ''
        The users-tree directory for `${username}` (${shown})
        contains neither a `home.nix` nor a `configuration.nix`.
      ''
    else
      {
        homeModule = if hasHome then entry + "/home.nix" else null;
        nixosModule = if hasConf then entry + "/configuration.nix" else null;
      };

  # Everything that applies for a user on a host, across the matched
  # directories (base, then the `hosts/<hostname>` override):
  # `homeModules` for home-manager, `nixosModules` for the system. A user
  # whose directories only ship configuration.nix is system-only
  # (homeModules == [ ]): no home output, no login bootstrap.
  # `hostname == null` resolves the host-less form -- see entryDirsFor.
  resolveUser =
    users: hostname: username:
    let
      parts = map (entryFiles username) (entryDirsFor users hostname username);
      nonNull = lib.filter (x: x != null);
    in
    {
      homeModules = nonNull (map (p: p.homeModule) parts);
      nixosModules = nonNull (map (p: p.nixosModule) parts);
    };

  # The users of a host: every user in the tree whose base directory
  # applies, plus every user who exists ONLY via a `hosts/<hostname>`
  # subdirectory for THIS host. A user with neither is not on this host.
  # Sorted and deduplicated by the attrNames round-trip.
  usersFromRegistry =
    users: hostname:
    lib.filter (
      u:
      (resolveUser users hostname u).homeModules != [ ]
      || (resolveUser users hostname u).nixosModules != [ ]
    ) (lib.attrNames users);

  # Apply a host's own `users` filter to the tree: omitted (null) means
  # every user in the tree applies -- the default -- while a list selects
  # exactly those, and `[ ]` gives a host with no users at all. Names not
  # in the tree are a typo and throw, same bar as `loginHomes`.
  filterUsers =
    fnName: hostname: selection: tree:
    if selection == null then
      tree
    else
      let
        unknown = lib.filter (u: !(tree ? ${u})) selection;
      in
      if unknown != [ ] then
        throw "${fnName}: host `${hostname}`: `users` names ${lib.concatStringsSep ", " unknown}, which is not a user in the users tree (typo?). Users in the tree: ${
          if tree == { } then "(none)" else lib.concatStringsSep ", " (lib.attrNames tree)
        }."
      else
        lib.filterAttrs (u: _: lib.elem u selection) tree;

  # The subset of the host's users (usersFromRegistry) that actually have a
  # home configuration.
  usersWithHome =
    users: hostname:
    lib.filter (u: (resolveUser users hostname u).homeModules != [ ]) (
      usersFromRegistry users hostname
    );

  # The login-managed users that actually ship a home.nix on this host:
  # `loginHomes` filtered down to usersWithHome: exactly the set the
  # login bootstrap activates (homeManagerBootstrapModule). NOT the set
  # that gets flake outputs -- every user with a home.nix gets one of
  # those, in or out of loginHomes.
  loginUsersWithHome =
    users: hostname: loginHomes:
    lib.filter (u: lib.elem u loginHomes) (usersWithHome users hostname);

  # Every user NAME these user trees mention. Deliberately the union
  # across trees rather than per-host: the question this answers is "is
  # this a user at all", not "does it apply here".
  registryUserNames =
    registries:
    lib.attrNames (
      lib.listToAttrs (
        map (u: {
          name = u;
          value = null;
        }) (lib.concatMap lib.attrNames registries)
      )
    );

  # `loginHomes` was the only name surface in this library that matched
  # SILENTLY: every other unknown name throws. A typo there does not fail,
  # it flips the user's home to the OPPOSITE mechanism -- no flake output,
  # silently system-managed, and the system still builds and boots, so
  # nothing ever tells you.
  #
  # A name is only an error when the tree does not have it at all: a name
  # that simply does not apply to a given host stays legal, because one
  # shared `loginHomes` in `_defaults` across a fleet -- and per-host
  # `hosts/<host>/` override directories -- are the documented way to
  # use it.
  validateLoginUsers =
    fnName: perHost:
    let
      known = registryUserNames (map ({ registry, ... }: registry) perHost);
      wanted = lib.attrNames (
        lib.listToAttrs (
          map (u: {
            name = u;
            value = null;
          }) (lib.concatLists (map ({ loginHomes, ... }: loginHomes) perHost))
        )
      );
      unknown = lib.filter (u: !(lib.elem u known)) wanted;
    in
    if unknown == [ ] then
      null
    else
      throw ''
        ${fnName}: loginHomes names ${lib.concatStringsSep ", " unknown}, which is not a user in the users tree on any host (typo?). A login user must exist there; users across all hosts: ${
          if known == [ ] then "(none)" else lib.concatStringsSep ", " known
        }.
      '';

  # Turn the raw `loginFlakeRef` argument into the ordered list of
  # `{ source; trusted; }` pairs `resolveUsers` scans. `rootPath` is
  # ALWAYS in that list and ALWAYS trusted -- it's your own flake, there
  # is nothing to withhold from it -- the three forms below only decide
  # what `loginFlakeRef` itself contributes:
  #
  #   null          -> nothing extra; rootPath alone (today's default).
  #   a LIST         -> rootPath PLUS every list entry -- each entry
  #                     untrusted unless wrapped
  #                     `{ source; allowNixosConfig = true; }`.
  #   anything else  -> REPLACES rootPath outright (the pre-existing
  #                     "instead of" meaning, unchanged) -- untrusted
  #                     unless wrapped the same way.
  #
  # Trust governs ONE thing: whether a source's `configuration.nix`
  # files are imported at all (mk-system.nix's `userNixosConfigs`) --
  # they run with FULL, unrestricted NixOS module authority, so a source
  # you do not fully control should not get that by default. `home.nix`
  # carries no such authority (it only ever reaches that one user's own
  # home-manager home), so trust never gates it.
  normalizeSource =
    value:
    # A wrapper `{ source; allowNixosConfig; ... }` is told apart from a real
    # flake-input attrset by the `source` key -- the same "detect by
    # shape, not by type" convention this library already uses for the
    # home-manager input's capability detection. A real flake exporting
    # its own top-level `source` attribute would collide with this, but
    # no standard flake output uses that name.
    if lib.isAttrs value && value ? source then
      let
        unknown = lib.subtractLists wrapperKeys (lib.attrNames value);
      in
      # A real flake input always has an `outPath`; a typo'd wrapper key
      # must not be silently ignored, but such a flake must not throw.
      if unknown != [ ] && !(value ? outPath) then
        throw (unknownWrapperKeysMessage unknown)
      else
        {
          source = value.source;
          trusted = value.allowNixosConfig or false;
          sourceOverlayMode = value.sourceOverlayMode or null;
          warnDroppedFromSource = value.warnDroppedFromSource or true;
          inputContributions = value.inputContributions or { };
          isRootPath = false;
        }
    else
      {
        source = value;
        trusted = false;
        sourceOverlayMode = null;
        warnDroppedFromSource = true;
        inputContributions = { };
        isRootPath = false;
      };

  # Names that were renamed, old -> new. An unknown-name error for one of them
  # says so, so nobody is left guessing why a key that used to work is rejected.
  renamedNames = {
    loginContextMode = "sourceOverlayMode";
    warnDroppedContext = "warnDroppedFromSource";
  };
  renameHint =
    name:
    lib.optionalString (renamedNames ? ${name}) " `${name}` was renamed to `${renamedNames.${name}}`.";

  wrapperKeys = [
    "source"
    "allowNixosConfig"
    "sourceOverlayMode"
    "warnDroppedFromSource"
    "inputContributions"
  ];

  unknownWrapperKeysMessage =
    unknown:
    "nixpkgs-lib-extensions: loginFlakeRef: unknown key(s) ${lib.concatStringsSep ", " unknown} in a `{ source; ... }` wrapper (typo?).${lib.concatMapStrings renameHint unknown} Accepted: ${lib.concatStringsSep ", " wrapperKeys}.";

  sourceOverlayModes = [
    "scoped"
    "shared"
  ];

  invalidSourceOverlayModeMessage =
    where: mode:
    "nixpkgs-lib-extensions: ${where}: sourceOverlayMode must be one of ${
      lib.concatMapStringsSep ", " (m: ''"${m}"'') sourceOverlayModes
    } -- got `${toString mode}`.";

  # `null` (a per-source "not set") passes through; anything else must be
  # a mode. `where` names the place in the message, `key` the name used.
  checkSourceOverlayMode =
    where: mode:
    if mode == null || lib.elem mode sourceOverlayModes then
      mode
    else
      throw (invalidSourceOverlayModeMessage where mode);

  # `isRootPath = true` marks the ONE entry that is the consumer's own
  # identity, never a foreign source: it is not probed for the retired
  # `nixpkgsLibExtensionsLoginContext` output and has no `sourceRoot`
  # (its own files already see the consumer's `rootPath`).
  loginFlakeRefSources =
    loginFlakeRef: rootPath:
    if loginFlakeRef == null then
      [
        {
          source = rootPath;
          trusted = true;
          isRootPath = true;
        }
      ]
    else if lib.isList loginFlakeRef then
      [
        {
          source = rootPath;
          trusted = true;
          isRootPath = true;
        }
      ]
      ++ map normalizeSource loginFlakeRef
    else
      [ (normalizeSource loginFlakeRef) ];

  # The users tree for a build: `{ tree = { <username> = <directory>; };
  # untrustedUsers = [ <username> ... ]; }`, discovered from every
  # `<source>/users` in `sources` (see loginFlakeRefSources above) and
  # merged into ONE tree. There is no hand-written alternative -- the
  # directory tree IS the declaration -- so this is the only way a user
  # comes into existence.
  #
  # The SAME username discovered from more than one source is an error:
  # two trees silently deciding who wins would be exactly the ambiguity
  # this library throws on everywhere else (filterUsers' unknown-name
  # throw, hostsProblems' reserved-key throw, ...).
  resolveUsers =
    {
      sources,
      label,
      traceDiscoveredUsers,
    }:
    let
      # The retired `nixpkgsLibExtensionsLoginContext` output is only
      # DETECTED (attribute presence, contents never forced), to warn that it
      # is no longer read. `lib.isAttrs source` first: a bare path/string
      # source cannot carry attributes, and `?` on one throws. tryEval: an
      # oddly shaped source must not break a caller not using this.
      publishesRetiredOutput =
        source:
        let
          probe = builtins.tryEval (lib.isAttrs source && source ? nixpkgsLibExtensionsLoginContext);
        in
        probe.success && probe.value;

      scanOne =
        {
          source,
          trusted,
          sourceOverlayMode ? null,
          warnDroppedFromSource ? true,
          inputContributions ? { },
          isRootPath ? false,
        }:
        # A flake input (attrset) or a path both name a real tree. A bare
        # STRING flake ref ("/etc/nixos", "git+https://...") names
        # something only resolvable at activation time, so it yields no
        # users -- stringFlakeRefWarning says so where it is passed.
        if source == null || (lib.isString source && !(builtins.hasContext source)) then
          {
            discovered = { };
            inherit
              trusted
              sourceOverlayMode
              warnDroppedFromSource
              inputContributions
              ;
            usersDir = null;
            retiredOutput = false;
            sourceRoot = null;
          }
        else
          let
            # tryEval: `+` on an attrset with no `outPath`/`__toString`
            # (not a genuine flake input, however it got here) throws
            # immediately -- before discoverUserRegistry's own guard
            # ever sees a `dir` to check. Same "an unrelated/unpredictable
            # value must not break evaluation for a caller not even
            # using this" reasoning as discoverUserRegistry's own tryEval.
            usersDirProbe = builtins.tryEval (source + "/users");
            discovered = if usersDirProbe.success then self.discoverUserRegistry usersDirProbe.value else { };
          in
          {
            inherit
              discovered
              trusted
              sourceOverlayMode
              warnDroppedFromSource
              inputContributions
              ;
            usersDir = if usersDirProbe.success then usersDirProbe.value else null;
            retiredOutput = !isRootPath && publishesRetiredOutput source;
            # The flake value itself, as `inputs.self` is for the consumer: a
            # bare `outPath` string would make `rootPath + /x` copy `/x`
            # into the store. A path or string source does not say it is
            # the root of anything.
            sourceRoot = if isRootPath || !(lib.isAttrs source) || !(source ? outPath) then null else source;
          };

      scanned = map scanOne sources;

      allNames = lib.concatMap (s: lib.attrNames s.discovered) scanned;
      duplicates = lib.unique (lib.filter (n: lib.count (m: m == n) allNames > 1) allNames);
    in
    if duplicates != [ ] then
      throw ''
        ${label}: ${lib.concatStringsSep ", " duplicates} ${
          if lib.length duplicates == 1 then "is a user" else "are users"
        } in more than one users tree (rootPath and/or a loginFlakeRef entry) -- ambiguous, pick one source per username.
      ''
    else
      let
        tree = lib.foldl' (acc: s: acc // s.discovered) { } scanned;
        untrustedUsers = lib.concatMap (s: if s.trusted then [ ] else lib.attrNames s.discovered) scanned;
        # Per-source metadata that would otherwise be lost in the `tree`
        # flatten above -- same "survives the fold as a parallel map"
        # pattern `untrustedUsers` already establishes on this line.
        userSourceRoot = lib.foldl' (
          acc: s: acc // (lib.genAttrs (lib.attrNames s.discovered) (_: s.sourceRoot))
        ) { } scanned;
        # Same fold for the per-source options of the `{ source; ... }`
        # wrapper.
        userSourceOptions = lib.foldl' (
          acc: s:
          acc
          // (lib.genAttrs (lib.attrNames s.discovered) (_: {
            sourceOverlayMode = checkSourceOverlayMode "loginFlakeRef source ${toString s.usersDir}" s.sourceOverlayMode;
            inherit (s) warnDroppedFromSource inputContributions retiredOutput;
          }))
        ) { } scanned;
        result = {
          inherit
            tree
            untrustedUsers
            userSourceRoot
            userSourceOptions
            ;
        };
        traceMsgs =
          if !traceDiscoveredUsers then
            [ ]
          else
            map (
              s:
              "nixpkgs-lib-extensions: ${label}: users discovered in ${toString s.usersDir}: ${lib.concatStringsSep ", " (lib.attrNames s.discovered)}${
                if s.trusted then "" else " (untrusted: configuration.nix ignored)"
              } -- expected? Silence with `traceDiscoveredUsers = false;`."
            ) (lib.filter (s: s.discovered != { } && s.usersDir != null) scanned);
      in
      lib.foldl' (acc: msg: lib.trace msg acc) result traceMsgs;

  # The flake value of the source `username` was discovered in, or
  # `null` for the consumer's own tree and for path/string sources.
  sourceRootForUser = userSourceRoot: username: userSourceRoot.${username} or null;

  # The `inputs` a source's own files see: its own `inputs` plus its own
  # outputs as `self` (a flake's `inputs` does not list it), so the
  # consumer's `inputs.self` never leaks into them. `null` for a source
  # without a flake value or without usable `inputs`: the consumer's stay.
  sourceInputsOf =
    sourceRoot:
    if sourceRoot != null && lib.isAttrs (sourceRoot.inputs or null) then
      sourceRoot.inputs // { self = sourceRoot; }
    else
      null;

  # The module arguments spliced into a source user's own files (home.nix,
  # configuration.nix and everything they import by path): its `rootPath`
  # and `inputs`. Empty for the consumer's own tree and path/string sources.
  sourceFileArgs =
    sourceRoot:
    let
      sourceInputs = sourceInputsOf sourceRoot;
    in
    lib.optionalAttrs (sourceRoot != null) { rootPath = sourceRoot; }
    // lib.optionalAttrs (sourceInputs != null) { inputs = sourceInputs; };

  # The per-source wrapper options of `username`'s source (the defaults for
  # a user of the consumer's own tree).
  sourceOptionsForUser =
    userSourceOptions: username:
    userSourceOptions.${username} or {
      sourceOverlayMode = null;
      warnDroppedFromSource = true;
      inputContributions = { };
      retiredOutput = false;
    };

  # Resolves the `inputs`/`rootPath` a `users/<u>/_defaults.nix`
  # function-form file's context should see: the discovering source's OWN
  # `rootPath` and `inputs` (its flake value); otherwise the caller's own fallback. Same
  # bug class as home.nix/configuration.nix (mk-system.nix's
  # `sourceOverridesFor`): a `_defaults.nix` that uses `rootPath` (e.g.
  # `homeModules = [ (rootPath + /shared/x.nix) ];`) needs the SOURCE's own
  # tree, not the consumer's. `resolved` is `resolveUsers`' result.
  contextInputsAndRootPathFor =
    resolved: username: fallbackInputs: fallbackRootPath:
    let
      sourceRoot = sourceRootForUser (resolved.userSourceRoot or { }) username;
    in
    {
      inputs = fallbackInputs;
      rootPath = fallbackRootPath;
    }
    // sourceFileArgs sourceRoot;

  # The auto-collected home-manager modules of ONE discovery origin, or
  # `null` when the origin has no inputs to collect from (the consumer's own
  # tree, a path or string source, a flake value without `inputs`): the
  # caller then uses the consumer's. Computed WITHOUT a `pkgs` (a
  # system-managed home uses the host's, see mk-system.nix's
  # `useGlobalPkgs`), so only the module-collection half of
  # `collectFromInputs` runs.
  #
  # Each home gets the modules of exactly ONE set of inputs -- its own
  # origin's -- so two copies of one input (an unfollowed same-named input
  # in consumer and source) can never meet in one home. A consumer who wants
  # the source on its own revision sets
  # `inputs.<source>.inputs.<name>.follows = "<name>"`.
  #
  # The inputs are the source flake's own `inputs` plus its own outputs as
  # `self` (a flake's `inputs` does not list it), so its
  # `homeModules.default` is collected like any input's; the source's
  # wrapper `inputContributions` narrows them.
  sourceHomeModules =
    sourceRoot: inputContributions: recordedUsed:
    let
      sourceInputs = sourceInputsOf sourceRoot;
      # the recorded modules replace the source's exported `homeModules.default`
      contributions =
        if recordedUsed then
          inputContributions
          // {
            self = (if lib.isAttrs (inputContributions.self or null) then inputContributions.self else { }) // {
              homeModules = null;
            };
          }
        else
          inputContributions;
    in
    if sourceInputs == null then
      null
    else
      (collectFromInputs {
        inputs = sourceInputs;
        inputContributions = contributions;
        baseLib = lib;
      }).collected.homeModules;

  # The source's own `overlays.default` (same default/sole-entry rule as any
  # input's, narrowed by the wrapper's `inputContributions.self`) -- the
  # source's own outputs only, never the overlays of its inputs.
  sourceOwnOverlays =
    sourceRoot: inputContributions:
    lib.optionals (sourceRoot != null)
      (collectFromInputs {
        inputs = {
          self = sourceRoot;
        };
        inputContributions = lib.filterAttrs (n: _: n == "self") inputContributions;
        baseLib = lib;
      }).collected.overlays;

  # Whether a consumer's own top-level collection already puts the source's
  # overlays into its package set: the source is one of `inputs` (same
  # `outPath`) and no `inputContributions` entry reshapes that input's
  # `overlays` channel (switching it off, or choosing entries).
  consumerCollectsOverlaysOf =
    inputs: inputContributions: sourceRoot:
    sourceRoot != null
    && lib.any (
      n:
      let
        v = inputs.${n};
        c = inputContributions.${n} or null;
      in
      lib.isAttrs v
      && (v.outPath or null) == (sourceRoot.outPath or null)
      && !(c != null && (lib.isFunction c || c ? overlays))
    ) (lib.attrNames inputs);

  # What the source's wrapper `inputContributions.self.<channel>` says about
  # its own outputs for one channel: `"off"` (null, or the whole `self` null),
  # `"explicit"` (a list, `"*"` or a function remap: the exported entries are
  # chosen by hand) or `"unset"`.
  selfSelection =
    channel: inputContributions:
    let
      self = inputContributions.self or "unset";
    in
    if self == "unset" then
      "unset"
    else if self == null then
      "off"
    else if !(lib.isAttrs self) then
      "explicit"
    else if !(self ? ${channel}) then
      "unset"
    else if self.${channel} == null then
      "off"
    else
      "explicit";

  # Which of a source's recorded lists apply to one user. The recorded
  # `overlays`/`homeModules` (the source's own builder arguments, see
  # `recoverRecorded`) REPLACE the standard outputs
  # `overlays.default`/`homeModules.default`, never stack with them: two
  # copies of one module declare its options twice, and an overlay cannot be
  # compared to recognise a duplicate. A recorded list applies when it is not
  # empty and the wrapper leaves that channel of `self` unset (`null` switches
  # the source's own off for both routes; an explicit selection picks exported
  # entries). When the source is ALSO one of the consumer's inputs, the
  # consumer's collection applies its exported overlay host-wide as before and
  # the recorded ones are added for its users: an overlay both exported and
  # recorded is then applied twice for them (idempotent for overlays that only
  # add attributes).
  recordedUse =
    {
      recorded,
      inputContributions,
    }:
    let
      has = channel: recorded != null && recorded.${channel} != [ ];
      unset = channel: selfSelection channel inputContributions == "unset";
    in
    {
      homeModules = has "homeModules" && unset "homeModules";
      overlays = has "overlays" && unset "overlays";
    };

  # Everything a flake source adds to the pkgs private to its users' homes,
  # in the ORDER of the single `appendOverlays` they go through: the
  # overlays of the source's own INPUTS first (collected by the very
  # collector, and so the very rules, the consumer's inputs go through:
  # default/sole-entry, the wrapper's `inputContributions` per input), the
  # source's own `overlays.default` last so it can override them. Empty for a
  # source without a flake value or without usable `inputs`, and when the
  # consumer's host pkgs already carry everything: an input the consumer also
  # has (same `outPath`, whatever its name) was collected host-wide and is not
  # applied again, an input of the same name with another `outPath` is applied
  # (the source's copy wins for its users).
  sourceScopedOverlays =
    {
      sourceRoot,
      inputContributions,
      consumerInputs,
      consumerContributions,
      recorded ? null,
    }:
    let
      use = recordedUse { inherit recorded inputContributions; };
      sourceInputs = sourceInputsOf sourceRoot;
      inputs = lib.removeAttrs sourceInputs [ "self" ];
      consumerHas =
        v:
        lib.isAttrs v && v ? outPath && consumerCollectsOverlaysOf consumerInputs consumerContributions v;
      # An input the host already provides is kept in the set (the wrapper's
      # keys naming it must still validate) but contributes no overlays.
      neutralised = lib.mapAttrs (_: v: if consumerHas v then v // { overlays = { }; } else v) inputs;
      contributions = lib.mapAttrs (
        n: c:
        if inputs ? ${n} && consumerHas inputs.${n} && lib.isAttrs c then
          lib.removeAttrs c [ "overlays" ]
        else
          c
      ) (lib.removeAttrs inputContributions [ "self" ]);
      fromInputs =
        if sourceInputs == null then
          [ ]
        else
          (collectFromInputs {
            inputs = neutralised;
            inputContributions = contributions;
            baseLib = lib;
          }).collected.overlays;
      own =
        if use.overlays then
          recorded.overlays
        else if consumerCollectsOverlaysOf consumerInputs consumerContributions sourceRoot then
          [ ]
        else
          sourceOwnOverlays sourceRoot inputContributions;
    in
    {
      overlays = fromInputs ++ own;
      # the two halves, for a message naming which of them applies
      inherit fromInputs own;
      recordedUsed = use.overlays;
    };

  # `value` without its derivations (at any depth of nested attrsets and
  # lists), and the dotted/indexed path of each one dropped. An attrset that
  # has an `outPath` but is no derivation (a flake input, say) is kept as it
  # is and not walked into: such values are large and can reach themselves.
  stripDerivations =
    value:
    let
      walk =
        path: v:
        if lib.isDerivation v then
          {
            keep = false;
            dropped = [ path ];
          }
        else if lib.isAttrs v && !(v ? outPath) then
          let
            r = lib.mapAttrs (n: walk (if path == "" then n else "${path}.${n}")) v;
          in
          {
            keep = true;
            value = lib.mapAttrs (_: x: x.value) (lib.filterAttrs (_: x: x.keep) r);
            dropped = lib.concatMap (x: x.dropped) (lib.attrValues r);
          }
        else if lib.isList v then
          let
            r = lib.imap0 (i: walk "${path}[${toString i}]") v;
          in
          {
            keep = true;
            value = map (x: x.value) (lib.filter (x: x.keep) r);
            dropped = lib.concatMap (x: x.dropped) r;
          }
        else
          {
            keep = true;
            value = v;
            dropped = [ ];
          };
      r = walk "" value;
    in
    {
      inherit (r) value dropped;
    };

  # The extra module arguments of a source flake's home.nix files, read from
  # the source's OWN built home -- `homeConfigurations."<user>@<host>"`,
  # else `."<user>"`. `null` when nothing is recovered: no `homeConfigurations`
  # output, none for this user, or the read throws. A throw is swallowed on
  # purpose: it can only come from the source's own build of that home
  # (e.g. a broken builder-level module), which a consumer's build of the
  # same user does not run; failing there would turn a working fallback
  # (today's behaviour) into an error.
  #
  # Reading `_module.specialArgs` forces that home's module collection (its
  # `imports`), not its `config`; the source's system is read from `pkgs`,
  # which does not instantiate a package set. Names the library owns or
  # the module system injects (`reservedSpecialArgNames`) are stripped.
  # When the source's home was built for another `system` than the
  # consumer's, derivation-valued arguments are dropped (`dropped`) since they
  # would be the wrong platform's.
  # The source's own built home for `username` on `hostname`:
  # `homeConfigurations."<user>@<host>"` first, then `."<user>"`; `null` when
  # there is none (no `homeConfigurations` output, or reading it throws).
  sourceHomeFor =
    {
      sourceRoot,
      username,
      hostname,
    }:
    let
      homesProbe = builtins.tryEval (
        if
          sourceRoot != null && sourceRoot ? homeConfigurations && lib.isAttrs sourceRoot.homeConfigurations
        then
          sourceRoot.homeConfigurations
        else
          null
      );
      homes = if homesProbe.success then homesProbe.value else null;
      name =
        if homes == null then
          null
        else
          lib.findFirst (n: homes ? ${n}) null (
            lib.optional (hostname != null) "${username}@${hostname}" ++ [ username ]
          );
    in
    if name == null then
      null
    else
      {
        home = homes.${name};
        inherit name;
      };

  recoverSpecialArgs =
    {
      sourceRoot,
      username,
      hostname,
      system,
    }:
    let
      found = sourceHomeFor { inherit sourceRoot username hostname; };
      # `found == null` is the only test made outside a tryEval: the home itself
      # is never forced, only what is read from it
      home = found.home;
      argsProbe = builtins.tryEval (
        let
          a = home._module.specialArgs;
        in
        builtins.seq (builtins.attrNames a) a
      );
      custom = removeAttrs argsProbe.value reservedSpecialArgNames;
      systemProbe = builtins.tryEval home.pkgs.stdenv.hostPlatform.system;
      sourceSystem = if systemProbe.success then systemProbe.value else null;
      differs = sourceSystem != null && sourceSystem != system;
      stripped = stripDerivations custom;
    in
    if found == null || !argsProbe.success then
      null
    else
      {
        args = if differs then stripped.value else custom;
        dropped = if differs then stripped.dropped else [ ];
        inherit sourceSystem differs;
      };

  # The `overlays` and `homeModules` the source passed to the builder that
  # built its home for this user, read from the record that builder leaves
  # in the home (`nixpkgsLibExtensions.sourceOverlays`/`.sourceHomeModules`,
  # ext-options.nix): `{ overlays; homeModules; }`, or `null` when there is
  # no record -- no such home, a hand-rolled home, or one built by an older
  # library, which declares no such option. The option is looked up in
  # `options` first: a missing attribute is not catchable, so reading
  # `config` blindly would turn "no record" into an evaluation error. The
  # same home value the specialArgs recovery reads, so it is evaluated once.
  recoverRecorded =
    args:
    let
      r = readRecord args;
    in
    if r.status == "ok" then r.value else null;

  # `none`: no such home or one built by an older library (no record option);
  # `failed`: it declares the option but reading it threw; `ok`: `value`.
  readRecord =
    {
      sourceRoot,
      username,
      hostname,
    }:
    let
      found = sourceHomeFor { inherit sourceRoot username hostname; };
      home = found.home;
      declared = builtins.tryEval (
        found != null
        && lib.hasAttrByPath [
          "options"
          "nixpkgsLibExtensions"
          "sourceOverlays"
        ] home
        && lib.hasAttrByPath [
          "options"
          "nixpkgsLibExtensions"
          "sourceHomeModules"
        ] home
      );
      # The option's DEFAULT: the option is read-only, so it is the only value
      # it can have. `home.config` is avoided on purpose: home-manager wraps
      # it in its assertion and warning checks, which would evaluate (and
      # print) every warning of the source's home.
      read = builtins.tryEval (
        let
          o = home.options.nixpkgsLibExtensions;
        in
        builtins.seq (builtins.length o.sourceOverlays.default) (
          builtins.seq (builtins.length o.sourceHomeModules.default) {
            overlays = o.sourceOverlays.default;
            homeModules = o.sourceHomeModules.default;
          }
        )
      );
    in
    if !declared.success then
      { status = "failed"; }
    else if !declared.value then
      { status = "none"; }
    else if read.success then
      {
        status = "ok";
        value = read.value;
      }
    else
      { status = "failed"; };

  # What could not be read from the source's home for this user, as
  # `{ what; home; }` entries (`what`: "specialArgs" or "record"); `[ ]` when
  # all that exists was read. Reading is guarded by `tryEval`, which cannot
  # show the throw's message, so this is the only trace of the failure (an
  # infinite recursion is not caught at all and aborts the evaluation).
  recoveryFailures =
    {
      sourceRoot,
      username,
      hostname,
    }:
    let
      found = sourceHomeFor { inherit sourceRoot username hostname; };
      specialArgsProbe = builtins.tryEval (
        let
          a = found.home._module.specialArgs;
        in
        builtins.seq (builtins.attrNames a) true
      );
    in
    lib.optionals (found != null) (
      lib.optional (!specialArgsProbe.success) {
        what = "specialArgs";
        home = found.name;
      }
      ++ lib.optional ((readRecord { inherit sourceRoot username hostname; }).status == "failed") {
        what = "record";
        home = found.name;
      }
    );

  recoveryFailureMessage =
    {
      where,
      sourceRoot,
      failure,
    }:
    "nixpkgs-lib-extensions: ${where}: ${
      if failure.what == "specialArgs" then
        "the specialArgs"
      else
        "the record of its builder arguments (overlays, homeModules)"
    } of loginFlakeRef source `${toString sourceRoot.outPath}` could not be recovered: reading its `homeConfigurations.${failure.home}` threw, so its users get none from it (a missing-argument error may follow). The error itself cannot be shown from here; evaluate that home in the source to see it. Silence with `warnDroppedFromSource = false;` in the source's `{ source; ... }` loginFlakeRef wrapper (docs/getting-started.md, \"What a source flake brings\").";

  recoveryWarningMessage =
    {
      where,
      sourceRoot,
      sourceSystem,
      system,
      dropped,
    }:
    "nixpkgs-lib-extensions: ${where}: the specialArgs recovered from loginFlakeRef source `${toString sourceRoot.outPath}` come from a home built for `${sourceSystem}`, but this build is for `${system}`: derivation-valued argument(s) ${
      if dropped == [ ] then "(none)" else lib.concatMapStringsSep ", " (d: "`${d}`") dropped
    } were dropped, plain data was kept. Silence with `warnDroppedFromSource = false;` in the source's `{ source; ... }` loginFlakeRef wrapper (docs/getting-started.md, \"What a source flake brings\").";

  # The one warning for a source that still exports the retired
  # `nixpkgsLibExtensionsLoginContext` output. A static table: the output's
  # contents are never evaluated.
  retiredOutputWarningMessage =
    { where, sourceRoot }:
    "nixpkgs-lib-extensions: ${where}: loginFlakeRef source `${toString sourceRoot.outPath}` still exports `nixpkgsLibExtensionsLoginContext`, which is no longer read. Automatic replacements: `rootPath` (the source's own tree), `inputs` (its modules and overlays, and as a module argument of its files: the source's own `inputs` plus `self`), `specialArgs` (recovered from its `homeConfigurations`), `homeModules`/`overlays` (its `homeModules.default`/`overlays.default` outputs), `inputContributions` (a key of the `{ source; ... }` wrapper). No replacement: the core keys `nixpkgs`, `system`, `homeManager`, `patches`, `allowedUnfreePackages`, `permittedInsecurePackages`, `nixpkgsConfig` and `overlays` for a standalone home built by the consumer. See docs/getting-started.md, \"What a source flake brings\". Silence with `warnDroppedFromSource = false;` in the source's `{ source; ... }` loginFlakeRef wrapper.";

  # What is spliced into a source user's files: the source's `rootPath`/`inputs`
  # and recovered specialArgs, then the user's own `_defaults.nix` `specialArgs`
  # (their layers alone, not the builder call's) on top. The one precedence
  # rule, shared by the system-managed and the standalone path.
  spliceArgs = sourceArgs: userSpecialArgs: sourceArgs // userSpecialArgs;

  # Splices `overrides` (a source's `rootPath` and recovered
  # `specialArgs`) into a module VALUE and every module it transitively
  # `imports` by PATH -- needed because a real home.nix is rarely one
  # file: home-manager-config's own users/<u>/home.nix imports a sibling
  # `imports.nix`, which is where `rootPath` is actually used, one level
  # below the file mk-system.nix calls directly. Overriding only the
  # outer call's args (a plain `(import path) (moduleArgs // overrides)`)
  # never reaches that nested file: NixOS's own module collection
  # resolves ITS args the standard way (specialArgs/`_module.args`),
  # which is exactly the shared, unoverridable channel this feature
  # exists to route around. So each PATH/function `imports` entry a
  # module returns is wrapped the same way, recursively -- an entry that
  # is already a plain attrset (no args to resolve) is left alone except
  # for recursing into ITS OWN `imports`, in case one of those is a path.
  #
  # Calling the target function directly (bypassing nixpkgs'
  # `applyModuleArgs`) must still replicate ITS per-name resolution
  # (lib/modules.nix: `args.${name} or config._module.args.${name}`) --
  # `pkgs` for a home-manager module is delivered ONLY via
  # `_module.args` (home-manager's own nixpkgs.nix module sets it there,
  # never via specialArgs), so a naive `moduleArgs // overrides` (every
  # OTHER name already present in `moduleArgs`) broke every module
  # destructuring `{ pkgs, ... }:` with "called without required
  # argument 'pkgs'" -- caught against the REAL home-manager-config
  # repo (common/user/tmux/default.nix), which no synthetic fixture in
  # this suite happened to need `pkgs` to expose.
  #
  # An argument WITH a default (`{ optionalArg ? "none", ... }:`) is not
  # resolved by nixpkgs' module system at all (it demands `_module.args.<name>`
  # and fails); here it is left out of the call, so its default applies,
  # unless the module system's own arguments (specialArgs, `lib`, `options`,
  # ...) or `overrides` supply it (the `// moduleArgs // overrides` below).
  # `_module.args` is deliberately NOT consulted for it: the module is
  # called while its `imports` are being collected, when `config` cannot be
  # read (infinite recursion), and which keys the call receives decides
  # whether the default applies. So an argument delivered only through
  # `_module.args` (home-manager's `pkgs`) must be declared without a default.
  # A required argument that nothing supplies throws a named error.
  resolveArgsFor =
    overrides: f: moduleArgs:
    let
      required =
        name:
        moduleArgs.${name} or (moduleArgs.config._module.args.${name}
          or (throw "nixpkgs-lib-extensions: a module file needs the argument `${name}` (it has no default), but neither the module system, the specialArgs nor the library supplies it")
        );
    in
    (lib.mapAttrs (name: _: required name) (
      lib.filterAttrs (_: hasDefault: !hasDefault) (lib.functionArgs f)
    ))
    // moduleArgs
    // overrides;

  wrapModuleWithOverrides =
    overrides: value:
    # A module reference from a REAL flake input is a STRING, not a Nix
    # Path: `entry + "/home.nix"` (entryFiles above) coerces via `+` on
    # an attrset (the input itself), which yields a string-with-context,
    # never a Path value -- `lib.isPath` alone missed this entirely, the
    # gap a synthetic path-literal-only fixture could not have caught
    # (see checks/builders/tests/source-flake-users.nix's nested-imports
    # cycle, added after this was found against the REAL
    # home-manager-config repo). `import` accepts a string path exactly
    # like a Path value, so both resolve the same way. `import`ing a
    # path does not always yield a FUNCTION either -- a module file can
    # just be a plain attrset (`{ imports = [ ... ]; }`, no `{ ... }:`
    # wrapper) -- so that result is recursed into like any other value,
    # never called.
    if lib.isPath value || lib.isString value then
      {
        # what the module system would have taken from the path itself
        _file = toString value;
        key = toString value;
        imports = [ (wrapModuleWithOverrides overrides (import value)) ];
      }
    else if lib.isFunction value then
      moduleArgs: wrapModuleWithOverrides overrides (value (resolveArgsFor overrides value moduleArgs))
    else if lib.isAttrs value && value ? imports then
      value // { imports = map (wrapModuleWithOverrides overrides) value.imports; }
    else
      value;

in
{
  inherit
    resolveUser
    usersFromRegistry
    filterUsers
    usersWithHome
    loginUsersWithHome
    validateLoginUsers
    stringFlakeRefWarning
    resolveUsers
    loginFlakeRefSources
    discoverHostsForUser
    entryDirsFor
    sourceRootForUser
    sourceOptionsForUser
    sourceFileArgs
    checkSourceOverlayMode
    invalidSourceOverlayModeMessage
    unknownWrapperKeysMessage
    renameHint
    contextInputsAndRootPathFor
    sourceHomeModules
    sourceScopedOverlays
    recoverSpecialArgs
    recoverRecorded
    recoveryFailures
    recoveryFailureMessage
    recordedUse
    recoveryWarningMessage
    retiredOutputWarningMessage
    wrapModuleWithOverrides
    spliceArgs
    ;
}
