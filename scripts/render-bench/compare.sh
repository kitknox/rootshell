#!/bin/bash
# Print render bench results as a table: one label, or two side by side.
#
# Usage: scripts/render-bench/compare.sh <label> [<other label>]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESULTS_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)/.build/render-bench/results"
[[ $# -ge 1 ]] || { sed -n '2,4p' "$0"; exit 1; }

COLUMNS_SPEC='["frames_per_s","frames_partial_per_s","frames_skipped_per_s","updates_per_s","mpix_per_s","gpu_ms_per_s","cpu_ms_per_s","link_ticks_per_s","wakeups_per_s","mb_per_s","verify_frames","verify_mismatches","cursor_fetch_passes","cursor_texture_passes"]'
HEADER='scenario\tpanes\tframes/s\tpartial/s\tskipped/s\tupdates/s\tMpx/s\tgpu ms/s\tcpu ms/s\tticks/s\twakeups/s\tMB/s\tverified\tmismatch\tfetch\ttexture'

if [[ $# -eq 1 ]]; then
    { printf "$HEADER\n"
      jq -r --argjson cols "$COLUMNS_SPEC" 'def r: if type == "number" then (. * 100 | round) / 100 else . end;
        [.scenario, .panes] + [.[$cols[]] | r] | @tsv' "$RESULTS_DIR/$1.jsonl"
    } | column -t -s $'\t'
    exit 0
fi

# Two labels: "before -> after" per column, matched on scenario and panes.
{ printf "$HEADER\n"
  jq -r -s --argjson cols "$COLUMNS_SPEC" --slurpfile other "$RESULTS_DIR/$2.jsonl" '
    def r: if type == "number" then (. * 100 | round) / 100 else . end;
    .[] as $a
    | ($other | map(select(.scenario == $a.scenario and .panes == $a.panes)) | first) as $b
    | select($b != null)
    | [$a.scenario, $a.panes] + [$cols[] | "\($a[.] | r) -> \($b[.] | r)"] | @tsv' "$RESULTS_DIR/$1.jsonl"
} | column -t -s $'\t'
