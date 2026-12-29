# Has to work with GNU Make 3.81, the version that comes with macOS.

# Exported so that bootstrap/up.sh uses the same name.
export CLUSTER_NAME := gitops-platform

.PHONY: up status down

# Safe to run again: it keeps a cluster that already exists.
up:
	@bootstrap/up.sh

# Name the context, so this never reports on another cluster that kubectl
# happens to be pointing at.
status:
	@bootstrap/check-tools.sh kubectl
	@kubectl --context kind-$(CLUSTER_NAME) get nodes --output wide || \
		{ echo "Can't read the cluster. Has it been created with make up?" >&2; exit 1; }

# Also removes the cluster's entry from the kubectl settings.
down:
	@bootstrap/check-tools.sh docker kind
	@kind delete cluster --name $(CLUSTER_NAME)
