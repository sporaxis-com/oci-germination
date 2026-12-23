#!/usr/bin/env bash
# build-pg18-pgrdf-console.sh — build bundle-pg18-pgrdf-console for this
# machine's architecture and load it as ociger-pg18-pgrdf-console:local.
#
# The console image the bundle COPYs from is the Dockerfile's own pinned
# default. To try another one (a release candidate, a local build), name it:
#
#   PGRDF_CONSOLE_IMAGE=<image ref> bash scripts/build-pg18-pgrdf-console.sh
#
# Nothing is pushed.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

platform="${OCI_GER_PLATFORM:-}"
if [[ -z "$platform" ]]; then
  case "$(docker info --format '{{.Architecture}}')" in
    aarch64|arm64)
      platform="linux/arm64"
      ;;
    x86_64|amd64)
      platform="linux/amd64"
      ;;
    *)
      echo "unsupported docker architecture; set OCI_GER_PLATFORM explicitly" >&2
      exit 1
      ;;
  esac
fi

args=()
if [[ -n "${PGRDF_CONSOLE_IMAGE:-}" ]]; then
  echo "console image overridden: $PGRDF_CONSOLE_IMAGE (not the Dockerfile's pin)" >&2
  args+=(--build-arg "PGRDF_CONSOLE_IMAGE=$PGRDF_CONSOLE_IMAGE")
fi

bash scripts/generate.sh
docker buildx build \
  --load \
  --platform "$platform" \
  -f bundles/bundle-pg18-pgrdf-console/Dockerfile \
  --build-arg "GIT_SHA=$(git rev-parse HEAD 2>/dev/null || echo unknown)" \
  "${args[@]+"${args[@]}"}" \
  -t ociger-pg18-pgrdf-console:local \
  .
