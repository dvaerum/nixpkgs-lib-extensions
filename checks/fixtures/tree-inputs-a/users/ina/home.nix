# The `inputs` this file sees, as "<onlyA>_<onlyB>_<consumerOnly>_<self marker>"
# ("-" = absent). checks/builders/tests/source-inputs-arg.nix.
{ inputs, ... }:
let
  probe =
    let
      m = n: if inputs ? ${n} then inputs.${n}.marker else "-";
    in
    "${m "onlyA"}_${m "onlyB"}_${m "consumerOnly"}_${inputs.self.marker or "-"}";
in
{
  imports = [ ./nested.nix ];
  home.username = "ina";
  home.homeDirectory = "/home/ina";
  home.stateVersion = "24.05";
  home.sessionVariables.INPUTS_HOME = probe;
}
