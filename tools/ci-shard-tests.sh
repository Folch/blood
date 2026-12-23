#!/bin/sh
# tools/ci-shard-tests.sh - deterministically partition newline-separated test paths into N shards.
#
#   tools/ci-shard-tests.sh SHARD TOTAL [FILE]
#   tools/ci-shard-tests.sh --list-focused
#
# Reads newline-separated paths from FILE (or stdin when FILE is omitted or `-`), drops blank
# lines, deduplicates, weights each path by its regular-file byte size on disk (0 when absent),
# and assigns paths in Longest-Processing-Time-first (LPT) order: largest byte size first
# (ties broken by LC_ALL=C path order) to the shard with the smallest cumulative byte load
# (ties broken by fewest assigned files, then lowest 1-based shard index).
#
# Prints the LC_ALL=C-sorted paths assigned to SHARD (1 <= SHARD <= TOTAL <= 9999), one per line.
# Prints nothing and exits 0 when the input or the shard's slice is empty. Exits 2 on invalid
# arguments or unreadable input.
#
# `--list-focused` discovers the focused compiler and std test list from the repository root,
# refusing any path with a byte outside [A-Za-z0-9._/-] (including newlines).
set -eu
LC_ALL=C; export LC_ALL

usage() { awk 'NR == 1 { next } !/^#/ { exit } { sub(/^# ?/, ""); print }' "$0"; }
die() { printf 'tools/ci-shard-tests.sh: %s\n' "$*" >&2; exit 2; }

if [ $# -eq 1 ] && { [ "$1" = "-h" ] || [ "$1" = "--help" ]; }; then
  usage
  exit 0
fi

if [ $# -eq 1 ] && [ "$1" = "--list-focused" ]; then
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

  find compiler/query compiler/store_v2 compiler/dev_arm64 -type f \
    \( -name '*_tests.blood' -o -name '*_test.blood' -o -name '*_spec.blood' -o -name 'tests.blood' -o -path '*/tests/*.blood' \) \
    -exec sh -c '
      for f do
        case $f in
          *[!A-Za-z0-9._/-]*)
            printf "tools/ci-shard-tests.sh: refusing path with unsupported characters: %s\n" "$f" >&2
            exit 2
            ;;
        esac
        printf "%s\n" "$f"
      done
    ' _ {} + > "$tmp/focused.raw" || die "focused test discovery failed"
  for f in compiler/drive/query_v2_tests.blood compiler/own/strict_tests.blood std/core_tests.blood; do
    [ -f "$f" ] || die "focused test file not found: $f"
    printf '%s\n' "$f" >> "$tmp/focused.raw"
  done
  LC_ALL=C sort -u "$tmp/focused.raw"
  exit 0
fi

[ $# -ge 2 ] && [ $# -le 3 ] || { usage >&2; exit 2; }

shard=$1
total=$2
input=${3:--}

case $total in
  [1-9]|[1-9][0-9]|[1-9][0-9][0-9]|[1-9][0-9][0-9][0-9]) ;;
  *) die "invalid TOTAL: $total (expected integer 1..9999)" ;;
esac
case $shard in
  [1-9]|[1-9][0-9]|[1-9][0-9][0-9]|[1-9][0-9][0-9][0-9]) ;;
  *) die "invalid SHARD: $shard (expected integer 1..TOTAL)" ;;
esac
if ! [ "$shard" -le "$total" ] 2>/dev/null; then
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
  awk 'NF > 0' > "$tmp/nonblank"
else
  awk 'NF > 0' < "$input" > "$tmp/nonblank"
fi
LC_ALL=C sort -u "$tmp/nonblank" > "$tmp/paths"

if [ ! -s "$tmp/paths" ]; then
  exit 0
fi

while IFS= read -r p || [ -n "$p" ]; do
  if [ -f "$p" ] && [ -r "$p" ]; then
    sz=$(wc -c < "$p" 2>/dev/null) || sz=0
    sz=$((sz + 0))
  else
    sz=0
  fi
  printf '%s\t%s\n' "$sz" "$p"
done < "$tmp/paths" > "$tmp/sized"

tab=$(printf '\t')
LC_ALL=C sort -t "$tab" -k1,1nr -k2 "$tmp/sized" > "$tmp/sorted"
awk -F '\t' -v shard="$shard" -v total="$total" '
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
' "$tmp/sorted" > "$tmp/mine"
LC_ALL=C sort "$tmp/mine"
