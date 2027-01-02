#!/usr/bin/env bash
# The messages of refusals: of the directory readers, for an entry
# that is not a directory holding a default.nix, and of `mkLib`, for an
# argument it refuses. The hermetic suite sees only that such a case
# throws (`tryEval` hides the message), so this runs the evaluator on
# each case and reads the message it prints.
#
#   tests/messages.sh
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

dataEntry="Each entry of the directory is a directory, or a symlink to a directory."
kinds="Each entry of the directory is the directory of a kind, or a symlink to one, which holds the entries of the kind, each a directory, or a symlink to a directory."

refuses "a file among the entries of a kind of eval data directories is named, with what the directory holds" \
  "(lib.caisson-core.mkEvalDataDirs ./tests/fixtures/data-dirs-stray).ssh-keys.\"notes.md\"" \
  "mkEvalDataDirs reads" \
  "/tests/fixtures/data-dirs-stray/ssh-keys\`, and its entry \`notes.md\` is a file." \
  "$dataEntry"

refuses "a file beside the kinds of source directories is named, with what the directory holds" \
  "(lib.caisson-core.mkSourceDirs ./tests/fixtures/data-dirs-stray).\"README.md\".\"README.md\"" \
  "mkSourceDirs reads" \
  "/tests/fixtures/data-dirs-stray\`, and its entry \`README.md\` is a file." \
  "$kinds"

refuses "mkEvalDataDir refuses a string, which may name a store copy" \
  "lib.caisson-core.mkEvalDataDir \"/eval-data-dirs/flake-pins/dev\"" \
  "caisson-core.mkEvalDataDir expects a path" \
  "but got a string."

refuses "mkSourceDir refuses a string, with a source directory for its example" \
  "lib.caisson-core.mkSourceDir \"/source-dirs/crates/app\"" \
  "caisson-core.mkSourceDir expects a path, such as \`./source-dirs/crates/app\`," \
  "but got a string."

refuses "a sourceDirs that is not a function suggests the constructor of source directories" \
  "((import ./.).mkLib { dependencies = { }; sourceDirs = { rust-crates.app = ./.; }; }).caisson-core.libManifest.sourceDirs" \
  "mkLib expects \`sourceDirs\` to be a function" \
  "usually \`lib: lib.caisson-core.mkSourceDirs ./source-dirs\`" \
  "\`lib: { <kind>.<name> = lib.caisson-core.mkSourceDir ./dir; }\`."

# A data directory registry whose entries are checked: an entry that
# is neither a path nor a string with store-path context, and a kind
# that is not an attribute set.
dataDirsWith() {
  printf '((import ./.).mkLib { dependencies = { }; %s = _: %s; }).caisson-core.libManifest.%s' "$1" "$2" "$1"
}

refuses "an eval data directory given as a number is refused, with its key and constructor" \
  "$(dataDirsWith evalDataDirs '{ ssh-keys.admins = 3; }')" \
  "mkLib expects each entry of \`evalDataDirs\` to be a path, such as" \
  "\`lib.caisson-core.mkEvalDataDir\` returns, or a string with store-path context, but" \
  "\`ssh-keys.admins\` is an integer (3)." \
  "\`ssh-keys.admins = lib.caisson-core.mkEvalDataDir ./dir;\`."

refuses "a source directory given as a string without context is refused, with its key and constructor" \
  "$(dataDirsWith sourceDirs '{ crates.app = "/src/app"; }')" \
  "mkLib expects each entry of \`sourceDirs\` to be a path, such as" \
  "\`lib.caisson-core.mkSourceDir\` returns, or a string with store-path context, but" \
  "\`crates.app\` is a string without context (\"/src/app\")." \
  "\`crates.app = lib.caisson-core.mkSourceDir ./dir;\`."

refuses "an eval data directory whose name is no identifier is quoted in its key and the suggested code" \
  "$(dataDirsWith evalDataDirs '{ ssh-keys."my app" = 3; }')" \
  "\`ssh-keys.\"my app\"\` is an integer (3)." \
  "\`ssh-keys.\"my app\" = lib.caisson-core.mkEvalDataDir ./dir;\`."

