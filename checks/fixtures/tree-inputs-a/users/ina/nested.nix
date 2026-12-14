# The `inputs` this file sees, as "<onlyA>_<onlyB>_<consumerOnly>_<self marker>"
# ("-" = absent). checks/builders/tests/source-inputs-arg.nix.
# Nested one level below home.nix: the `inputs` argument must reach it too,
# also where it decides an `imports` entry.
{ inputs, ... }:
let
  probe =
    let
      m = n: if inputs ? ${n} then inputs.${n}.marker else "-";
    in
    "${m "onlyA"}_${m "onlyB"}_${m "consumerOnly"}_${inputs.self.marker or "-"}";
in
{
  imports = if inputs ? onlyA then [ { home.sessionVariables.INPUTS_IN_IMPORTS = "yes"; } ] else [ ];
  home.sessionVariables.INPUTS_NESTED = probe;
}
