#!/bin/bash
# Canonical full verification gate (T4 / CI / local).
set -euo pipefail
exec "$(dirname "$0")/check-fast.sh" --all "$@"
