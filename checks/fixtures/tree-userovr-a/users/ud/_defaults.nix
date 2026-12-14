# Keys only the host can decide: a system-managed home warns about them.
{
  system = "x86_64-linux";
  nixpkgsConfig = { };
  allowedUnfreePackages = [ "uo-unfree" ];
  permittedInsecurePackages = [ "uo-insecure-1.0" ];
  tags = [ "uo-tag" ];
  homeAutoUpgrade = false;
}