refuses "an eval data directory from conventions given as a string without context names conventions" \
  "((import ./.).mkLib { dependencies = { }; root = { outPath = ./.; path = ./.; }; conventions = _: { evalDataDirs = _: { keys.admins = \"notapath\"; }; }; }).caisson-core.libManifest.evalDataDirs" \
  "mkLib expects each entry of the \`evalDataDirs\` field that \`conventions\` returns to be a path, such as" \
  "\`keys.admins\` is a string without context (\"notapath\")."

refuses "a kind of eval data directories given as a path is refused, with its name and constructor" \
  "$(dataDirsWith evalDataDirs '{ ssh-keys = ./tests/fixtures/data-dirs/ssh-keys; }')" \
  "mkLib expects each kind of \`evalDataDirs\` to be an attribute set of" \
  "the kind \`ssh-keys\` is a path." \
  "\`ssh-keys.<name> = lib.caisson-core.mkEvalDataDir ./dir;\`."

# When the function of a module, configuration, or overlay registry
# returns another shape, the refusal names the argument, and the
# registry key or the entry.
for case in modules:class configs:integration; do
  argument="${case%%:*}"
  group="${case#*:}"
  refuses "a $argument function that returns a list is refused, with the argument" \
    "$(dataDirsWith "$argument" '[ ]')" \
    "mkLib expects \`$argument\` to return an attribute set of" \
    "keyed by $group and then name (\`{ <$group>.<name> = ./module.nix; }\`), but it" \
    "returned a list."

  refuses "$argument whose $group nixos is a list is refused, with the argument and the $group" \
    "$(dataDirsWith "$argument" '{ nixos = [ ]; }')" \
    "mkLib expects each $group of \`$argument\` to be an attribute set of" \
    "the $group \`nixos\` is a list." \
    "\`nixos.<name> = ./module.nix;\`."
done

refuses "a libOverlays function that returns a list is refused, with the argument and the constructor" \
  "$(dataDirsWith libOverlays '[ ]')" \
  "mkLib expects \`libOverlays\` to return an attribute set of lib overlay" \
  "entries keyed by name (\`{ <name> = lib.caisson-core.mkLibOverlay ./x; }\`)," \
  "but it returned a list."

refuses "a pkgOverlays function that returns a list is refused, with the argument and the constructor" \
  "$(dataDirsWith pkgOverlays '[ ]')" \
  "mkLib expects \`pkgOverlays\` to return an attribute set of package overlay" \
  "entries keyed by name (\`{ <name> = lib.caisson-core.mkPkgOverlay ./x; }\`)," \
  "but it returned a list."

refuses "a lib overlay given as a number is refused, with its name and constructor" \
  "$(dataDirsWith libOverlays '{ x = 5; }').x" \
  "mkLib expects each entry of \`libOverlays\` to be a lib overlay entry," \
  "\`x\` is an integer (5)." \
  "\`x = lib.caisson-core.mkLibOverlay ./x;\`."

refuses "a package overlay given as an attribute set without overlay is refused, with its name and constructor" \
  "$(dataDirsWith pkgOverlays '{ x = { }; }').x" \
  "mkLib expects each entry of \`pkgOverlays\` to be a package overlay entry," \
  "\`x\` is an attribute set without \`overlay\`." \
  "\`x = lib.caisson-core.mkPkgOverlay ./x;\`."

# A name given where an entry goes is refused. The refusal for a name
# in the selection of `mkLib` lists what the composition registers.
# `mkExtendedLib` has no registry, so it takes no name.
refuses "a name the selection gives that nothing registers is refused, with what is registered" \
  "((import ./.).mkLib { dependencies = { }; libOverlayImports = _: [ \"absent\" ]; }).caisson-core.libManifest.entries" \
  "caisson-core: the selection names \`absent\`, and this composition registers no lib overlay" \
  "It registers: caisson-core/attrsets,"

