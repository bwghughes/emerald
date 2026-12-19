#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
"${ROOT_DIR}/scripts/build-app.sh" "${1:-release}"
open "${ROOT_DIR}/dist/Emerald.app"
