#!/bin/sh
# tools/ci-shard-tests.sh - deterministically partition newline-separated test paths into N shards.
#
#   tools/ci-shard-tests.sh SHARD TOTAL [FILE]
#
# Reads newline-separated paths from FILE (or stdin when FILE is omitted or `-`), drops blank
# lines, deduplicates, weights each path by its regular-file byte size on disk (0 when absent),
# and assigns paths in Longest-Processing-Time-first (LPT) order: largest byte size first
# (ties broken by LC_ALL=C path order) to the shard with the smallest cumulative byte load
# (ties broken by fewest assigned files, then lowest 1-based shard index).
#
# Prints the LC_ALL=C-sorted paths assigned to SHARD (1 <= SHARD <= TOTAL), one per line.
# Prints nothing and exits 0 when the input or the shard's slice is empty. Exits 2 on invalid
# arguments or unreadable input.
set -eu
LC_ALL=C; export LC_ALL

usage() { awk 'NR == 1 { next } !/^#/ { exit } { sub(/^# ?/, ""); print }' "$0"; }
die() { printf 'tools/ci-shard-tests.sh: %s\n' "$*" >&2; exit 2; }

if [ $# -eq 1 ] && { [ "$1" = "-h" ] || [ "$1" = "--help" ]; }; then
  usage
  exit 0
fi

[ $# -ge 2 ] && [ $# -le 3 ] || { usage >&2; exit 2; }

shard=$1
total=$2
input=${3:--}

case $shard in
  ''|0*|*[!0-9]*) die "invalid SHARD: $shard (expected integer 1..TOTAL)" ;;
esac
case $total in
  ''|0*|*[!0-9]*) die "invalid TOTAL: $total (expected integer >= 1)" ;;
esac
if [ "$shard" -gt "$total" ]; then
  die "SHARD ($shard) exceeds TOTAL ($total)"
fi

if [ "$input" != "-" ]; then
  [ -e "$input" ] || die "input file not found: $input"
  [ ! -d "$input" ] || die "input path is a directory: $input"
  [ -r "$input" ] || die "input file is not readable: $input"
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/ci-shard.XXXXXX")
cleanup() {
  trap '' HUP INT TERM
  trap - EXIT
  rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

if [ "$input" = "-" ]; then
  awk 'NF > 0' | LC_ALL=C sort -u > "$tmp/paths"
else
  awk 'NF > 0' < "$input" | LC_ALL=C sort -u > "$tmp/paths"
fi

if [ ! -s "$tmp/paths" ]; then
  exit 0
fi

while IFS= read -r p; do
  if [ -f "$p" ] && [ -r "$p" ]; then
    sz=$(wc -c < "$p" 2>/dev/null) || sz=0
    sz=$((sz + 0))
  else
    sz=0
  fi
  printf '%s\t%s\n' "$sz" "$p"
done < "$tmp/paths" > "$tmp/sized"

tab=$(printf '\t')
LC_ALL=C sort -t "$tab" -k1,1nr -k2,2 "$tmp/sized" \
  | awk -F '\t' -v shard="$shard" -v total="$total" '
      BEGIN {
        for (i = 1; i <= total; i++) {
          load[i] = 0
          cnt[i] = 0
        }
      }
      {
        sz = $1 + 0
        path = substr($0, index($0, "\t") + 1)
        best = 1
        for (i = 2; i <= total; i++) {
          if (load[i] < load[best] || (load[i] == load[best] && cnt[i] < cnt[best])) {
            best = i
          }
        }
        load[best] += sz
        cnt[best]++
        if (best == shard) print path
      }
    ' \
  | LC_ALL=C sort
