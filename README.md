# gjg-k8s-gitops-observability

Example Kubernetes GitOps and observability setup. Work in progress.

## Prerequisites

`make up` checks that these are installed before it creates anything. The versions are the ones CI tests with.

- [Docker](https://docs.docker.com/get-started/get-docker/), running
- [kind](https://kind.sigs.k8s.io/docs/user/quick-start/#installation) v0.33.0
- [kubectl](https://kubernetes.io/docs/tasks/tools/) v1.37.4

You also need `make` and `bash`. The versions that come with macOS are fine.

## Local cluster

```sh
make up      # create a cluster with one control-plane node and two workers
make status  # show its nodes
make down    # remove it
```

The cluster is defined in [`cluster/kind.yaml`](cluster/kind.yaml).
