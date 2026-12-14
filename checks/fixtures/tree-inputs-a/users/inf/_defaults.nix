# Function-form _defaults.nix deciding the account kind from a file reached
# through `rootPath`, using `inputs`. The guard keeps a wrong `rootPath` a
# wrong VALUE (not a hard error) in checks/builders/tests/account-kind-source.nix.
ctx:
let
  decide = ctx.rootPath + "/account-kind.nix";
in
{
  isSystemUser = builtins.pathExists decide && import decide ctx;
}
