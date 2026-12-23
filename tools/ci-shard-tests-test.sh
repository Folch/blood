#!/bin/sh
# tools/ci-shard-tests-test.sh - deterministic unit tests for tools/ci-shard-tests.sh.
#
#   sh tools/ci-shard-tests-test.sh
set -eu
LC_ALL=C; export LC_ALL

repo=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
script=$repo/tools/ci-shard-tests.sh

tmp=$(mktemp -d "${TMPDIR:-/tmp}/ci-shard-tests-test.XXXXXX")
cleanup() {
  trap '' HUP INT TERM
  trap - EXIT
  rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s: %s\n' "$1" "$2" >&2; }

check_eq() {
  name=$1
  want=$2
  got=$3
  if [ "$want" = "$got" ]; then
    ok "$name"
  else
    bad "$name" "expected [$want], got [$got]"
  fi
}

check_fail() {
  name=$1
  shift
  rc=0
  "$@" > /dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 2 ]; then
    ok "$name"
  else
    bad "$name" "expected exit 2, got $rc"
  fi
}

# Verify union across shards 1..total is complete (equals sorted unique input) and disjoint (0 dupes).
check_partition() {
  name=$1
  total=$2
  infile=$3
  awk 'NF > 0' "$infile" | LC_ALL=C sort -u > "$tmp/want"
  : > "$tmp/all"
  i=1
  while [ "$i" -le "$total" ]; do
    sh "$script" "$i" "$total" "$infile" > "$tmp/s.$i"
    # Each shard must be LC_ALL=C sorted.
    LC_ALL=C sort "$tmp/s.$i" > "$tmp/s.$i.sorted"
    if ! cmp -s "$tmp/s.$i" "$tmp/s.$i.sorted"; then
      bad "$name" "shard $i is not LC_ALL=C sorted"
      return
    fi
    cat "$tmp/s.$i" >> "$tmp/all"
    i=$((i + 1))
  done
  LC_ALL=C sort "$tmp/all" > "$tmp/all.sorted"
  LC_ALL=C sort -u "$tmp/all" > "$tmp/all.uniq"
  if ! cmp -s "$tmp/all.sorted" "$tmp/all.uniq"; then
    bad "$name" "duplicate entries across shards"
    return
  fi
  if ! cmp -s "$tmp/want" "$tmp/all.uniq"; then
    bad "$name" "union of shards does not match deduplicated input"
    return
  fi
  ok "$name"
}

# 1. Argument validation
check_fail "reject missing args" sh "$script"
check_fail "reject 1 arg" sh "$script" 1
check_fail "reject too many args" sh "$script" 1 4 a b
check_fail "reject shard 0" sh "$script" 0 4
check_fail "reject total 0" sh "$script" 1 0
check_fail "reject leading zero shard" sh "$script" 01 4
check_fail "reject leading zero total" sh "$script" 1 04
check_fail "reject non-numeric shard" sh "$script" a 4
check_fail "reject shard > total" sh "$script" 5 4
check_fail "reject missing input file" sh "$script" 1 4 "$tmp/does-not-exist"
check_fail "reject directory input" sh "$script" 1 4 "$tmp"

if sh "$script" --help | grep -q 'SHARD TOTAL'; then
  ok "--help prints usage"
else
  bad "--help prints usage" "missing usage text"
fi

# 2. Empty input (0 tests)
: > "$tmp/empty"
check_partition "0 tests across 4 shards" 4 "$tmp/empty"
got=$(sh "$script" 1 4 < "$tmp/empty")
check_eq "0 tests via stdin is empty" "" "$got"

# 3. Single test (1 < N)
printf 'a_tests.blood\n' > "$tmp/one"
check_partition "1 test across 4 shards" 4 "$tmp/one"
check_eq "1 test goes to shard 1" "a_tests.blood" "$(sh "$script" 1 4 "$tmp/one")"
check_eq "1 test leaves shard 2 empty" "" "$(sh "$script" 2 4 "$tmp/one")"
check_eq "1 test leaves shard 4 empty" "" "$(sh "$script" 4 4 "$tmp/one")"

# 4. Fewer tests than shards (3 < 4), all absent/0-byte (must distribute across shards 1..3, not pile on 1)
printf 'c_tests.blood\na_tests.blood\nb_tests.blood\n' > "$tmp/three"
check_partition "3 zero-byte tests across 4 shards" 4 "$tmp/three"
check_eq "zero-byte shard 1 gets a" "a_tests.blood" "$(sh "$script" 1 4 "$tmp/three")"
check_eq "zero-byte shard 2 gets b" "b_tests.blood" "$(sh "$script" 2 4 "$tmp/three")"
check_eq "zero-byte shard 3 gets c" "c_tests.blood" "$(sh "$script" 3 4 "$tmp/three")"
check_eq "zero-byte shard 4 is empty" "" "$(sh "$script" 4 4 "$tmp/three")"