refuses "a name given to mkExtendedLib is refused, since it has no registry" \
  "lib.caisson-core.mkExtendedLib [ \"absent\" ]" \
  "caisson-core: the selection names \`absent\`, and this composition has no registry, so" \
  "a name stands for no entry. Give the entry, such as \`mkLibOverlay\` returns."

refuses "a name a lib overlay given to mkExtendedLib imports is refused, with the importer" \
  "lib.caisson-core.mkExtendedLib [ { key = \"k\"; overlay = _: _: { }; imports = [ \"absent\" ]; } ]" \
  "caisson-core: the lib overlay \`k\` imports \`absent\`, and this composition has no registry"

# An import that is not a lib overlay is refused with its importer and
# its key, or as an entry when it has no key.
refuses "a keyed import that is not a lib overlay is refused, with the importer and the import" \
  "((import ./.).mkLib { dependencies = { }; libOverlays = _: { a = { key = \"a\"; overlay = _: _: { }; imports = [ { key = \"b\"; } ]; }; }; extraLibOverlayImports = _: [ \"a\" ]; }).caisson-core.libManifest.libOverlays" \
  "caisson-core: the lib overlay \`a\` imports \`b\`, which is not a lib overlay: it is an attribute set without \`overlay\`." \
  "A lib overlay is an \`{ imports ? [ ], overlay }\` attribute set, such as \`mkLibOverlay\` returns."

refuses "an import that is not an attribute set is refused, with the importer and what it is" \
  "lib.caisson-core.mkExtendedLib [ { key = \"k\"; overlay = _: _: { }; imports = [ 3 ]; } ]" \
  "caisson-core: the lib overlay \`k\` imports an entry that is not a lib overlay: it is an integer (3)."

refuses "a kind of eval data directories a project contributes as a path is refused, with the project, the registry, and the kind" \
  "((import ./.).mkLib { dependencies = { }; projects = _: { dep.evalDataDirs.ssh-keys = ./tests/fixtures/data-dirs/ssh-keys; }; }).caisson-core.libManifest.evalDataDirs" \
  "mkLib: the project \`dep\` contributes the kind \`ssh-keys\` of" \
  "\`evalDataDirs\`, and it is a path. Each kind of" \
  "\`evalDataDirs.ssh-keys.<name> = ./dir;\`."

refuses "an eval data directory a project contributes as a string without context is refused, with the project, the entry, and parsable code" \
  "((import ./.).mkLib { dependencies = { }; projects = _: { other.evalDataDirs.keys.admins = \"notapath\"; }; }).caisson-core.libManifest.evalDataDirs" \
  "mkLib: the project \`other\` contributes the entry \`admins\` of the kind" \
  "\`keys\` of \`evalDataDirs\`, and it is a string without context (\"notapath\"). Each entry of" \
  "\`evalDataDirs\` is a path, such as \`lib.caisson-core.mkEvalDataDir\` returns, or a string" \
  "with store-path context. Make the entry with the constructor, such as" \
  "\`evalDataDirs.keys.admins = lib.caisson-core.mkEvalDataDir ./dir;\`" \
  "in the project \`other\`."

refuses "a registry of source directories a project contributes as a string is refused, with the project and the registry" \
  "((import ./.).mkLib { dependencies = { }; projects = _: { dep.sourceDirs = \"crates\"; }; }).caisson-core.libManifest.sourceDirs" \
  "mkLib: the project \`dep\` contributes \`sourceDirs\` as" \
  "a string without context (\"crates\")."

refuses "a registry of lib overlays a project contributes as an integer is refused, with the project and the registry" \
  "((import ./.).mkLib { dependencies = { }; projects = _: { a.libOverlays = 3; }; }).caisson-core.libManifest.libOverlays" \
  "mkLib: the project \`a\` contributes \`libOverlays\` as" \
  "an integer (3)."

refuses "a registry of package overlays a project contributes as an integer is refused, with the project and the registry" \
  "((import ./.).mkLib { dependencies = { }; projects = _: { a.pkgOverlays = 3; }; }).caisson-core.libManifest.pkgOverlays" \
  "mkLib: the project \`a\` contributes \`pkgOverlays\` as" \
  "an integer (3)."

