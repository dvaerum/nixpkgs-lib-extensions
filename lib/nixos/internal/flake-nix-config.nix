# The building flake's `nixConfig`, as the two auto-upgrade engines see
# it: what Nix would silently ignore without --accept-flake-config, and
# the warning that says so. Shared so the system and home halves cannot
# disagree about either.
{ lib }:
let
  # Nix applies these even without --accept-flake-config (`nix help
  # flake`, "nixConfig"). Should a future Nix grow the list, the cost is
  # a spurious warning, never a missed one.
  alwaysApplied = [
    "bash-prompt"
    "bash-prompt-prefix"
    "bash-prompt-suffix"
    "flake-registry"
    "commit-lock-file-summary"
  ];
  isEmpty = v: v == null || v == "" || v == [ ] || v == { };
in
{
  # `flake` is a flake input (`inputs.self`) or a path; `{ }` when there is
  # none, or it has no flake.nix. Importing flake.nix as plain Nix reads
  # `nixConfig` without evaluating any output.
  read =
    flake:
    let
      file = "${flake}/flake.nix";
    in
    if flake != null && builtins.pathExists file then (import file).nixConfig or { } else { };

  ignoredSettings =
    nixConfig:
    lib.filter (n: !(lib.elem n alwaysApplied) && !(isEmpty nixConfig.${n})) (lib.attrNames nixConfig);

  warning =
    {
      settings,
      option,
      builderArg,
      runsAs,
    }:
    ''
      nixpkgs-lib-extensions: flake.nix sets nixConfig (${lib.concatStringsSep ", " settings}), but ${option} is false, so the auto-upgrade ignores those settings.

      Setting it to true (builder argument: ${builderArg}) passes --accept-flake-config, and the upgrade then uses the flake's extra binary caches and signing keys -- downloading instead of building from source.

      Know what you are enabling: it applies EVERY nixConfig setting, ${runsAs}, not just caches. A nixConfig can also, for example:
        - require-sigs = false          accept unsigned packages
        - sandbox = false               run builds without isolation
        - post-build-hook = <program>   run a program after every build
        - ssl-cert-file = <file>        trust other TLS certificates
      Enable it only for a flake whose nixConfig you control and review. To use the caches without it, add them to the system's nix.settings instead.
    '';
}
