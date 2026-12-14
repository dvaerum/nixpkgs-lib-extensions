# The consumer-tree twin of tree-inputs-a/account-kind.nix: only the consumer
# has `consumerOnly`. checks/builders/tests/account-kind-source.nix.
ctx: ctx.username == "ing" && ctx.inputs ? consumerOnly
