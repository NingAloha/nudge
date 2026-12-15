#!/bin/bash
set -eu
umask 077
rounds=${1:-1}
extra=${2:-}
if [[ -z "${NUDGE_BASE_URL:-}" || -z "${NUDGE_MODEL:-}" ]]; then
    echo "请先设置 NUDGE_BASE_URL 和 NUDGE_MODEL。"
    exit 2
fi
if [[ -n "$extra" && ! -r "$extra" ]]; then echo "找不到用例文件"; exit 2; fi
build_dir=$(mktemp -d)
trap 'rm -f "$build_dir/live"; rmdir "$build_dir"' EXIT
bash "$(dirname "$0")/build.sh" live "$build_dir/live"
echo "目标 $NUDGE_BASE_URL，模型 $NUDGE_MODEL，每轮 16 条加自定义用例，可能产生 API 费用。"
if [[ -z "${NUDGE_API_KEY:-}" ]]; then
    read -r -s -p "API Key（输入隐藏）: " NUDGE_API_KEY
    echo
fi
report=$(mktemp "${TMPDIR:-/tmp}/nudge-report.XXXXXXXX")
NUDGE_API_KEY="$NUDGE_API_KEY" "$build_dir/live" "$rounds" "$extra" "$report"
