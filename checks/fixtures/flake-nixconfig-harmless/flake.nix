# A flake whose nixConfig has nothing the auto-upgrade would miss: one
# setting Nix applies even without --accept-flake-config, and one empty
# value. Must NOT trigger the warning.
{
  nixConfig = {
    bash-prompt = "fixture> ";
    extra-substituters = [ ];
  };
  outputs = _: { };
}
