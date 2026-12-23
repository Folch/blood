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

check_nonzero() {
  name=$1
  shift
  rc=0
  "$@" > /dev/null 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    ok "$name"
  else
    bad "$name" "expected non-zero exit, got 0"
  fi
}

# Verify union across shards 1..total is complete (equals sorted unique input) and disjoint (0 dupes).
check_partition() {
  name=$1
  total=$2
  infile=$3
  awk 'NF > 0' < "$infile" > "$tmp/want.raw"
  LC_ALL=C sort -u "$tmp/want.raw" > "$tmp/want"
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

mkbytes() { awk -v n="$1" 'BEGIN { for (i = 0; i < n; i++) printf "x" }' > "$2"; }

# 1. Argument validation
check_fail "reject missing args" sh "$script"
check_fail "reject 1 arg" sh "$script" 1
check_fail "reject too many args" sh "$script" 1 4 a b
check_fail "reject shard 0" sh "$script" 0 4
check_fail "reject total 0" sh "$script" 1 0
check_fail "reject leading zero shard" sh "$script" 01 4
check_fail "reject leading zero total" sh "$script" 1 04
check_fail "reject non-numeric shard" sh "$script" a 4
check_fail "reject non-numeric total" sh "$script" 1 a
check_fail "reject negative shard" sh "$script" -1 4
check_fail "reject negative total" sh "$script" 1 -4
check_fail "reject empty shard" sh "$script" "" 4
check_fail "reject empty total" sh "$script" 1 ""
check_fail "reject plus-prefixed shard" sh "$script" +1 4
check_fail "reject shard > total" sh "$script" 5 4
check_fail "reject overflow shard" sh "$script" 99999999999999999999999999 4
check_fail "reject overflow total" sh "$script" 1 99999999999999999999999999
check_fail "reject overflow both" sh "$script" 99999999999999999999999999 99999999999999999999999999
check_fail "reject total > 9999 cap" sh "$script" 1 10000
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

# 4. Fewer tests than shards (2 and 3 < 4) and N + 1 (5 > 4)
printf 'b_tests.blood\na_tests.blood\n' > "$tmp/two"
check_partition "2 zero-byte tests across 4 shards" 4 "$tmp/two"
check_eq "2-file set shard 1 gets a" "a_tests.blood" "$(sh "$script" 1 4 "$tmp/two")"
check_eq "2-file set shard 2 gets b" "b_tests.blood" "$(sh "$script" 2 4 "$tmp/two")"
check_eq "2-file set shard 3 is empty" "" "$(sh "$script" 3 4 "$tmp/two")"
check_eq "2-file set shard 4 is empty" "" "$(sh "$script" 4 4 "$tmp/two")"

printf 'c_tests.blood\na_tests.blood\nb_tests.blood\n' > "$tmp/three"
check_partition "3 zero-byte tests across 4 shards" 4 "$tmp/three"
check_eq "zero-byte shard 1 gets a" "a_tests.blood" "$(sh "$script" 1 4 "$tmp/three")"
check_eq "zero-byte shard 2 gets b" "b_tests.blood" "$(sh "$script" 2 4 "$tmp/three")"
check_eq "zero-byte shard 3 gets c" "c_tests.blood" "$(sh "$script" 3 4 "$tmp/three")"
check_eq "zero-byte shard 4 is empty" "" "$(sh "$script" 4 4 "$tmp/three")"

printf 'e.blood\nd.blood\nc.blood\nb.blood\na.blood\n' > "$tmp/five"
check_partition "5 tests across 4 shards" 4 "$tmp/five"
check_eq "5-file set shard 1 gets a and e" "$(printf '%s\n%s' "a.blood" "e.blood")" "$(sh "$script" 1 4 "$tmp/five")"
check_eq "5-file set shard 2 gets b" "b.blood" "$(sh "$script" 2 4 "$tmp/five")"
check_eq "5-file set shard 3 gets c" "c.blood" "$(sh "$script" 3 4 "$tmp/five")"
check_eq "5-file set shard 4 gets d" "d.blood" "$(sh "$script" 4 4 "$tmp/five")"

# 5. Equal to N shards + duplicates + blank lines + stdin `-` + missing trailing newline
printf '\nb.blood\n\na.blood\na.blood\nd.blood\nc.blood\n   \n' > "$tmp/dups"
check_partition "4 tests with blanks and duplicates across 4 shards" 4 "$tmp/dups"
check_eq "stdin dash matches file" "$(sh "$script" 2 4 "$tmp/dups")" "$(sh "$script" 2 4 - < "$tmp/dups")"

printf 'b.blood\na.blood' > "$tmp/nonl"
check_partition "input without trailing newline" 4 "$tmp/nonl"
check_eq "no-trailing-newline shard 1 gets a" "a.blood" "$(sh "$script" 1 4 "$tmp/nonl")"
check_eq "no-trailing-newline shard 2 gets b" "b.blood" "$(sh "$script" 2 4 "$tmp/nonl")"

# 6. Single shard (TOTAL=1) and multi-digit shard count (TOTAL >= 10)
check_partition "single shard TOTAL=1" 1 "$tmp/dups"

: > "$tmp/f15"
i=1
while [ "$i" -le 15 ]; do
  printf 't%02d_tests.blood\n' "$i" >> "$tmp/f15"
  i=$((i + 1))
done
check_partition "15 tests across 12 shards (TOTAL >= 10)" 12 "$tmp/f15"
check_eq "TOTAL=12 shard 10 gets t10" "t10_tests.blood" "$(sh "$script" 10 12 "$tmp/f15")"
check_eq "TOTAL=12 shard 12 gets t12" "t12_tests.blood" "$(sh "$script" 12 12 "$tmp/f15")"

# 7. LPT byte-size balancing with skewed real files
mkdir -p "$tmp/skew"
# Create 6 files: 1000, 500, 400, 300, 200, 100 bytes -> exact 4-shard LPT:
# shard 1: 1000 (1000)
# shard 2: 500 (500)
# shard 3: 400 + 100 (500)
# shard 4: 300 + 200 (500)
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
check_eq "LPT balances 400B+100B on shard 3" "$(printf '%s\n%s' "$tmp/skew/f0100.blood" "$tmp/skew/f0400.blood")" "$(sh "$script" 3 4 "$tmp/skew.list")"
check_eq "LPT balances 300B+200B on shard 4" "$(printf '%s\n%s' "$tmp/skew/f0200.blood" "$tmp/skew/f0300.blood")" "$(sh "$script" 4 4 "$tmp/skew.list")"

# 8. Shuffled equal-size non-zero files (deterministic LC_ALL=C tie-break)
mkdir -p "$tmp/eqsz"
for k in a b c d e f; do
  mkbytes 128 "$tmp/eqsz/$k.blood"
done
printf '%s\n' \
  "$tmp/eqsz/d.blood" \
  "$tmp/eqsz/a.blood" \
  "$tmp/eqsz/f.blood" \
  "$tmp/eqsz/b.blood" \
  "$tmp/eqsz/e.blood" \
  "$tmp/eqsz/c.blood" > "$tmp/eqsz.shuffled"
printf '%s\n' \
  "$tmp/eqsz/a.blood" \
  "$tmp/eqsz/b.blood" \
  "$tmp/eqsz/c.blood" \
  "$tmp/eqsz/d.blood" \
  "$tmp/eqsz/e.blood" \
  "$tmp/eqsz/f.blood" > "$tmp/eqsz.sorted"
check_partition "shuffled equal-size non-zero files" 4 "$tmp/eqsz.shuffled"
check_eq "equal-size shuffled matches sorted on shard 1" "$(sh "$script" 1 4 "$tmp/eqsz.sorted")" "$(sh "$script" 1 4 "$tmp/eqsz.shuffled")"
check_eq "equal-size shuffled matches sorted on shard 2" "$(sh "$script" 2 4 "$tmp/eqsz.sorted")" "$(sh "$script" 2 4 "$tmp/eqsz.shuffled")"
check_eq "equal-size shard 1 gets a and e" "$(printf '%s\n%s' "$tmp/eqsz/a.blood" "$tmp/eqsz/e.blood")" "$(sh "$script" 1 4 "$tmp/eqsz.shuffled")"
check_eq "equal-size shard 2 gets b and f" "$(printf '%s\n%s' "$tmp/eqsz/b.blood" "$tmp/eqsz/f.blood")" "$(sh "$script" 2 4 "$tmp/eqsz.shuffled")"

# 9. Secondary cnt[i] < cnt[best] tie-breaker on equal non-zero byte loads:
# TOTAL=2 with sizes 100, 80, 40, 10, 10, 5:
#   100 -> s1 (load 100, cnt 1)
#    80 -> s2 (load  80, cnt 1)
#    40 -> s2 (load 120, cnt 2)
#   10a -> s1 (load 110, cnt 2)
#   10b -> s1 (load 120, cnt 3)
#     5 -> tie at load 120; cnt[2]=2 < cnt[1]=3 -> must go to s2!
mkdir -p "$tmp/tie"
mkbytes 100 "$tmp/tie/f100.blood"
mkbytes 80  "$tmp/tie/f080.blood"
mkbytes 40  "$tmp/tie/f040.blood"
mkbytes 10  "$tmp/tie/f010a.blood"
mkbytes 10  "$tmp/tie/f010b.blood"
mkbytes 5   "$tmp/tie/f005.blood"
printf '%s\n' \
  "$tmp/tie/f005.blood" \
  "$tmp/tie/f010b.blood" \
  "$tmp/tie/f010a.blood" \
  "$tmp/tie/f040.blood" \
  "$tmp/tie/f080.blood" \
  "$tmp/tie/f100.blood" > "$tmp/tie.list"
check_partition "cnt[i] < cnt[best] tie-breaker partition" 2 "$tmp/tie.list"
check_eq "cnt tie-breaker keeps 5B off shard 1" \
  "$(printf '%s\n%s\n%s' "$tmp/tie/f010a.blood" "$tmp/tie/f010b.blood" "$tmp/tie/f100.blood")" \
  "$(sh "$script" 1 2 "$tmp/tie.list")"
check_eq "cnt tie-breaker assigns 5B to shard 2" \
  "$(printf '%s\n%s\n%s' "$tmp/tie/f005.blood" "$tmp/tie/f040.blood" "$tmp/tie/f080.blood")" \
  "$(sh "$script" 2 2 "$tmp/tie.list")"

# 10. Paths with spaces and leading '-'
mkdir -p "$tmp/weird"
mkbytes 200 "$tmp/weird/-lead.blood"
mkbytes 100 "$tmp/weird/has space.blood"
mkbytes 50  "$tmp/weird/-e.blood"
printf '%s\n' "-lead.blood" "has space.blood" "-e.blood" > "$tmp/weird.list"
if (
  CDPATH='' cd -- "$tmp/weird" || exit 1
  s1=$(sh "$script" 1 2 "$tmp/weird.list") || exit 1
  s2=$(sh "$script" 2 2 "$tmp/weird.list") || exit 1
  [ "$s1" = "-lead.blood" ] || exit 1
  [ "$s2" = "$(printf '%s\n%s' "-e.blood" "has space.blood")" ] || exit 1
); then
  ok "paths with spaces and leading dash preserve names and byte weights"
else
  bad "paths with spaces and leading dash preserve names and byte weights" "unexpected shard output"
fi

# 11. Failed pipeline stages must propagate non-zero exit (no silent pipe-masking)
real_awk=$(command -v awk)
real_sort=$(command -v sort)

mkdir -p "$tmp/fail-stage1-awk"
cat > "$tmp/fail-stage1-awk/awk" <<'SH'
#!/bin/sh
exit 1
SH
chmod +x "$tmp/fail-stage1-awk/awk"
check_nonzero "stage-1 awk failure aborts script" env PATH="$tmp/fail-stage1-awk:$PATH" sh "$script" 1 4 "$tmp/one"

mkdir -p "$tmp/fail-stage2-sort"
cat > "$tmp/fail-stage2-sort/sort" <<SH
#!/bin/sh
if [ -f "$tmp/sort-called" ]; then
  exit 1
fi
: > "$tmp/sort-called"
exec "$real_sort" "\$@"
SH
chmod +x "$tmp/fail-stage2-sort/sort"
check_nonzero "stage-2 sort failure aborts script" env PATH="$tmp/fail-stage2-sort:$PATH" sh "$script" 1 4 "$tmp/one"

mkdir -p "$tmp/fail-stage2-awk"
cat > "$tmp/fail-stage2-awk/awk" <<SH
#!/bin/sh
if [ -f "$tmp/awk-called" ]; then
  exit 1
fi
: > "$tmp/awk-called"
exec "$real_awk" "\$@"
SH
chmod +x "$tmp/fail-stage2-awk/awk"
check_nonzero "stage-2 awk failure aborts script" env PATH="$tmp/fail-stage2-awk:$PATH" sh "$script" 1 4 "$tmp/one"

# 12. --list-focused refuses unexpected paths with newlines (with valid positive control)
mkdir -p   "$tmp/badfocus/compiler/query"   "$tmp/badfocus/compiler/store_v2"   "$tmp/badfocus/compiler/dev_arm64"   "$tmp/badfocus/compiler/drive"   "$tmp/badfocus/compiler/own"   "$tmp/badfocus/std"
touch   "$tmp/badfocus/compiler/query/ok_tests.blood"   "$tmp/badfocus/compiler/drive/query_v2_tests.blood"   "$tmp/badfocus/compiler/own/strict_tests.blood"   "$tmp/badfocus/std/core_tests.blood"
if (
  CDPATH='' cd -- "$tmp/badfocus" || exit 1
  sh "$script" --list-focused > "$tmp/badfocus.ok" || exit 1
  grep -qx 'compiler/query/ok_tests.blood' "$tmp/badfocus.ok" || exit 1
  touch "compiler/query/bad
name_tests.blood"
  rc=0
  sh "$script" --list-focused > /dev/null 2> "$tmp/badfocus.err" || rc=$?
  [ "$rc" -eq 2 ] || exit 1
  grep -q 'refusing path' "$tmp/badfocus.err" || exit 1
); then
  ok "--list-focused rejects path containing newline"
else
  bad "--list-focused rejects path containing newline" "positive control or newline rejection failed"
fi

# 13. Live repo focused test set (run from repo root so relative paths resolve to real byte sizes)
if (
  CDPATH='' cd -- "$repo" || exit 1
  sh "$script" --list-focused > "$tmp/focused.list" || exit 1
  [ -s "$tmp/focused.list" ] || exit 1
  # Verify disjoint & complete partition + unconditional LPT spread bound (max - min <= max_file).
  : > "$tmp/focused.all"
  max_b=0
  min_b=-1
  max_file_b=0
  i=1
  while [ "$i" -le 4 ]; do
    sh "$script" "$i" 4 "$tmp/focused.list" > "$tmp/focused.$i" || exit 1
    cat "$tmp/focused.$i" >> "$tmp/focused.all" || exit 1
    sb=0
    while IFS= read -r f; do
      sz=$(wc -c < "$f") || exit 1
      sz=$((sz + 0))
      sb=$((sb + sz))
      if [ "$sz" -gt "$max_file_b" ]; then max_file_b=$sz; fi
    done < "$tmp/focused.$i"
    if [ "$sb" -gt "$max_b" ]; then max_b=$sb; fi
    if [ "$min_b" -lt 0 ] || [ "$sb" -lt "$min_b" ]; then min_b=$sb; fi
    i=$((i + 1))
  done
  LC_ALL=C sort "$tmp/focused.all" > "$tmp/focused.all.s" || exit 1
  LC_ALL=C sort -u "$tmp/focused.all" > "$tmp/focused.all.u" || exit 1
  cmp -s "$tmp/focused.all.s" "$tmp/focused.all.u" || exit 1
  cmp -s "$tmp/focused.list" "$tmp/focused.all.u" || exit 1
  [ $((max_b - min_b)) -le "$max_file_b" ] || exit 1
); then
  ok "live focused suite: disjoint, complete, and byte-balanced across 4 shards"
else
  bad "live focused suite: disjoint, complete, and byte-balanced across 4 shards" "partition or balance check failed"
fi

printf 'ci-shard-tests-test: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
