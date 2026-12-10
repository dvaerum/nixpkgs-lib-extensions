# A flake whose nixConfig holds settings Nix ignores without
# --accept-flake-config (the two extra-* ones), plus one it always
# applies and one that is empty -- neither of which may appear in the
# auto-upgrade's "you are missing these" warning.
{
  nixConfig = {
    extra-substituters = [ "https://cache.example.org" ];
    extra-trusted-public-keys = [ "cache.example.org-1:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=" ];
    bash-prompt = "fixture> ";
    extra-trusted-substituters = [ ];
  };
  outputs = _: { };
}
