#!/bin/bash
# Default to a read-only check. Only "format" rewrites Swift files.
set -euo pipefail
cd "$(dirname "$0")/.."

case "${1:-lint}" in
  lint) options=(lint --strict) ;;
  format) options=(format --in-place) ;;
  *) echo "Usage: bash Scripts/swift-style.sh [lint|format]" >&2; exit 2 ;;
esac

xcrun swift-format "${options[@]}" --configuration .swift-format --recursive \
  Nudge/Nudge Nudge/Shared Nudge/Widget Nudge/Tests