refuses "a lib overlay a project contributes as an integer is refused, with the project and the entry" \
  "((import ./.).mkLib { dependencies = { }; projects = _: { a.libOverlays.x = 3; }; }).caisson-core.libManifest.libOverlays" \
  "mkLib: the project \`a\` contributes the lib overlay \`x\`, and it is an integer (3)," \
  "\`lib.caisson-core.mkLibOverlay\` returns."

refuses "a package overlay a project contributes as an integer is refused, with the project and the entry" \
  "((import ./.).mkLib { dependencies = { }; projects = _: { a.pkgOverlays.x = 3; }; }).caisson-core.libManifest.pkgOverlays" \
  "mkLib: the project \`a\` contributes the package overlay \`x\`, and it is an integer (3)," \
  "\`lib.caisson-core.mkPkgOverlay\` returns."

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

# The arguments of `mkLib`. `upgrades` needs a dependency with a pin
# to move, a tree with an `outPath` and a `pin`.
upgradesWith() {
  printf '((import ./.).mkLib { dependencies.probe = { outPath = ./tests/fixtures/pins-plain-dir; pin.system = "flake"; }; upgrades.probe = %s; }).caisson-core.libManifest' "$1"
}

refuses "an upgrades entry for a dependency without a pin names it and says no pin system moves it" \
  "((import ./.).mkLib { dependencies.probe.outPath = ./tests/fixtures/pins-plain-dir; upgrades.probe.updater = \"tag\"; }).caisson-core.libManifest" \
  "mkLib: \`upgrades\` names \`probe\`, given in \`dependencies\` without a" \
  "\`pin\`, so no pin system moves it."

refuses "an upgrades entry for a dependency that follows another input names it and the input it follows" \
  "((import ./.).mkLib { dependencies = { probe = { outPath = ./tests/fixtures/pins-plain-dir; pin.system = \"flake\"; }; nixpkgs-lib = { outPath = ./tests/fixtures/pins-plain-dir; pin = { system = \"flake\"; follows = [ \"probe\" ]; }; }; }; upgrades.nixpkgs-lib.updater = \"tag\"; }).caisson-core.libManifest" \
  "mkLib: \`upgrades\` names \`nixpkgs-lib\`, which follows \`probe\`. An input" \
  "no default updater."

refuses "an upgrades entry given as a string is described as that string" \
  "$(upgradesWith '"tag"')" \
  "mkLib: \`upgrades.probe\` is a string (\"tag\"). An entry of \`upgrades\` names a"

# The example updater in a refusal's remedy matches version tags.
# `builtins.match` matches the whole tag name, so the pattern covers
# the version digits as well as the `v`.
example='args.pattern = "^v[0-9.]+$";'

refuses "the remedy of an upgrades entry that is not an attribute set shows a pattern that matches version tags" \
  "$(upgradesWith '"tag"')" \
  "$example"

refuses "the remedy of an upgrades entry without an updater shows a pattern that matches version tags" \
  "$(upgradesWith '{ args = { }; }')" \
  "mkLib: \`upgrades.probe\` names no \`updater\`." \
  "$example"

refuses "the remedy of upgrades that are not an attribute set shows a pattern that matches version tags" \
  "((import ./.).mkLib { dependencies = { }; upgrades = [ ]; }).caisson-core.libManifest" \
  "mkLib expects \`upgrades\` to be an attribute set" \
  "$example"

refuses "upgrades arguments given as a string are described as that string" \
  "$(upgradesWith '{ updater = "tag"; args = "^v"; }')" \
  "mkLib: \`upgrades.probe.args\` is a string (\"^v\"). \`args\` is an attribute set of"

refuses "an updater given as an integer is described with its value" \
  "$(upgradesWith '{ updater = 1; }')" \
  "mkLib: \`upgrades.probe.updater\` is an integer (1). The updater is named by a"

