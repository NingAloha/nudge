#!/bin/bash
set -eu
build_dir=$(mktemp -d)
trap 'rm -f "$build_dir/checks"; rmdir "$build_dir"' EXIT
bash "$(dirname "$0")/build.sh" offline "$build_dir/checks"
"$build_dir/checks"