# 5. Equal to N shards + duplicates + blank lines + stdin `-`
printf '\nb.blood\n\na.blood\na.blood\nd.blood\nc.blood\n   \n' > "$tmp/dups"
check_partition "4 tests with blanks and duplicates across 4 shards" 4 "$tmp/dups"
check_eq "stdin dash matches file" "$(sh "$script" 2 4 "$tmp/dups")" "$(sh "$script" 2 4 - < "$tmp/dups")"

# 6. Single shard (TOTAL=1) returns full sorted deduplicated list
check_partition "single shard TOTAL=1" 1 "$tmp/dups"

# 7. LPT byte-size balancing with skewed real files
mkdir -p "$tmp/skew"
# Create 6 files: 1000, 500, 400, 300, 200, 100 bytes -> exact 4-shard LPT:
# shard 1: 1000 (1000)
# shard 2: 500 (500)
# shard 3: 400 + 100 (500)
# shard 4: 300 + 200 (500)
mkbytes() { awk -v n="$1" 'BEGIN { for (i = 0; i < n; i++) printf "x" }' > "$2"; }
mkbytes 1000 "$tmp/skew/f1000.blood"
mkbytes 500  "$tmp/skew/f0500.blood"
mkbytes 400  "$tmp/skew/f0400.blood"
mkbytes 300  "$tmp/skew/f0300.blood"
mkbytes 200  "$tmp/skew/f0200.blood"
mkbytes 100  "$tmp/skew/f0100.blood"
printf '%s\n' \
  "$tmp/skew/f0100.blood" \
  "$tmp/skew/f0200.blood" \
  "$tmp/skew/f0300.blood" \
  "$tmp/skew/f0400.blood" \
  "$tmp/skew/f0500.blood" \
  "$tmp/skew/f1000.blood" > "$tmp/skew.list"
check_partition "skewed 6 files across 4 shards" 4 "$tmp/skew.list"
check_eq "LPT puts heaviest file alone on shard 1" "$tmp/skew/f1000.blood" "$(sh "$script" 1 4 "$tmp/skew.list")"
check_eq "LPT puts 500B file on shard 2" "$tmp/skew/f0500.blood" "$(sh "$script" 2 4 "$tmp/skew.list")"
check_eq "LPT balances 400B+100B on shard 3" "$(printf '%s
%s' "$tmp/skew/f0100.blood" "$tmp/skew/f0400.blood")" "$(sh "$script" 3 4 "$tmp/skew.list")"
check_eq "LPT balances 300B+200B on shard 4" "$(printf '%s
%s' "$tmp/skew/f0200.blood" "$tmp/skew/f0300.blood")" "$(sh "$script" 4 4 "$tmp/skew.list")"

# 8. Live repo focused test set (run from repo root so relative paths resolve to real byte sizes)
(
  CDPATH='' cd -- "$repo"
  {
    find compiler/query compiler/store_v2 compiler/dev_arm64 -type f \
      \( -name '*_tests.blood' -o -name '*_test.blood' -o -name '*_spec.blood' -o -name 'tests.blood' -o -path '*/tests/*.blood' \)
    printf '%s\n' compiler/drive/query_v2_tests.blood compiler/own/strict_tests.blood std/core_tests.blood
  } | LC_ALL=C sort -u > "$tmp/focused.list"
  # Verify disjoint & complete partition + unconditional LPT spread bound (max - min <= max_file).
  : > "$tmp/focused.all"
  max_b=0
  min_b=-1
  max_file_b=0
  i=1
  while [ "$i" -le 4 ]; do
    sh "$script" "$i" 4 "$tmp/focused.list" > "$tmp/focused.$i"
    cat "$tmp/focused.$i" >> "$tmp/focused.all"
    sb=0
    while IFS= read -r f; do
      sz=$(wc -c < "$f")
      sz=$((sz + 0))
      sb=$((sb + sz))
      if [ "$sz" -gt "$max_file_b" ]; then max_file_b=$sz; fi
    done < "$tmp/focused.$i"
    if [ "$sb" -gt "$max_b" ]; then max_b=$sb; fi
    if [ "$min_b" -lt 0 ] || [ "$sb" -lt "$min_b" ]; then min_b=$sb; fi
    i=$((i + 1))
  done
  LC_ALL=C sort "$tmp/focused.all" > "$tmp/focused.all.s"
  LC_ALL=C sort -u "$tmp/focused.all" > "$tmp/focused.all.u"
  cmp -s "$tmp/focused.all.s" "$tmp/focused.all.u"
  cmp -s "$tmp/focused.list" "$tmp/focused.all.u"
  [ $((max_b - min_b)) -le "$max_file_b" ]
) && ok "live focused suite: disjoint, complete, and byte-balanced across 4 shards" \
  || bad "live focused suite: disjoint, complete, and byte-balanced across 4 shards" "partition or balance check failed"

printf 'ci-shard-tests-test: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
