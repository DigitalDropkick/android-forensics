#!/usr/bin/env bash
# Compatibility launcher retained for operators who used the previous v2 name.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR

printf 'NOTICE: android_forensic_extract_v2.sh now launches the maintained collector.\n' >&2
exec "$SCRIPT_DIR/android_forensic_extract.sh" "$@"
