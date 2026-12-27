#!/usr/bin/env bash
# The cost of the walk over imports that form cycles. An entry is
# walked once however many paths reach it, cycles included, so a
# composition whose imports form cycles costs about what the same
# imports cost without the edges that close the cycles. The hermetic
# suite cannot count evaluation work, so this runs the evaluator with
# NIX_SHOW_STATS and compares the thunks each composition creates.
#
#   tests/walk-cost.sh
set -euo pipefail
cd "$(dirname "$0")/.."

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0

# The thunks the evaluator creates for an expression over `compose`.
thunks() {
  NIX_SHOW_STATS=1 NIX_SHOW_STATS_PATH="$work/stats.json" \
    nix-instantiate --eval --strict --expr \
    "let inherit (import ./.) compose; in $1" > /dev/null
  grep -o '"nrThunks": *[0-9]*' "$work/stats.json" | grep -o '[0-9]*$'
}

# A graph of `n` entries over `compose`: entry i imports the entries
# `targets i` names. Every entry is listed, and the result is the
# number of keys placed. With `first`, an entry under the key of entry
# 0 that imports nothing is listed before them, so that the key holds
# two entries.
graph() {
  local n="$1" targets="$2" first="${3:-}"
  printf '%s' "let
    n = $n;
    targets = $targets;
    entries = builtins.genList (i: {
      key = \"test.e\${toString i}\";
      imports = builtins.map (builtins.elemAt entries) (targets i);
      overlay = _final: _prev: { };
    }) n;
    first = { key = \"test.e0\"; overlay = _final: _prev: { }; };
  in builtins.length (compose { entries = ${first:+[ first ] ++ }entries; }).meta.order"
}

# A case passes when the cyclic graph costs at most `factor` times the
# thunks of the acyclic one.
costs() {
  local name="$1" factor="$2" cyclic acyclic
  cyclic="$(thunks "$3")"
  acyclic="$(thunks "$4")"
  if [ "$cyclic" -gt $((factor * acyclic)) ]; then
    printf 'FAIL %s: %s thunks with the cycles, %s without them\n' "$name" "$cyclic" "$acyclic"
    failures=$((failures + 1))
    return
  fi
  printf 'ok   %s (%s thunks with the cycles, %s without them)\n' "$name" "$cyclic" "$acyclic"
}

# Entry i imports entries i+1 and i+2. With the wrap-around, every
# entry is in a cycle through entry 0, and each level of the walk is
# reached by two paths. Both graphs have about the same number of
# imports.
ring='i: builtins.filter (j: j != i) [ (if i + 1 < n then i + 1 else i + 1 - n) (if i + 2 < n then i + 2 else i + 2 - n) ]'
chain='i: builtins.filter (j: j < n) [ (i + 1) (i + 2) ]'
costs "a ring of 20 entries, each importing the next two" 2 \
  "$(graph 20 "$ring")" \
  "$(graph 20 "$chain")"

# The same graphs, where the key of entry 0 holds two entries, so
# that a key reached again is skipped only after the walks it would
# repeat are read.
costs "a ring of 20 entries, where a key holds two entries" 2 \
  "$(graph 20 "$ring" first)" \
  "$(graph 20 "$chain" first)"

# Every entry imports every other entry: a set of library overlays
# that use each other. It has twice the imports of the acyclic graph,
# where each entry imports the entries after it.
every='i: builtins.filter (j: j != i) (builtins.genList (j: j) n)'
later='i: builtins.filter (j: j > i) (builtins.genList (j: j) n)'
costs "8 entries, each importing every other" 4 \
  "$(graph 8 "$every")" \
  "$(graph 8 "$later")"

if [ "$failures" -gt 0 ]; then
  printf '%d case(s) failed\n' "$failures"
  exit 1
fi