refuses "an updater given as an empty string is described as empty" \
  "$(upgradesWith '{ updater = ""; }')" \
  "mkLib: \`upgrades.probe.updater\` is an empty string. The updater is named by a"

refuses "systems that hold an element that is not a string name it by index and type" \
  "((import ./.).mkLib { dependencies = { }; systems = [ \"x86_64-linux\" null 3 ]; }).caisson-core.libManifest" \
  "but it holds elements that are not strings:" \
  "index 1 has type null, index 2 has type int."

refuses "systems that are not a list name what they are" \
  "((import ./.).mkLib { dependencies = { }; systems = \"x86_64-linux\"; }).caisson-core.libManifest" \
  "\`[ \"x86_64-linux\" ]\`), but got a string."

refuses "systems given as an integer are called an int" \
  "((import ./.).mkLib { dependencies = { }; systems = 3; }).caisson-core.libManifest" \
  "\`[ \"x86_64-linux\" ]\`), but got an int."

conventionsWith() {
  printf '((import ./.).mkLib ({ dependencies = { }; conventions = (import ./.).defaultDirs; } // %s)).caisson-core.libManifest' "$1"
}

refuses "conventions with no root names root and the root readers" \
  "$(conventionsWith '{ }')" \
  "mkLib was given \`conventions\` and no \`root\`." \
  "\`lib.caisson.roots.flake inputs ./.\` in a flake, \`lib.caisson.roots.git ./.\` in a git working tree"

refuses "conventions with a root whose path is null names root and the root readers" \
  "$(conventionsWith '{ root = { outPath = ./.; path = null; }; }')" \
  "mkLib was given \`conventions\` and a \`root\` whose \`path\` is null." \
  "\`lib.caisson.roots.flake inputs ./.\` in a flake"

refuses "conventions that is not a function names what was found" \
  "$(conventionsWith '{ root = { outPath = ./.; path = ./.; }; conventions = { }; }')" \
  "mkLib expects \`conventions\` to be a function of the root's path" \
  "but got" \
  "a set."

refuses "conventions given as an integer are called an int" \
  "$(conventionsWith '{ root = { outPath = ./.; path = ./.; }; conventions = 3; }')" \
  "mkLib expects \`conventions\` to be a function of the root's path" \
  "an int."

refuses "conventions that returns something other than an attribute set names what it returned" \
  "$(conventionsWith '{ root = { outPath = ./.; path = ./.; }; conventions = _: [ ]; }')" \
  "mkLib expects \`conventions\` to return the registry arguments as an" \
  "but it returned a list for the root's"

# A registry argument that is malformed: the refusal names the
# argument when the call passes it, and the field of `conventions`
# when `conventions` gives it.
registryWith() {
  printf '((import ./.).mkLib { dependencies = { }; root = { outPath = ./.; path = ./.; }; %s }).caisson-core.libManifest' "$1"
}

