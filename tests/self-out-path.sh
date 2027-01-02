#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
#
# Fails when Nix code reads a flake's source tree through `self`, as
# `self.outPath` or as `self + "/..."`. Nix parses `"${self}/..."` to
# the second form, so the check refuses it too.
#
#   tests/self-out-path.sh [<root>]
#
# Reading `self` needs the flake's output names. A top configuration computes
# those names from the registries, so a registry that reads `self` can
# recurse. A composition reads its tree as the manifest's `root.path`,
# the path that the call site gives `mkLib`.
#
# The script parses each .nix file under <root> with
# `nix-instantiate --parse`. The parser's output holds no comments, and
# the script empties each string literal but for a leading `/`, so a
# mention of `self.outPath` in a comment or in a message passes.
set -euo pipefail

root=${1:-$(cd "$(dirname "$0")/.." && pwd)}
cd "$root"

status=0
while IFS= read -r -d '' file; do
  parsed=$(nix-instantiate --parse "$file")
  count=$(
    printf '%s\n' "$parsed" |
      sed -E 's/"(\/?)([^"\\]|\\.)*"/"\1"/g' |
      { grep -oE "(^|[^A-Za-z0-9_'-])\(?self\)?(\.outPath| \+ \"/\")" || true; } |
      wc -l
  )
  if [ "$count" -gt 0 ]; then
    echo "${file#./}: $count reads of the tree through self"
    status=1
  fi
done < <(find . -name .git -prune -o -name '*.nix' -print0 | sort -z)

if [ "$status" -ne 0 ]; then
  echo "Read the tree as root.path."
fi
exit "$status"
