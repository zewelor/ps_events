#!/usr/bin/env bash
set -euo pipefail

context="$1"
destination="$2"
definition="$(mktemp -d)"
trap 'rm -rf -- "$definition"' EXIT

# Give BuildKit the real basename so it applies Dockerfile-specific ignore rules.
# Keep the probe outside the context so COPY sees the original files unchanged.
if [[ -f "$context/Dockerfile.dockerignore" ]]; then
  cp -- "$context/Dockerfile.dockerignore" "$definition/"
fi
cat > "$definition/Dockerfile" <<'DOCKERFILE'
FROM scratch
COPY . /
DOCKERFILE

docker build --file "$definition/Dockerfile" --progress=quiet \
  --output "type=local,dest=$destination" "$context" >/dev/null
