# Has to work with GNU Make 3.81, the version that comes with macOS.

# Exported so that the scripts in bootstrap/ use the same name.
export CLUSTER_NAME := gitops-platform

# Name the context, so this never acts on another cluster that kubectl happens
# to be pointing at.
KUBECTL := kubectl --context kind-$(CLUSTER_NAME)

.PHONY: up cluster status argocd-ui argocd-password down

# Safe to run again: it keeps a cluster that already exists. BRANCH and IMAGE_TAG
# are optional, and described in README.md.
up:
	@bootstrap/up.sh

# Only the first step of "make up": a cluster with nothing on it.
cluster:
	@bootstrap/create-cluster.sh

status:
	@bootstrap/check-tools.sh kubectl
	@$(KUBECTL) get nodes --output wide || \
		{ echo "Can't read the cluster. Has it been created with make up?" >&2; exit 1; }
	@echo
	@$(KUBECTL) get applications.argoproj.io --namespace argocd || \
		echo "Can't read the applications. Has Argo CD been installed with make up?" >&2

# Runs until it is stopped with Ctrl+C.
argocd-ui:
	@bootstrap/check-tools.sh kubectl
	@echo "Open http://localhost:8080 and log in as admin. For the password, run make argocd-password."
	@$(KUBECTL) port-forward service/argocd-server --namespace argocd 8080:80

# Argo CD generates this password when it is first installed.
argocd-password:
	@bootstrap/check-tools.sh kubectl
	@$(KUBECTL) get secret argocd-initial-admin-secret --namespace argocd \
		--output go-template='{{.data.password | base64decode}}{{"\n"}}'

# Also removes the cluster's entry from the kubectl settings.
down:
	@bootstrap/check-tools.sh docker kind
	@kind delete cluster --name $(CLUSTER_NAME)
