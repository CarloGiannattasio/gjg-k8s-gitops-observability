# Pinned by digest, because a tag can be moved to other content. The digest
# covers every architecture, so amd64 and arm64 both build from it.
FROM python:3.14.11-slim-trixie@sha256:6d1ef73b35eb9aa9e2e268517bc82e2e8ec7a74dbac397b46c70b020331084d0

# GitHub uses this label to link the published package to its repository.
LABEL org.opencontainers.image.source=https://github.com/CarloGiannattasio/gjg-k8s-gitops-observability

WORKDIR /srv

# Installed before the code is copied, so a code change reuses this layer.
COPY requirements.txt .
RUN pip install --no-cache-dir --require-hashes -r requirements.txt

COPY sample_app/ sample_app/

# A number, not a name: Kubernetes can't tell whether a named user is root, so
# runAsNonRoot would reject the image.
USER 10001:10001

EXPOSE 8000

# The list form runs uvicorn directly as PID 1, so it receives SIGTERM. Through a
# shell, the shell would get the signal and uvicorn would never hear about it.
# One process, because each worker would keep its own separate metrics.
# The shutdown limit is below the 30 seconds Kubernetes waits before it kills.
CMD ["uvicorn", "sample_app.main:create_app", "--factory", \
     "--host", "0.0.0.0", "--port", "8000", \
     "--workers", "1", "--timeout-graceful-shutdown", "20"]
