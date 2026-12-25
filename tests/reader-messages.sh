#!/usr/bin/env bash
# The messages of the directory readers for an entry that is not a
# directory holding a default.nix. The hermetic suite sees only that
# reading such an entry throws (`tryEval` hides the message), so this
# runs the evaluator on each fixture and reads the message it prints.
#
#   tests/reader-messages.sh
set -euo pipefail
cd "$(dirname "$0")/.."

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

failures=0

# A case whose expression must fail with an error that contains each
# of the following arguments as written.
refuses() {
  local name="$1" expr="$2" out message
  shift 2
  if out="$(nix-instantiate --eval --strict --expr \
    "let lib = (import ./.).mkLib { dependencies = { }; }; in builtins.deepSeq ($expr) true" 2>&1)"; then
    printf 'FAIL %s: evaluated without an error:\n%s\n\n' "$name" "$out"
    failures=$((failures + 1))
    return
  fi
  for message in "$@"; do
    if ! grep -qF -- "$message" <<< "$out"; then
      printf 'FAIL %s: the error does not contain\n  %s\n%s\n\n' "$name" "$message" "$out"
      failures=$((failures + 1))
      return
    fi
  done
  printf 'ok   %s\n' "$name"
}

entry="Each entry of the directory is a directory that holds a default.nix, or a symlink to such a directory."

refuses "a file among the entries of a class directory is named, with what the directory holds" \
  "lib.caisson-core.mkModules ./tests/fixtures/modules-dir-stray" \
  "/tests/fixtures/modules-dir-stray/flake\`, and its entry \`notes.md\` is a file." \
  "$entry" \
  "Move \`notes.md\` out of the directory"

refuses "an entry without a default.nix is named, with what the directory holds" \
  "lib.caisson-core.mkModules ./tests/fixtures/modules-dir-empty-entry" \
  "/tests/fixtures/modules-dir-empty-entry/flake\`, and its entry \`empty\` holds no default.nix." \
  "$entry" \
  "Add a default.nix to \`empty\`"

refuses "a file among the entries of a lib overlays directory is named, with what the directory holds" \
  "lib.caisson-core.mkLibOverlays ./tests/fixtures/lib-overlays-dir-stray" \
  "mkLibOverlays reads" \
  "and its entry \`helper.nix\` is a file." \
  "$entry"

refuses "a file among the entries of a package overlays directory is named, with what the directory holds" \
  "lib.caisson-core.mkPkgOverlays ./tests/fixtures/lib-overlays-dir-stray" \
  "mkPkgOverlays reads" \
  "and its entry \`helper.nix\` is a file." \
  "$entry"

notDir="is a symlink that does not point to a directory."
classes="Each entry of the directory is the directory of a class, or a symlink to one, which holds the modules of the class, each a directory that holds a default.nix, or a symlink to such a directory."

refuses "a symlink to a file among the entries of a class directory is named, with what the directory holds" \
  "(lib.caisson-core.mkModules ./tests/fixtures/modules-dir-symlinks).flake.\"notes.md\"" \
  "/tests/fixtures/modules-dir-symlinks/flake\`, and its entry \`notes.md\` $notDir" \
  "$entry" \
  "Move \`notes.md\` out of the directory"

refuses "a symlink that points to nothing among the entries of a class directory is named" \
  "(lib.caisson-core.mkModules ./tests/fixtures/modules-dir-symlinks).flake.dangling" \
  "/tests/fixtures/modules-dir-symlinks/flake\`, and its entry \`dangling\` $notDir" \
  "$entry"

refuses "a symlink to a file beside the class directories is named, with what the directory holds" \
  "(lib.caisson-core.mkModules ./tests/fixtures/modules-dir-symlinks).\"notes.md\"" \
  "/tests/fixtures/modules-dir-symlinks\`, and its entry \`notes.md\` $notDir" \
  "$classes"

refuses "a symlink that points to nothing beside the class directories is named" \
  "(lib.caisson-core.mkModules ./tests/fixtures/modules-dir-symlinks).dangling" \
  "/tests/fixtures/modules-dir-symlinks\`, and its entry \`dangling\` $notDir" \
  "$classes"

refuses "a symlink to a file among the entries of a lib overlays directory is named" \
  "lib.caisson-core.mkLibOverlays ./tests/fixtures/lib-overlays-dir-symlinks" \
  "mkLibOverlays reads" \
  "and its entry \`" \
  "$notDir" \
  "$entry"

refuses "a directory to read that is not a directory is named" \
  "lib.caisson-core.mkModules ./tests/fixtures/modules-dir-symlinks/dangling" \
  "/tests/fixtures/modules-dir-symlinks/dangling\`, which is not a directory."

# A file beside the class directories of a modules directory.
mkdir -p "$work/modules/flake/default"
printf '{ }\n' > "$work/modules/flake/default/default.nix"
printf 'notes\n' > "$work/modules/README.md"

refuses "a file beside the class directories is named, with what the directory holds" \
  "lib.caisson-core.mkModules (/. + \"$work/modules\")" \
  "and its entry \`README.md\` is a file." \
  "$classes"

if [ "$failures" -ne 0 ]; then
  printf '%d case(s) failed\n' "$failures"
  exit 1
fi
