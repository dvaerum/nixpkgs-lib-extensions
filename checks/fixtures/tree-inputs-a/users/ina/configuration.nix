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
  users.groups."inputs-probe-${probe}" = { };
}