for argument in modules configs libOverlays pkgOverlays pkgSets evalDataDirs sourceDirs; do
  refuses "the $argument field of conventions, not a function, names conventions and the field" \
    "$(registryWith "conventions = path: { $argument = path + \"/$argument\"; };")" \
    "mkLib expects the \`$argument\` field that \`conventions\` returns to be a function" \
    "but got" \
    "a path."

  refuses "the $argument argument, not a function, names the argument" \
    "$(registryWith "$argument = ./$argument;")" \
    "mkLib expects \`$argument\` to be a function" \
    "path."
done

refuses "an evalDataDirs field of conventions that returns something other than an attribute set names conventions" \
  "$(registryWith 'conventions = _: { evalDataDirs = _: [ ]; };')" \
  "mkLib expects the \`evalDataDirs\` field that \`conventions\` returns to return an attribute set" \
  "but it" \
  "returned a list."

refuses "a kind of sourceDirs from conventions that is not an attribute set names conventions" \
  "$(registryWith 'conventions = _: { sourceDirs = _: { src = 3; }; };')" \
  "mkLib expects each kind of the \`sourceDirs\` field that \`conventions\` returns to be an attribute set" \
  "the kind \`src\` is"

refuses "a pkgSets field of conventions that returns something other than an attribute set names conventions" \
  "$(registryWith 'conventions = _: { pkgSets = _: [ ]; };').pkgSets" \
  "mkLib expects the \`pkgSets\` field that \`conventions\` returns to return an attribute set of package" \
  "but it returned" \
  "a list."

refuses "a defaultEcosystemSrc that returns an int is refused in the defaultEcosystemSrc field of the library manifest" \
  "$(registryWith 'defaultEcosystemSrc = _: 3;').defaultEcosystemSrc" \
  "mkLib expects \`defaultEcosystemSrc\` to return an attribute set of" \
  "but it returned" \
  "an int."

refuses "a defaultEcosystemSrc that returns an int is refused in the defaultEcosystemSrcNames field of the library manifest" \
  "$(registryWith 'defaultEcosystemSrc = _: 3;').defaultEcosystemSrcNames" \
  "mkLib expects \`defaultEcosystemSrc\` to return an attribute set of" \
  "but it returned" \
  "an int."

# A root whose `outPath` is null: the refusal names `outPath` and
# what it found when the pin of a dependency is evaluated, such as to
# state a pin directory outside the root's `path` relative to the root.
refuses "a root whose outPath is null is refused in the pin of a dependency" \
  "((import ./.).mkLib { dependencies.probe = { outPath = ./tests/fixtures/pins-plain-dir; pin = { system = \"flake\"; files.refs = \"flake.nix\"; dir = ./tests/fixtures/pins-plain-dir; }; }; root = { outPath = null; path = ./lib; }; }).caisson-core.libManifest.dependencies.probe.pin" \
  "mkLib expects the \`outPath\` of \`root\` to be the location of the tree" \
  "being built, a path or a string, but got null."

refuses "a root without outPath says when root is null" \
  "((import ./.).mkLib { dependencies = { }; root = { path = ./.; }; }).caisson-core.libManifest.root" \
  "mkLib expects \`root\` to be the identity of the tree being built, an" \
  "or null for a library that no" \
  "project tree is built from, such as one composed inside a test or a" \
  "check, but got" \
  "a set without outPath."

# finalizeTop and finalizeChild on a function that returns no
# manifest: the refusal opens with the declaration it names.
refuses "finalizeTop on a configuration that returns no manifest names the top configuration" \
  "((import ./.).mkLib { dependencies = { }; name = \"p\"; }).caisson-core.finalizeTop ({ name, parent }: 42)" \
  "error: The top configuration did not return a manifest, or manifests by system."

refuses "finalizeChild on a configuration that returns no manifest names the configuration" \
  "lib.caisson-core.finalizeChild { name = \"x\"; parent = lib.caisson-core.libManifest; } ({ name, parent }: 42)" \
  "error: The configuration \`x\` did not return a manifest, or manifests by system."

refuses "a package config that returns no manifest names the package config" \
  "((import ./.).mkLib { dependencies = { }; pkgSets = _: { default = { name, parent }: 42; }; }).caisson-core.libManifest.pkgSets.default" \
  "error: The package config \`pkgSets.default\` did not return a manifest, or manifests by system."

refuses "a deferred configuration that returns no manifest names the configuration" \
  "(lib.caisson-core.deferChild { name = \"x\"; parent = lib.caisson-core.libManifest; } (lib.caisson-core.mkDeferredConfiguration { type = \"stub\"; configuration = { name, parent, args }: 42; })).finalize { args = { }; argsSource = _: \"test\"; }" \
  "error: The configuration \`x\`, a deferred configuration, did not return a manifest."

refuses "a root whose path is an integer is refused in the modules registry" \
  "$(conventionsWith '{ root = { outPath = ./.; path = 5; }; }').modules" \
  "mkLib expects the \`path\` of \`root\` to be the location of the tree" \
  "or null, but got an int."

refuses "a root whose path is a string is refused in the modules registry" \
  "$(conventionsWith '{ root = { outPath = ./.; path = "tests"; }; }').modules" \
  "mkLib expects the \`path\` of \`root\` to be the location of the tree" \
  "or null, but got a string."

# An overlay entry function that returns something other than an
# `{ imports ? [ ], overlay }` attrset: the lib and package overlay
# constructors refuse it alike, and say what it returned.
overlayEntry() {
  printf '((import ./.).mkLib { dependencies = { }; %s = lib: lib.caisson-core.mk%s ./tests/fixtures/%s; }).caisson-core.libManifest.%s.bad' "$1" "${1^}" "$2" "$1"
}

refuses "a lib overlay whose overlay is not a function is refused where it is built" \
  "$(overlayEntry libOverlays overlay-entry-overlay-int)" \
  "In lib overlay imported from" \
  "Got an attribute set whose \`overlay\` is an int, not a \`final: prev:\` function."

refuses "a package overlay whose overlay is not a function says what it is" \
  "$(overlayEntry pkgOverlays overlay-entry-overlay-int)" \
  "In package overlay imported from" \
  "Got an attribute set whose \`overlay\` is an int, not a \`final: prev:\` function."

refuses "a lib overlay with no overlay says the attribute set has none" \
  "$(overlayEntry libOverlays overlay-entry-no-overlay)" \
  "In lib overlay imported from" \
  "Got an attribute set with no \`overlay\`."

refuses "a package overlay with no overlay says the attribute set has none" \
  "$(overlayEntry pkgOverlays overlay-entry-no-overlay)" \
  "In package overlay imported from" \
  "Got an attribute set with no \`overlay\`."

refuses "a lib overlay selection that holds an element that is not an entry names it" \
  "((import ./.).mkLib { dependencies = { }; libOverlayImports = _: [ null ]; }).caisson-core.libManifest" \
  "mkLib expects \`libOverlayImports\` to return a list of registered" \
  "but it returned elements that are not entries: index 0 has type null."

refuses "an extra lib overlay selection that holds an element that is not an entry names it" \
  "((import ./.).mkLib { dependencies = { }; extraLibOverlayImports = _: [ 3 ]; }).caisson-core.libManifest" \
  "mkLib expects \`extraLibOverlayImports\` to return a list of registered" \
  "but it returned elements that are not entries: index 0 has type int."

# An overlay entry that throws when it is forced: the error names the
# entry and the project that exports or registers it.
throwingOverlays='{ wip = throw "work in progress"; }'
withThrowingOverlays="(import ./.).mkLib { dependencies = { }; name = \"here\"; projects = _: { dep = { libOverlays = $throwingOverlays; pkgOverlays = $throwingOverlays; }; }; libOverlays = _: $throwingOverlays; pkgOverlays = _: $throwingOverlays; }"

refuses "a lib overlay of a project that throws when it is forced names the entry and the project" \
  "($withThrowingOverlays).caisson-core.libManifest.libOverlays.\"dep/wip\"" \
  "while evaluating the lib overlay \`dep/wip\`, which the project \`dep\` exports" \
  "work in progress"

refuses "a package overlay of a project that throws when it is forced names the entry and the project" \
  "($withThrowingOverlays).caisson-core.libManifest.pkgOverlays.\"dep/wip\"" \
  "while evaluating the package overlay \`dep/wip\`, which the project \`dep\` exports" \
  "work in progress"

refuses "a local lib overlay that throws when it is forced names the entry and the project" \
  "($withThrowingOverlays).caisson-core.libManifest.libOverlays.wip" \
  "while evaluating the lib overlay \`wip\`, which the project \`here\` registers" \
  "work in progress"

refuses "a local package overlay that throws when it is forced names the entry and the project" \
  "($withThrowingOverlays).caisson-core.libManifest.pkgOverlays.wip" \
  "while evaluating the package overlay \`wip\`, which the project \`here\` registers" \
  "work in progress"

# A registered module that is a plain attribute set, without the
# closure layer: the refusal names its file and the registry key it is
# given for, and says when an attribute set is taken.
wrapperRule="taken only as a wrapper, with \`_file\` and a single entry in \`imports\`,"

refuses "mkModule of a file that holds an attribute set names the file and the registry key" \
  "builtins.head (lib.caisson-core.mkModule \"flake-parts\" ./tests/fixtures/module-plain-set).imports" \
  "In module for the registry key \`flake-parts\` imported from \`" \
  "/tests/fixtures/module-plain-set\`." \
  "mkModule expects a module function taking the" \
  "its first arg list, but got a set. An attribute set is" \
  "$wrapperRule"

refuses "mkModule of a wrapper with two entries in imports says a wrapper has a single entry" \
  "lib.caisson-core.mkModule \"structural\" { _file = \"wrapped.nix\"; imports = [ ({ closure-lib, ... }: { }) ({ closure-lib, ... }: { }) ]; }" \
  "In module for the registry key \`structural\`." \
  "but got a set. An attribute set is" \
  "$wrapperRule"

# A leaf of `argsNeeded` that `mkArg` did not make: the error names its
# path, and it does not start with `caisson-deferred: needs`, which
# tools take as a missing arg.
refuses "a leaf of argsNeeded that is not an arg is refused with its path, even when the arg is given" \
  "let core = lib.caisson-core; entry = core.deferChild { name = \"d\"; parent = core.libManifest; } (core.mkDeferredConfiguration { type = \"probe\"; configuration = { name, parent, args }: { _type = \"caisson-manifest\"; argsNeeded.api.token = \"the API token\"; seen = args; }; }); in (entry.finalize { args.api.token = \"given\"; argsSource = _: \"probe\"; }).seen.api.token" \
  "error: caisson-deferred: \`argsNeeded\` holds a string at api.token, where a leaf is an arg that \`mkArg\` makes."

# `entries` that is not a list: the refusal names `compose` and
# `entries`, as the refusals of an entry and of its `imports` do.
refuses "compose of entries that are not a list names compose and entries" \
  "(lib.caisson-core.compose { entries = { }; }).lib" \
  "error: caisson-core: compose takes \`entries\`, a list of entries { key ? null, imports ? [ ], overlay }, but got a set"

# The refusals of the `packages` registry argument name the argument
# and say what it returns.
refuses "a packages argument that is not a function is refused, with the argument and the reader" \
  "((import ./.).mkLib { dependencies = { }; packages = 3; }).caisson-core.libManifest.packages" \
  "mkLib expects \`packages\` to be a function that takes the bootstrap" \
  "\`lib: lib.caisson-core.mkPackages ./packages\`, but got" \
  "an int."

refuses "a packages function that returns a set is refused, with the argument" \
  "$(dataDirsWith packages '{ }')" \
  "mkLib expects \`packages\` to return a list of package entries," \
  "but it returned" \
  "a set."

refuses "an item of the packages list that is no package entry is refused, with the argument" \
  "$(dataDirsWith packages '[ { a = 1; } ]')" \
  "mkLib expects each item of the list \`packages\` returns to be a" \
  "but got" \
  "a set that is no package entry."

# A package file without the closure arg list: the refusal names the
# file and the closure pattern.
refuses "a package file without the closure arg list names the file and the pattern" \
  "lib.caisson-core.mkPackage ./tests/fixtures/packages-closure/bare/package.nix" \
  "/tests/fixtures/packages-closure/bare/package.nix" \
  "{ closure-lib, mkPackage, ... }"

# A directory name that is not an attribute path: the refusal quotes
# it and says how an attribute path is written.
refuses "a package directory whose name is not an attribute path is refused, with the name" \
  "builtins.map (entry: entry.attrPath) (lib.caisson-core.mkPackages ./tests/fixtures/packages-bad-name)" \
  "caisson-core: the directory of a package is \`a..b\`, which is not an attribute path: it has an empty segment." \
  "segment that holds a dot in double quotes, as in \`nodePackages.\"foo.js\"\`."

if [ "$failures" -ne 0 ]; then
  printf '%d case(s) failed\n' "$failures"
  exit 1
fi
