# Decides inf's account kind from the source's own inputs: only the source has
# `onlyA`. Reached through `rootPath` from users/inf/_defaults.nix.
# checks/builders/tests/account-kind-source.nix.
ctx: ctx.username == "inf" && ctx.inputs ? onlyA
