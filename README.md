# caisson-core

caisson-core composes library overlays: identity,
replacement, and deterministic order, implemented over plain Nix
builtins.

caisson-core has **zero flake inputs** and its library code references
nothing but `builtins`. It is the foundation layer of the caisson
family; it is useful by itself to anyone who wants to compose an
extensible library out of overlay-shaped pieces without depending on
nixpkgs, flake-parts, or any other flake.

## The entry contract

The unit of composition is an *entry*:

```nix
{
  key = "example.base";   # stable identity: a string, or null
  imports = [ ];          # entries this entry depends on
  overlay = final: prev: { greet = name: "hello, ${name}"; };
  origin = toString ./base.nix;  # optional: the file it was built from
}
```

`origin` is optional. `mkLibOverlay` and `mkPkgOverlay` set it when
they build an entry from a file.

`compose` takes a list of entries and produces the composed library
plus composition metadata:

```nix
let
  core = (builtins.getFlake "github:nix-caisson/caisson-core").lib.caisson-core;

  base = {
    key = "example.base";
    imports = [ ];
    overlay = final: prev: { greet = name: "hello, ${name}"; };
  };

  loud = {
    key = "example.loud";
    imports = [ base ];
    overlay = final: prev: { greet = name: "${prev.greet name}!"; };
  };
in
(core.compose { entries = [ loud ]; }).lib.greet "world"
# => "hello, world!"
```

## Semantics

- **Imports are reachability.** Listing an entry pulls its transitive
  imports into the composition. Entries are collected by a
  depth-first, post-order walk, so an entry's imports precede it.
- **The key is identity.** A keyed entry appears once no matter how
  many entries import it. The *first* occurrence of a key fixes its
  position; the *last* occurrence supplies its value, so mentioning a
  key again replaces that entry wholesale. Two occurrences of a key
  that both carry an `origin`, with different origins, are refused,
  since one key names one entry. An entry without an `origin`
  replaces, and is replaced, as described. A replacement inherits the
  replaced entry's position: its imports are pulled into the
  composition, but they land later, guaranteeing reachability rather
  than precedence.
- **Cycles terminate.** The walk skips a key that is already on its
  path. The members of a cycle are placed in the same post-order: a
  member follows the members the walk reaches through its imports,
  so the member reached first comes last.
- **Each entry is walked once.** However many paths reach an entry,
  cycles included, the walk walks it once. It walks the entry again
  only where a key beneath it has taken another entry since, or
  where an import it skipped for being on the path is off the path
  and is not the entry its key holds.
- **Keyless entries are a local tail.** An entry with `key = null`
  cannot be imported. Keyless entries apply after the entire keyed
  world, in list order, and stack when listed repeatedly. They are
  the consumer's private patch layer: having no key, they can never
  be replaced by another entry.
- **Application is a classic overlay fold.** `prev` is everything
  accumulated so far; references through `final` refer to the finished
  fixpoint. A law follows from the fixpoint itself: an overlay's
  output attribute *names* must not depend on `final`.
- `compose` also returns `meta` (key order, winning entries, tail
  length) so tooling can inspect and lint a composition; `compose`
  itself does not warn, because linting belongs to that tooling.

## Ecosystem-source resolution

`resolve` implements layered lookup for handing ecosystem sources
(the tree a library or an evaluator is loaded from) to higher layers:

```nix
core.resolve {
  name = "some-ecosystem";
  explicit = null;        # highest priority when non-null
  defaults = { };         # the client repository's declared defaults
  dependencies = { };     # the tree's dependencies, matched by exact name only
}
```

Priority is explicit argument, then declared default, then the
dependency with exactly the declared name. A null explicit argument
or a null default gives no source, and the next layer is used. A full miss returns `null`; `resolve`
can never throw or format an error message, because interpreting a
miss is deliberately the calling layer's job.

`selectedSourceName` names the dependency a selection returns:

```nix
core.selectedSourceName {
  selection = dependencies: dependencies.some-pin;   # a function of the dependencies
  dependencies = { some-pin = …; };
}
# => "some-pin"
```

It applies the selection to a copy of `dependencies` in which each
dependency carries its name, and returns the name that the result
carries. A selection that builds its value in another way, such as a
directory inside a dependency, gives `null`. The copy forces a
dependency only where the selection uses it.

## The library lifecycle

`mkLib` builds a composed library from registered overlays and
modules over the empty seed, and injects the `caisson-core` namespace
(machinery, module registry, manifest) into the result:

```nix
core.mkLib {
  # The tree's dependencies, which registered overlays and modules
  # get as `closure-lib.caisson-core.libManifest.dependencies`, and
  # the tree's root (see Dependencies and the root). Only
  # `dependencies` is required.
  dependencies = { };
  root = null;
  conventions = null;                 # a function of the root's path that
                                      # gives the registry arguments the
                                      # call leaves out, such as defaultDirs
                                      # (see Registering from directories)
  defaultEcosystemSrc = dependencies: { some-ecosystem = dependencies.some-pin; };
                          # the tree's default source per ecosystem, by
                          # exact name, selected from `dependencies`; returned
                          # by `ecosystemSrc`
  upgrades = {                        # the default updater of each pinned dependency,
    some-pin = { updater = "tag"; args.pattern = "^v[0-9.]+$"; };
  };                                  # by name (see Dependencies and the root)
  modules = lib: { };                 # class-keyed local registrations,
                                      # given the bootstrap lib
  configs = lib: { };                 # integration-keyed configurations
                                      # (configs/<integration>/<name>), given
                                      # the bootstrap lib
  libOverlays = lib: { };             # named overlay registrations, given
                                      # the core lib; an entry is made with
                                      # lib.caisson-core.mkLibOverlay
  libOverlayImports = lib: [ lib.caisson-core.libManifest.libOverlays.my-overlay ];
                                      # selection for this library, given
                                      # the core lib; defaults to the
                                      # entries named default
  extraLibOverlayImports = lib: [ ];  # entries added to that selection
  pkgOverlays = lib: { };             # named package overlay registrations,
                                      # given the bootstrap lib; an entry is
                                      # made with lib.caisson-core.mkPkgOverlay
  evalDataDirs = lib: { };            # kind-keyed directories that
                                      # evaluation reads, given the
                                      # bootstrap lib; an entry is made
                                      # with lib.caisson-core.mkEvalDataDir
  sourceDirs = lib: { };              # kind-keyed directories that
                                      # packages build from, given the
                                      # bootstrap lib; an entry is made
                                      # with lib.caisson-core.mkSourceDir
  pkgSets = lib: { };                 # package configs by config name, each
                                      # an integration's mkConfiguration
                                      # call, given the registered lib
  packages = lib: [ ];                # package entries, given the
                                      # bootstrap lib; built with
                                      # lib.caisson-core.mkPackages or
                                      # mkRawPackages (see Packages)
  projects = dependencies: { inherit (dependencies) some-pin; };
                                      # consumed projects by project name,
                                      # selected from `dependencies`
  systems = [ "x86_64-linux" ];       # the platforms the tree builds on;
                                      # null when absent
  name = "my-project";                # the project's name, also the
                                      # namespace it contributes to the
                                      # composed library; null when absent
}
```

The signature is the pattern above, with no `...`: a missing or
unexpected argument is Nix's error at the call site, naming
`mkLib` and pointing at the pattern, whose comments say what each
argument is.

The rest of this section is reference, one topic per heading:

- how the library is built: [Stages](#stages),
  [Selecting lib overlays](#selecting-lib-overlays),
  [Overlay registries](#overlay-registries),
  [Registering from directories](#registering-from-directories),
  [Module classes](#module-classes),
  [Data directories](#data-directories),
  [Libraries loaded from a source](#libraries-loaded-from-a-source);
- what it holds: [The composed library](#the-composed-library),
  [The closure](#the-closure),
  [Composing caisson-core](#composing-caisson-core),
  [Projects](#projects), [Package overlays](#package-overlays),
  [Packages](#packages);
- what it records: [The manifest](#the-manifest), [History](#history),
  [Phase manifests](#phase-manifests);
- the tree of configurations: [Configurations](#configurations),
  [Full and childless evaluations](#full-and-childless-evaluations),
  [Per-system evaluation](#per-system-evaluation),
  [`forChildren`](#forchildren),
  [Telling names apart](#telling-names-apart-elide),
  [Finding a manifest](#finding-a-manifest-manifestof).

### Stages

The library is built in stages. Each is a new fixpoint over the
empty seed with a manifest in `caisson-core.libManifest`, and each
exists because some argument to `mkLib` is a function of it.

| Stage | What it holds | Arguments that receive it | Its manifest lacks |
| --- | --- | --- | --- |
| core | caisson-core's entries, with the lib overlay registry on its manifest | `libOverlays`, `libOverlayImports`, `extraLibOverlayImports` | everything below |
| bootstrap | the core lib plus the selection, which is where the integrations are | `modules`, `configs`, `pkgOverlays`, `evalDataDirs`, `sourceDirs` | `modules`, `moduleProjects`, `configs`, `pkgOverlays`, `pkgOverlayProjects`, `evalDataDirs`, `evalDataDirProjects`, `sourceDirs`, `sourceDirProjects`, `pkgSets` |
| registered | the same entries, with those registrations on the manifest | `pkgSets` | `pkgSets` |
| full | the registered lib plus `pkgSets` | none: `mkLib` returns it | nothing |

- `pkgSets` receives the registered lib because a package config
  selects from the registered modules and package overlays.
- The core, bootstrap and registered manifests have
  `childless = true`.
- A registration made at an earlier stage still closes over the full
  lib. The constructors those libs hold (`mkModule` and every
  `mkModule` it binds to a registry key, `mkLibOverlay`, `mkPkgOverlay`)
  give `closure-lib` the full lib, whose manifest holds the registry
  the entry joins.
- A same-key registration replaces one of caisson-core's entries from
  the bootstrap stage on. The core lib keeps the original.

### Selecting lib overlays

A `libOverlays` registration makes its entries with
`lib.caisson-core.mkLibOverlay`, and a selection refers to entries in
the registry, as `lib.caisson-core.libManifest.libOverlays.<name>`.

The registry names `core` and `default` carry meaning, for the
composition and for every project it lists in `projects` alike:

- The entry named `core` (`core`, `<project>/core`) composes whatever
  the selection, after caisson-core's entries.
- The entry named `default` (`default`, `<project>/default`) is the
  default selection.

`<project>` is a project the composition lists. An entry that a listed
project re-exports from a project it lists, such as
`<project>/<other>/default`, is not named `default` in the
composition. The listed project selects such an entry for itself, as
its `default` or otherwise.

`namedKeys manifest name` gives the keys that name the entry `name` in
the composition that the lib manifest `manifest` records. They are
`<project>/<name>` for each project in the manifest's `projects`, in
the order of their names, then `name`. Each registry holds the ones
registered in it. The layer that evaluates modules and builds package
sets selects the modules and package overlays named `core` and
`default` by the same rule.

Any other entry composes when a selection names it or a composed
entry imports it.

- `libOverlayImports` replaces the default selection. The entries
  named `core` compose whatever it returns.
- `extraLibOverlayImports`, of the same form, adds to the selection,
  whichever it is.

The manifest records the selection in `libOverlayImports`: `act`
(`default`, `appended` or `reset`), the entries named `core` and
`default`, each as `{ key; level; file; }`, and `selected`, the keys
the selection named before their imports.

### Overlay registries

A library and a package set are built the same way: keyed overlays
over an empty set, held in a registry that merges what consumed
projects contribute with what the tree registers, from which a
selection is applied. The lib overlay registry and the package overlay
registry share the code for this, and the tests run every case below
against both.

- **Entry.** `{ imports ? [ ]; overlay; }` under a name. Its key is
  the name the composing tree registers it under.
- **Projects.** Entries from a project join as `<project>/<name>`.
  The keys their imports carry are renamed with them: a key without a
  `/` is a name of that project and takes the project as prefix; a key
  with a `/` names an entry the project took from another project and
  is kept, so two projects that import the same entry import one
  entry. A local registration wins a name collision.
- **Imports.** An import is a name or an entry.
  - A name is looked up in the registry where the importer is
    registered: `imports = [ "base" ];` for a neighbour,
    `imports = [ "project/base" ];` for an entry from a consumed
    project. A name nothing registers is an error that lists what is
    registered.
  - An entry under a key the registry holds resolves to the entry the
    registry holds under that key. An entry under no registered key is
    composed as given; without a key it gets one derived from its
    importer.
- **Replacement.** Because imports resolve to registered entries,
  registering under a name replaces that entry for everything that
  imports it.
- **Selection.** Each entry is applied after the entries it imports,
  and each key once: where the key first occurs, with the value from
  its last occurrence.
- **Clashes.** Two entries built from different files under one key
  are refused. An entry built from a function records no file and is
  not told apart.

What differs between the two is who ties the fixpoint. `mkLib`
composes the library from its selection. Nothing in caisson-core ties
a package set: `pkgOverlaysFor selection` gives the overlays in order,
and the layer that builds package sets applies them.

### Registering from directories

A tree with this layout can derive its registrations from its
directories, using the readers in the lib each registry function is
handed:

| Directory | Registration |
| --- | --- |
| `modules/<class>/<name>/default.nix` | `modules = lib: lib.caisson-core.mkModules ./modules;` |
| `configs/<integration>/<name>/default.nix` | `configs = lib: lib.caisson-core.mkModules ./configs;` |
| `lib-overlays/<name>/default.nix` | `libOverlays = lib: lib.caisson-core.mkLibOverlays ./lib-overlays;` |
| `pkg-overlays/<name>/default.nix` | `pkgOverlays = lib: lib.caisson-core.mkPkgOverlays ./pkg-overlays;` |
| `eval-data-dirs/<kind>/<name>/` | `evalDataDirs = lib: lib.caisson-core.mkEvalDataDirs ./eval-data-dirs;` |
| `source-dirs/<kind>/<name>/` | `sourceDirs = lib: lib.caisson-core.mkSourceDirs ./source-dirs;` |
| `packages/<attr.path>/package.nix` | `packages = lib: lib.caisson-core.mkPackages ./packages;` |

- A reader is a function of the lib that the registry function is
  handed, so a composition that registers another
  `caisson-core/readers` entry reads its directories with that entry.
- An entry is a directory holding a `default.nix`, or a symlink to
  such a directory. An entry of `eval-data-dirs` or `source-dirs` is
  any directory, or a symlink to one, whatever it holds. A symlink
  counts as what it points to. Anything else in a directory being read
  is listed under its name, a symlink to a file and a symlink that
  points to nothing included, and forcing its value throws an error
  that names it and says what the directory may hold. Listing the
  directory does not throw, so an evaluation that forces no stray
  entry succeeds, and one that forces every entry fails. A stray file
  cannot silently vanish from a registry. The packages readers are
  the exception (see Packages).
- `mkLibOverlays` applies `mkLibOverlay` to each entry,
  `mkPkgOverlays` applies `mkPkgOverlay`, `mkEvalDataDirs` applies
  `mkEvalDataDir`, `mkSourceDirs` applies `mkSourceDir`, and
  `mkPackages` applies `mkPackage`.
- A directory that does not exist registers nothing: each reader
  gives the empty set for it, or the empty list of packages. In a
  flake, a directory git does not track is not in the flake source,
  so it registers nothing too.
- A tree with another layout writes the registrations by hand, and
  passes its packages to `mkRawPackages` (see Packages).
- `mkLib` checks what each registry function returns. `modules` and
  `configs` return an attribute set keyed by registry key, each an
  attribute set of modules by name. `libOverlays` and `pkgOverlays`
  return an attribute set of entries by name, each an attribute set
  with `overlay`, which is what the entry constructors return. A
  return value of another shape is refused when the registry is first
  forced, and the refusal names the argument. Every composition uses
  the lib overlay registry, so a `libOverlays` return value of another
  shape fails any use of the library. A registry key of `modules` or
  `configs`, or an entry of `libOverlays` or `pkgOverlays`, is refused
  when it is forced if it has another shape. The refusal names the key
  or the entry, and the argument.

`defaultDirs path` gives the registrations in the table, for the
directories under `path`, as an attribute set with the names
`modules`, `configs`, `libOverlays`, `pkgOverlays`, `evalDataDirs`,
`sourceDirs`, and `packages`. Each value is the function from the
table. Every name is present whatever `path` holds.

`defaultDirs` is a `conventions` for `mkLib`. `mkLib` calls
`conventions` with the `path` of its `root`, and each registry
argument (`modules`, `configs`, `libOverlays`, `pkgOverlays`,
`evalDataDirs`, `sourceDirs`, `pkgSets`, and `packages`) that the
call leaves out or passes as null takes the field of the same name:

```nix
core.mkLib {
  dependencies = { };
  root = { outPath = ./.; path = ./.; };
  conventions = core.defaultDirs;
}
```

- A registry argument that the call gives wins over the field of
  `conventions`.
- A field that `conventions` does not give is no registration, so a
  `conventions` written for an older `mkLib` keeps working. A field
  that names no registry argument is ignored.
- `conventions` with no `root`, or with a root whose `path` is null,
  is refused, since `conventions` takes that path as its argument. `conventions` that is not a function, or that returns
  something other than an attribute set, is refused with what it is
  or returned.
- A field of `conventions` that the registry argument refuses is
  refused as that field: the refusal names `conventions` and the
  field, such as "the `modules` field that `conventions` returns".

Each function `defaultDirs` returns takes its reader from the library
`mkLib` hands it. A call that registers more than a directory holds
gives that argument, and can refer to the root's path as
`lib.caisson-core.libManifest.root.path` in the library the argument
receives:

```nix
core.mkLib {
  dependencies = { };
  root = { outPath = ./.; path = ./.; };
  conventions = core.defaultDirs;
  libOverlays = lib:
    lib.caisson-core.mkLibOverlays (lib.caisson-core.libManifest.root.path + "/lib-overlays") // {
      extra = lib.caisson-core.mkLibOverlay ./extra;
    };
}
```

### Module classes

The first level of a directory that `mkModules` reads is the registry
key, whatever its name. Each entry registers through
`caisson-core.mkModule` in the library, given the directory name as
the registry key. Under `modules`, the registry key is the class of
the module. Under `configs`, it is the name of the integration the
configuration belongs to: `configs/flake-parts/<name>` holds modules
of the class `flake`. caisson-core keeps no list of classes. The
integration that evaluates a class declares the class itself.

### Data directories

`evalDataDirs` and `sourceDirs` register directories of files, keyed
by kind and then name. The first level of `eval-data-dirs` and of
`source-dirs` is the kind, whatever its name, and caisson-core keeps
no list of kinds.

- `evalDataDirs` holds files that evaluation reads, such as the
  `flake.lock` of a pin set, SSH keys, and JSON that a module imports.
- `sourceDirs` holds data that packages build from, such as the
  source of a package, which a derivation takes as `src`.
- `mkEvalDataDir path` and `mkSourceDir path` each return the path
  itself. Both refuse any other value, and neither filters files.
  `lib.fileset.toSource` takes an entry as `root`.
- `mkLib` checks both registries, the local registrations and those
  a listed project contributes alike. Each kind is an attribute set
  of entries by name, and each entry is a path or a string with
  store-path context, which is what the entry constructors return. A
  kind or an entry of another shape is refused when it is forced, and
  the refusal names it, the registry, and, for a contributed one,
  the project.
- Nothing in either registry is for secrets: the entries of both are
  in the store whenever the tree that holds them is.

A tree whose source sits at its root can register it by hand:

```nix
sourceDirs = lib: { rust-crates.app = lib.caisson-core.mkSourceDir ./.; };
```

### Libraries loaded from a source

Nothing is composed over, and caisson-core ships no entry for any
ecosystem. A library that exists outside the tree arrives as an
entry that some project registers. Such an
entry loads the library from a source and merges it in, so the names
it adds come from the source.

- It takes the source that `prev.caisson-core.ecosystemSrc "<name>"`
  returns (see below), and so loads the library of the composition it is
  composed into, whichever tree registered it.
- An overlay that calls functions from that library imports the
  entry by key, so composing the overlay composes the entry.
- An entry imported under a key the composing tree registers resolves
  to the entry in that tree's registry. Registering under the key replaces
  the entry wherever it is composed.
- A composition that supplies no source fails only where the entry is
  composed.

The caisson framework supplies such an entry for the library its
integrations call.

### The composed library

The composed library holds these names under `caisson-core`:

| Group | Names |
| --- | --- |
| Composition | `mkLib`, `mkExtendedLib`, `coreEntries`, `compose`, `resolve`, `importApply` |
| Entry constructors | `mkLibOverlay`, `mkPkgOverlay`, `mkModule` (given a registry key), `mkEvalDataDir`, `mkSourceDir`, `mkPackage` |
| Directory readers | `mkModules`, `mkLibOverlays`, `mkPkgOverlays`, `mkEvalDataDirs`, `mkSourceDirs`, `mkPackages`, `mkShardedPackages`, `mkRawPackages`, `defaultDirs` |
| Package overlays | `pkgOverlaysFor` |
| Registry names | `namedKeys` |
| Manifests | `libManifest`, `pkgsManifest`, `evalManifest`, `manifestOf`, `namePathOf`, `definers`, `projectOfFile` |
| Rebuilding a stage | `withManifests`, `withEvaluation`, in a library that `mkLib` builds (see Phase manifests) |
| Configurations | `mkConfiguration`, `finalizeChild`, `finalizeTop`, `elide`, `isManifest`, `isNoEvaluations` |
| Deferred configurations | `mkDeferredConfiguration`, `deferChild`, `isDeferred`, `isDeferredConfiguration`, `mkArg`, `isArg` |
| Ecosystem sources | `ecosystemSrc`, `selectedSourceName` |
| Lists | `lists.unique`, `lists.zipListsWith`, `lists.init`, `lists.last` |
| Attribute sets | `attrsets.genAttrs`, `attrsets.filterAttrs` |
| Strings | `strings.hasInfix` |
| Functions | `functions.functionArgs`, `functions.setFunctionArgs` |

The last four rows are what code written on caisson-core needs and
`builtins` lacks, grouped as the nixpkgs library groups the functions
with the same names. With them such code can be composed in a
library that holds no other library.

The registries are in the manifest and nowhere else in the library:
`libManifest.modules`, `libManifest.configs`,
`libManifest.libOverlays`, `libManifest.pkgOverlays`,
`libManifest.evalDataDirs`, and `libManifest.sourceDirs`. A
`libOverlayImports` selection refers into `libManifest.libOverlays`,
and a package set selects from `libManifest.pkgOverlays`.

`mkExtendedLib overlays` composes the list `overlays` of lib overlay
entries over the empty seed and returns the library. The library
holds only what the entries add. An entry is an
`{ key ? null, imports ? [ ], overlay }` attribute set, such as
`mkLibOverlay` returns. Each entry is applied after the entries it
imports, and each key is applied once. The composition has no
registry, so a name given in place of an entry is refused.

`ecosystemSrc <name>` is the source the composition supplies for an
ecosystem, by exact name: the source its `defaultEcosystemSrc`
selects for that name, else the source it pins under that name, else
null. It is fixed by the arguments to `mkLib`, so an overlay composed
after caisson-core's entries may call it through `prev` to decide
what it adds. An entry that a project contributes then gets the source
from whichever composition it is composed into.

### The closure

A registered file receives the closure, an attribute set, as its
first argument list:

- a lib overlay file takes
  `{ closure-lib, mkLibOverlay, mkModule, ... }`;
- a package overlay file takes `{ closure-lib, mkPkgOverlay, ... }`;
- a module file takes `{ closure-lib, mkModule, ... }`.

`closure-lib` is the composed library from the composition that
registered the file, bound lazily. So the functions in an overlay,
and a module, refer to that composition's registry as
`closure-lib.caisson-core.libManifest.modules.<class>` wherever they are later
composed or evaluated. That composition's dependencies are in the
same manifest, under
`closure-lib.caisson-core.libManifest.dependencies`.

### Composing caisson-core

caisson-core composes itself. `lib/default.nix` holds the primitive,
`compose`. It composes the overlays under
`lib-overlays/<name>/default.nix` (`compose`, `resolve`, `lifecycle`,
`readers`, `lists`, `attrsets`, `strings`, and `functions`) over the
empty seed into the `caisson-core` namespace.

`mkLib` composes the same entries into every library it builds,
keyed `caisson-core/<name>`. So `import caisson-core` and
`caisson-core` inside a composed library are one definition, and each
part is a registered entry that a same-key entry replaces.

`coreEntries { dependencies, defaultEcosystemSrc }` returns those entries for a
composition assembled with `compose` directly.

### Projects

`projects` is a function of `dependencies`, the same set
`defaultEcosystemSrc` receives, returning the consumed projects by
project name:

```nix
projects = dependencies: { inherit (dependencies) some-pin; };
```

A value that is not a function is refused with a message that shows
this form.

`mkLib` passes each project to `manifestOf`: where the project
carries a manifest, what that manifest exports (`outputs.exports`) is
its contribution.
A project with no manifest is an attribute set with `libOverlays`,
class-keyed `modules`, `pkgOverlays`, and kind-keyed `evalDataDirs`
and `sourceDirs` dictionaries itself. Its entries join the registered
dictionaries under `<project>/<name>`, so the selections keep
per-item choice and a local registration wins a name collision. A
project with neither a manifest that exports entries nor any of these
dictionaries is refused, with a message that names the project.

What the function returns for a project depends on which pin reader
in the caisson framework produced `dependencies`:

- `pins.flake` hands over each flake input as Nix resolved it, its
  outputs included, so when the input is a caisson project `lib`
  carries the manifest, and the dependency is the project.
- `pins.flake-compat` hands over each flake input in a `flake.lock` as
  flake-compat evaluates it, the same shape, so the selection is the
  same.
- `pins.npins` hands over each pin as the source tree npins fetched,
  `{ outPath; pin; }`, which carries no manifest. The project is what
  the `default.nix` at its root evaluates to, which for a caisson
  project is its top configuration, the outermost one. The tree
  selected without the import is refused, since it would contribute
  nothing.

```nix
# pins.flake or pins.flake-compat
projects = dependencies: { inherit (dependencies) some-pin; };

# pins.npins
projects = dependencies: { some-pin = import dependencies.some-pin; };
```

Each registry records where an entry came from, so an export selector
can keep the entries the composition registered:

- A lib overlay entry carries `project`: null for a local
  registration, the project name for a contributed entry, and
  `caisson-core` for the entries caisson-core is made of.
- For modules the manifest holds the same under
  `moduleProjects.<class>.<name>`, beside the module dictionary,
  since a module value cannot carry a field without becoming a
  different module.
- For data directories the manifest holds the same under
  `evalDataDirProjects.<kind>.<name>` and
  `sourceDirProjects.<kind>.<name>`, beside each registry.
- For lib overlays and package overlays the manifest also holds it by
  name, under `libOverlayProjects.<name>` and
  `pkgOverlayProjects.<name>`, beside each registry. A filter on these
  forces no entry, so an entry that throws when it is forced fails
  only what forces it: its selection, its export, or a check that
  forces every entry.

The error from an overlay entry that throws when it is forced names the
entry and the project that exports or registers it, in its context.

### Package overlays

The package overlay registry holds package overlays shaped like a lib
overlay entry. A file handed to `mkPkgOverlay` takes the closure
`{ closure-lib, mkPkgOverlay, ... }` and returns
`{ imports ? [ ], overlay }`, where `overlay` is an overlay for a
package set (`final: prev:`).

Every registered entry carries:

| Field | Value |
| --- | --- |
| `key` | its registry name |
| `origin` | the file it was built from, null for an entry built from a function |
| `project` | null for a local registration, the project name for a contributed entry |

A selection of the local entries alone is a filter on `project`.

How entries are keyed, how imports are resolved and how a selection
is walked is in [Overlay registries](#overlay-registries), and is the
same as for lib overlays. Nothing in caisson-core applies the
registry: `pkgOverlaysFor selection` turns a list of entries into the
list of overlays a package set applies.

The entries named `core` (`core`, `<project>/core`) compose in every
package set, and the entries named `default` (`default`,
`<project>/default`) are the default selection, as for lib overlays
and modules. `namedKeys` gives their keys, so an entry that a listed
project re-exports, such as `<project>/<other>/default`, is not among
them. The layer that builds package sets applies both.

### Packages

`packages` registers the tree's packages: a function that takes the
bootstrap library and returns a list of package entries. The entries
usually come from a directory with one directory per package, named
after its attribute path, segments separated by dots, that holds its
`package.nix`:

```nix
# packages/hello/package.nix
# packages/kdePackages.qtHello/package.nix
# packages/nodePackages."hello.js"/package.nix
packages = lib: lib.caisson-core.mkPackages ./packages;
```

The manifest records the entries as `packages`, in every stage, so a
registry argument takes them from the library it receives. A
`packages` that is not a function, a return value that is not a
list, or an item that is not a package entry is refused when the
entries are forced, and the refusal names the argument.

A package file takes the closure as its first argument list, as a
module or a package overlay file does, and returns the function that
`callPackage` calls:

```nix
{ closure-lib, ... }:
{ rustPlatform }:
rustPlatform.buildRustPackage {
  pname = "app";
  version = "0.1.0";
  src = closure-lib.caisson-core.libManifest.sourceDirs.rust-crates.app;
  cargoLock.lockFile = closure-lib.caisson-core.libManifest.sourceDirs.rust-crates.app + "/Cargo.lock";
}
```

`closure-lib` is the library of the tree, bound when the file is
imported. It is no argument of `callPackage`, so `.override` cannot
replace it, and `lib` is the `lib` of the package set. A file that
uses neither `closure-lib` nor `mkPackage` starts with `{ ... }:`.

- `mkPackage file` applies the closure,
  `{ closure-lib, mkPackage, ... }`, to a package file, a path or the
  function, and returns the function that `callPackage` calls. A file
  without the closure layer is refused. A package file calls
  `mkPackage` from its closure on another file to declare a
  sub-package.
- `mkRawPackages { "<attr.path>" = <package function>; }` makes one
  entry per attribute, in the order of the names: `attrPath` as a
  list of strings, `package`, the function `callPackage` calls, and
  `project`, the `name` the manifest of the library records, or null.
  A name is split on dots, and a segment written in double quotes
  keeps its dots, so `nodePackages."hello.js"` is
  `[ "nodePackages" "hello.js" ]`. A backslash in quotes escapes the
  byte after it. A name with an empty unquoted segment or an open
  quote is refused when its entry is forced. A value that is not a
  function is refused, naming its key, where its package is called.
- `mkPackages dir` makes one entry for each directory in `dir`, whose
  `package.nix` is `dir/<attr.path>/package.nix`: it gives each
  directory name `mkPackage` of its `package.nix` and passes that set
  to `mkRawPackages`.
- `mkShardedPackages dir` makes the same entries for each directory
  `dir/<shard>/<attr.path>`, sharded as nixpkgs' by-name is. The shard
  is not checked: a package under the wrong shard gets the attribute
  path of its directory name all the same.
- Both readers list the directories at a fixed depth and leave out a
  file beside them. A directory without a `package.nix` fails where
  its package is called.

A tree whose packages are not in a packages directory passes its
package functions to `mkRawPackages`. Its entries are the same as a
packages directory gives for the same functions:

```nix
packages =
  lib:
  lib.caisson-core.mkRawPackages {
    "kdePackages.qtFoo" = lib.caisson-core.mkPackage ./nix/qt-foo.nix;
    greet = { writeShellScriptBin }: writeShellScriptBin "greet" "echo hello";
  };
```

An entry holds no scope and no package set. caisson-core places
nothing: the layer that builds package sets places the entries.
Consumed projects contribute no entries. Their packages come through
the package overlays they export.

### The manifest

The manifest describes the composition and is recorded at
`caisson-core.libManifest`.

| Field | What it holds |
| --- | --- |
| `type` | `"lib"` |
| `name` | the project name as declared on `mkLib`; absent when none is declared |
| `dependencies` | the tree's dependencies. The pin files a directory reader read are stated relative to the root when the directory lies inside `root.path` or `root.outPath`, and `pin.dir` is kept otherwise. Each dependency with a `pin` carries `upgrade`, its default updater (see Dependencies and the root) |
| `root` | the tree being built; null for a library that no project tree is built from, such as one composed inside a test or a check |
| `defaultEcosystemSrc` | what the `defaultEcosystemSrc` function of `mkLib` returned for the dependencies |
| `systems` | as declared on `mkLib` |
| `defaultEcosystemSrcNames` | for each ecosystem `defaultEcosystemSrc` returns a source for, the name `dependencies` holds that source under, or `null` when the selection builds the value in another way (`selectedSourceName`) |
| `projects` | what the `projects` function returned |
| `libOverlays`, `modules`, `pkgOverlays`, `evalDataDirs`, `sourceDirs` | the registered dictionaries, with project entries prefixed and local entries winning |
| `moduleProjects`, `evalDataDirProjects`, `sourceDirProjects` | where each module and each data directory came from, by class or kind and then name |
| `libOverlayProjects`, `pkgOverlayProjects` | where each lib overlay and each package overlay came from, by name |
| `configs` | the `configs` registration |
| `pkgSets` | the package configs the `pkgSets` function declared, each finalized |
| `packages` | the package entries of the `packages` registry, in every stage (see Packages) |
| `entries` | the selection in composition order |
| `libOverlayImports` | how the composition selected its lib overlays (see Selecting lib overlays); absent from the core lib's manifest |
| `history` | the events recorded on the way to the lib |
| `namespaces` | the names in the lib's namespaces (see below) |

The lib `mkLib` returns is the full lib for a root declaration, so
`childless` is false, `parent` is null, and `ancestors`, `inputs`,
`nearest` and `children` are empty.

**`name`** is the name the composition holds for itself, and the
namespace its overlays contribute to the composed library. It is not
passed anywhere: code that uses it takes it from the composed
library. A
layer above gives that name to a configuration no parent declares,
since a name is otherwise the attribute a parent declares a child
under.

**`namespaces`** holds the names in the namespaces of the manifest's
lib. `caisson-core` lists the names in
`caisson-core`. The namespace of the composition, under its `name`,
and the namespace of each listed project, under its name in
`projects`, map each of their attributes to its names when it is an
attribute set, and to null when it is not one or throws. A project
whose namespace the lib does not hold as an attribute set is left
out. Each stage's manifest lists the names in that stage's lib.

**`entries`** lists each entry as `{ key, opaque }`, with the entries
caisson-core forces first. An entry is opaque when its key names no
registry entry, which is an overlay imported by value and not
registered. A keyless entry gets a synthesized `keyless/<n>` key.

**`pkgSets`** entries are configurations (see Configurations below).
`mkLib` finalizes each entry with its attribute name in `pkgSets`
(`stable` for `pkgSets.stable`) as `name` and with the registered
manifest as its parent, so anything else declared there is
refused where it is declared. The registered manifest lacks `pkgSets`,
so the full manifest lists the configs without containing itself.
caisson-core interprets nothing in them beyond the manifest shape.

### History

`history` lists the events in stage order, and each stage starts from
the history the stage before it recorded:

| Stage | Events it adds |
| --- | --- |
| core | one `layer` event per caisson-core entry, then the lib overlay registrations |
| bootstrap | one `layer` event per entry it composes that the core stage did not, in composition order: the selection, and a registration replacing a caisson-core entry, which so comes after the entry it replaces |
| registered | the `modules`, `configs`, `pkgOverlays`, `evalDataDirs` and `sourceDirs` registrations |
| full | the `pkgSets` registrations |

Each event has:

- `manifest`, the name path, empty for the root lib;
- `type`;
- `operation`, `registry` or `layer`;
- `key`;
- `index`, its position within its operation;
- `origin`: `project`, and `file` where the entry was built from a
  file. A lib overlay built from a file records it as `origin`.

A layer event also carries, lazily, the sides of its overlay call
`final: prev: result`, as the stage that recorded it composed them:
`result`, the attribute set its overlay returned, and `prev`, the
accumulation it received.

`definers manifest [ "my-project" "helper" ]` uses them. It returns
the layers that define that path in order, the winner last, each with
its value after the layer and its binding position when that lies in
the file the layer comes from. A layer returning `prev.x // { ... }`
carries the names under `x` without defining them.

### Phase manifests

A lib carries a manifest per evaluation phase. `libManifest` is
filled in by `mkLib`. `pkgsManifest` and `evalManifest` are present
and null, for the layers that build package sets and module
evaluations to fill in on the libraries they hand out.

Every stage `mkLib` builds carries
`caisson-core.withManifests { pkgsManifest = manifest; }`, which
rebuilds that stage from its declaration with the given phase
manifests filled in: the same entries and `libManifest`, composed as
a new fixpoint, so everything that refers to a phase manifest through
the fixpoint gets the filled-in manifest.

- It is how a package set integration hands out `pkgs.lib`: the lib the
  package config was declared under (the registered lib, for a
  `pkgSets` entry) with `pkgsManifest` filled in.
- Only `pkgsManifest` and `evalManifest` are accepted, each a manifest
  or null.
- A rebuilt lib carries `withManifests` too, keeping what is already
  filled in.
- `caisson-core.withEvaluation { evalManifest; crossChildLevels; }`
  rebuilds the stage the same way for a module evaluation, with
  `evalManifest` filled in and its `finalizeChild` and `deferChild`
  bound to `crossChildLevels`, what the evaluation gives the
  configurations it finalizes through `unsafeCrossChildReferences`.
  `mkConfiguration` builds the lib of each evaluation with it.

### Configurations

A configuration is a module evaluation that sits in a tree: a NixOS
machine, a home, a flake. It is called as a function
`{ name, parent }: <manifest>`, and `finalizeChild` or `finalizeTop`
calls it with its name and its parent. It is an attribute set that holds
its integration as `type`, which is available without calling it, and
that is called through `__functor`.

`caisson-core.mkConfiguration { type; evaluate; class ? null; record ? { }; recordFromEvaluation ? [ ]; perSystem ? false; system ? null; structural ? false; }`
returns one:

| Argument | Meaning |
| --- | --- |
| `type` | the integration name |
| `evaluate` | the evaluator call. It takes `{ lib, manifest }`, the lib the evaluation runs on and the manifest being built, and returns an attribute set of the fields below |
| `class` | the module class of the evaluation, null for one that has none. The manifest records it as `class` (see [`forNearestChildren`](#fornearestchildren)) |
| `record` | plain data the integration adds to the manifest. It may not name a field `mkConfiguration` writes |
| `recordFromEvaluation` | the names of fields of the manifest that the evaluation fills in, from the `record` that `evaluate` returns. The names are given here because the fields of a manifest are known before anything evaluates. A name may not name a field `mkConfiguration` writes |
| `perSystem` | whether the configuration is evaluated once per system (below) |
| `system` | the system a configuration evaluated once is evaluated for, null for none (below). A per-system configuration may not state one |
| `structural` | whether the configuration groups the configurations nested in it. The manifest records it as `structural`. Such a configuration is no level for `forDirectChildren` (see [`forDirectChildren`](#fordirectchildren)) |

`evaluate` returns:

| Field | What it holds |
| --- | --- |
| `value` | the evaluation as the evaluator returned it. It is required |
| `outputs` | the integration's references into the value, `{ }` where it is left out |
| `children` | the finalized child configurations by integration and then name, `{ }` where it is left out |
| `forChildren`, `forNearestChildren`, `forDirectChildren` | what the evaluation gives the configurations beneath it (sections below) |
| `argsNeeded`, `discoverArgs` | the args the evaluation takes and the program that finds them (see [Deferred configurations](#deferred-configurations)) |
| `record` | an attribute set whose fields named in `recordFromEvaluation` the manifest holds under those names. A field it leaves out is null on the manifest, and a field not named in `recordFromEvaluation` is ignored |
| `events` | the events the evaluation records, in the order they happened, each with its `operation` (`declaration` for what is handed to the evaluator), its `key` and its `origin`, `{ project, file }`. They are taken from the childless evaluation. The manifest's `history` is the history of its parent, then these events, each with the manifest's name path, its type and its index within its operation, then, on the full manifest, what the configurations beneath add |

Nothing is evaluated until the manifest the function returns has its
`value`, `outputs` or `children` forced.

A configuration is called by `finalizeChild` or `finalizeTop`:

- `finalizeChild { name; parent; } child` calls it with them, after
  checking that its pattern names exactly `name` and `parent`, and
  requires a manifest back, or, from a per-system configuration, its
  evaluations by system. It finalizes a plain function of
  `{ name, parent }` too. A per-system configuration with no system
  in force returns no evaluations (below), and `finalizeChild` gives
  `{ }` for it.
- `finalizeTop configuration` finalizes a top configuration.
  Its name is the name the composition declares on `mkLib`, absent
  when it declares none. Its parent is the lib manifest.

### Full and childless evaluations

A configuration that declares children is evaluated with them and,
separately, without them. Each evaluation has its manifest, and each
runs on the declaring lib rebuilt with that manifest as
`evalManifest`.

- The **full evaluation** includes the child configurations that the
  configuration declares. Its manifest is the one `mkConfiguration` returns, and it
  carries the other as `childlessManifest`.
- The **childless evaluation** (`childless = true`, no `children`)
  leaves them out. It is what the children are built against, so what
  a child uses of its parent does not depend on the children.

An integration finalizes each child against the childless manifest
(`finalizeChild { inherit name; parent = manifest.childlessManifest; }`),
so a child receives as `parent` the childless manifest of the
configuration that declares it. The childless evaluation runs only
when a child, or code that uses `childlessManifest`, forces its value, so
a configuration with no children is evaluated once.

Each of these manifests carries:

- `type`, `name` and `parent`;
- `ancestors`, the parent's `ancestors` with the parent appended;
- `nearest`, the parent's `nearest` with the parent under its
  integration, a lib excepted;
- `inputs`, the lib manifest, and on the full manifest the
  childless manifest and the children;
- from the parent: `dependencies`, `root`, `systems`, `projects`,
  `defaultEcosystemSrc`, `pkgSets` and the registries;
- `defaultPkgs`, where a configuration above recorded one (below).

### Per-system evaluation

An integration whose configurations are built for one system at a
time, such as NixOS, passes `perSystem = true`. Such a configuration
has one evaluation for each system it is evaluated for, and
finalizing it returns those evaluations by system. There are as many
as there are systems, also for a single system. Nothing is refused.

When no system is in force, calling the configuration evaluates
nothing and returns no evaluations,
`{ _type = "caisson-no-evaluations"; type = <integration>; }`, which
`isNoEvaluations` recognizes. It holds the integration as `type`, so
code that takes what a plain function of `{ name, parent }` returns
finds the integration there too. `finalizeChild` gives `{ }` for it, so the
configuration adds no outputs and no children to its parent.

In the tree the system sits above the name:

- Each evaluation is a manifest as described above, evaluated with
  and without its children, under the name it is declared by,
  carrying its system as `system`.
- Its parent is the system, a manifest of type `system` named by the
  system, inside the parent that declares the configuration.
- That parent's full manifest holds each system under
  `children.system`, with the evaluations declared at it by
  integration and then name. Configurations evaluated once stay under
  `children.<integration>`.
- An evaluation's parent is the system manifest without what is
  declared under it.

Which systems a per-system configuration is evaluated for depends on
where it is declared:

- Declared by the top configuration, or by a configuration evaluated once:
  the systems that the declaring configuration passes on, which start
  as the `systems` argument to `mkLib`.
- Nested in another per-system configuration: the system its parent
  is evaluated for, by default. A home-manager configuration nested in
  a NixOS configuration has, by default, one evaluation for each
  evaluation of the NixOS configuration, for the same system. Each of
  those NixOS evaluations holds that system as `systems` in its
  manifest.
- Nested in a configuration evaluated once that states its `system`:
  that system, by default. That configuration's manifest holds the
  system as `system` and as `systems`. The system it states has to
  be among the systems in force where it is declared, and another
  system is refused.
- A configuration changes what the configurations nested in it get
  by returning `forChildren.systems` (next section).

### `forChildren`

Through `forChildren`, an evaluation gives settings to its
descendants. `evaluate` may return `forChildren` beside `value`,
`outputs`, and `children`. It is taken from the childless evaluation
and recorded on the manifest as `forChildren`.

| Field | What it gives the descendants |
| --- | --- |
| `extraDefaultModuleImports` | by class, a list of selections, each a function of a lib returning modules, added to the default selection for that class, those from the top configuration first |
| `excludedDefaultModuleImports` | by class, a list of selections of the same shape, whose modules the integration removes from the default selection for that class. caisson-core hands them down and uses none of them |
| `extraDefaultTags`, `excludedDefaultTags` | by class, a list of records `{ tags; file; }`, whose tags the integration adds to and removes from the default tags for that class. caisson-core hands them down as it hands down the selections, and the manifest holds those in force as `defaultTags` and `excludedDefaultTags` |
| `defaultPkgs` | a package set selection for the descendants, in place of the selection the evaluation runs on. Null when it makes none |
| `systems` | the systems that the per-system configurations nested in it are evaluated for, until a configuration nested in it states another list. Null when it states none |

How they are inherited:

- The manifest for a configuration holds the module registry in force
  for it as `modules`, the selections added above it as `defaultModuleImports`,
  the exclusions given above it as `excludedDefaultModuleImports`,
  and the package set selection as `defaultPkgs`.
- Every level on the way down extends or replaces them in turn. So
  what a configuration gives is inherited by its children and by the
  configurations nested deeper, until a configuration between them
  replaces it.
- The level that gives them does not inherit them, and neither do the
  configurations beside it.
- An integration can also record a package set selection for a
  configuration (`record.defaultPkgs`). It applies to that
  configuration and is inherited the same way.
- `systems` has to come from the systems allowed where the giving
  configuration is declared, and a system outside them is refused. A
  machine that holds an image for another architecture states that
  architecture there, and a configuration evaluated once can return a
  list to narrow what its children are evaluated for.

### `forNearestChildren`

Through `forNearestChildren`, an evaluation gives settings to the
nearest configurations of a class beneath it. An integration passes
`class`, the module class its evaluations use, to `mkConfiguration`.
It is recorded on the manifest as `class`, null when the integration
passes none. `evaluate` may then also return `forNearestChildren`,
with the fields `extraDefaultModuleImports`,
`excludedDefaultModuleImports`, `extraDefaultTags`, and
`excludedDefaultTags`, shaped like those of `forChildren`. Each goes
to the same configurations as an addition, and connects in its
manifest field in the same way. It is taken from the childless
evaluation and recorded on the manifest as `forNearestChildren`.

An addition for class C goes to the nearest configurations of class C
beneath the evaluation:

- It passes through configurations of other classes, configurations
  with no class, and systems.
- At each configuration of class C it reaches, it is placed in
  `defaultModuleImports.C` after the selections that configuration
  inherits, with its `level`, its `file` and `nearest = true`. The
  additions that reach the same configuration are in tree order, those
  from the top configuration first.
- The configurations beneath that configuration do not inherit it. A
  configuration of class C passes on its additions for C, which
  connect at the next configurations of class C nested in that
  configuration.
- The entries on their way down are carried on each manifest as
  `nearestPending`, by field of `forNearestChildren` and then class.

A configuration adds a module this way when its direct children run
on what the configuration describes, such as a colmena node to deploy
or a disk layout for a machine. Take a configuration that describes a
machine and adds a module for the NixOS configuration that runs on
the machine. A NixOS configuration nested in that NixOS configuration
does not get the module.

### `forDirectChildren`

Through `forDirectChildren`, an evaluation gives settings to its
direct children. `evaluate` may also return `forDirectChildren`, with
the per-class fields `extraDefaultModuleImports`,
`excludedDefaultModuleImports`, `extraDefaultTags`, and
`excludedDefaultTags` of the same shape. Each goes to the same
configurations as an addition. It is taken from the childless
evaluation and recorded on the manifest as `forDirectChildren`.

- A direct child is the first configuration beneath the evaluation,
  on each path down, that is not structural. An integration passes
  `structural = true` to `mkConfiguration` for a configuration that
  groups the configurations nested in it, and the manifest records it
  as `structural`. A system is no level, and neither is a structural
  configuration.
- An addition for class C goes to the direct children of class C: a
  configuration declared directly beneath the evaluation, a
  configuration evaluated per system there, or a configuration
  declared in a structural configuration beneath it.
- It is placed in `defaultModuleImports.C` after the inherited
  selections and the nearest additions, with its `level`, its `file`,
  and `direct = true`. The additions that pass through structural
  configurations come first, those from further up first, then
  those a structural configuration gives itself.
- A structural configuration does not receive it. A direct child of
  another class does not receive it, and the configurations beneath a
  direct child do not inherit it.

### `unsafeCrossChildReferences`

Each of the three containers may also hold
`unsafeCrossChildReferences`, by class a boolean. A configuration of
class C that a setting for C applies to gets the full evaluation of
the level that set it, with its children, as `crossChildLevel` on its
full manifest. It gets the name path to that level as
`crossChildLevelPath`. Its childless manifest and every other
manifest of a configuration with a class hold null in both. A
configuration with no class has neither field. Each container applies
the setting to the same configurations as its additions.
`forChildren` applies it to every configuration of the class beneath
the level, `forNearestChildren` to the nearest ones, and
`forDirectChildren` to the direct children.

- The view ends at the level that set it: the configuration reaches
  the level's children of every integration and the configurations
  nested in those children,
  and nothing beside or above the level.
- When several settings reach a configuration, `forDirectChildren`
  beats `forNearestChildren`, which beats `forChildren`, and within one
  container the nearest parent that set it wins. A setting through
  `forNearestChildren` connects at the nearest configuration of its
  class whether or not it wins there.
- The childless evaluation exists so that a loop between a child and
  its parent cannot be written. A configuration that refers to the
  full evaluation of a level can close such a loop, which Nix reports as
  infinite recursion; the `unsafe` prefix says so.
- The configurations the setting applies to get the full evaluation
  beside the childless one: `parent`, `nearest`, `ancestors` and the
  other ancestor fields give the childless manifest, and
  `crossChildLevel` gives the full one.
- Only the configurations of the classes the setting names get it, and
  only in their full evaluation. The lib of the full evaluation of a
  level carries it in the closures of its `finalizeChild` and
  `deferChild`, which hand it to the configurations they finalize, and
  `mkConfiguration` takes it off the parent it records. The childless
  manifest of a configuration the setting applies to holds null as
  `crossChildLevel`. That manifest is the `parent` its children
  receive, the entry their `ancestors` and `nearest` hold, and the
  `evalManifest` of the childless evaluation's lib, which code finds
  through its value. So a configuration of a class the setting does
  not name finds the full evaluation neither on the manifest of an
  ancestor nor in the lib that its value carries. The lib of a
  childless evaluation carries none of what the full evaluation hands
  down.
- Among those configurations, only one that `mkConfiguration` or
  `mkDeferredConfiguration` returns gets the full evaluation, as
  `finalizeChild` and `deferChild` hand the levels only to such a
  configuration. A child declared as a plain function of
  `{ name, parent }` receives a parent without the levels. A
  configuration that the function builds and calls with that parent
  gets null as `crossChildLevel` and `crossChildLevelPath` on its
  full manifest as well, even when the setting names its class. The
  levels hold the full evaluations for every class the setting names.
  Handing them only to configurations keeps them out of code that is
  not a configuration.
- The childless evaluation of a configuration the setting applies to
  gets null as `lib.caisson-core.evalManifest.crossChildLevel`, so
  what its children use of its value through `parent` is built
  without the full evaluation.
- An integration that passes the evaluated value of a configuration
  to other configurations passes what that value holds. The value of
  a full evaluation holds the lib of that evaluation, whose
  `evalManifest` holds its `crossChildLevel`, so code that gets that
  value can get the full evaluation of the level too.
- An `evaluate` that names `crossChildFull` in its pattern receives
  the full manifest of the configuration it evaluates, in both views,
  where the configuration sets the option for some class, and null
  elsewhere. A childless evaluation gets its children that way.

### Deferred configurations

A deferred configuration is a function of `{ name, parent, args }`,
where a configuration is called with `{ name, parent }`. Its args
are values a deployment tool supplies after the flake is evaluated,
such as outputs from the resources it applies, and they reach the
configuration only through `args`.

`mkDeferredConfiguration { type; class ? null; record ? { }; configuration; }`
makes one. `type` and `class` are the integration and the module
class, known before any args are. `record` is plain data the entry
carries, such as how the entry is published. `configuration` is
refused unless it is a function of exactly `{ name, parent, args }`
returning a manifest.

A parent cannot call a deferred configuration, because it has no args
to give. It holds an entry under `children` instead, which
`deferChild { name; parent; } child` makes. The entry holds the
`record`, the name, type, class and parent, and the function
`finalize { args; argsSource; }`, which calls the configuration and
returns its manifest. Nothing in the entry is evaluated at flake time.
The parent's `history` and `inputs` leave the entry out.

Every manifest says which args its evaluation takes, in `argsNeeded`:
an attrset whose leaves are made by
`mkArg { cacheable ? false; type ? null; description ? null; }`, and
empty for a configuration that takes none. `cacheable` says whether a
tool may keep a value it found in a cache only its user can read.
`finalize` fills the args against `argsNeeded` in the manifest it
returns: a given arg is passed on unevaluated, and an arg the caller
did not give throws `caisson-deferred: needs <path>` when it is forced.
Tools read that text to learn which arg an evaluation is blocked on.
A leaf of `argsNeeded` that `mkArg` did not make fails, where the arg
there is forced, with an error that names its path and does not start
with `caisson-deferred: needs`.
Since the evaluation takes `argsNeeded` from the result it returns, the names
at each level of `argsNeeded` must not depend on the args beneath
that level.

The manifest `finalize` returns also carries `argsSource`, a function
from the path to an arg, a list of names, to a sentence saying where
its value came from. It never carries the values.

Every manifest also carries `discoverArgs`, a function of
`{ system }` returning a derivation whose program, built for and run
on `system`, prints the args it finds as JSON on its standard output;
or null, as it is for a configuration with no such program.

A parent that has args of its own, because it was finalized, gives
its deferred children their part of them by calling `finalize` on
their entries. It then holds the manifests `finalize` returns under
`children`, so a tool that walks the tree finds them as it finds any
other child.

### Telling names apart: `elide`

`caisson-core.elide paths` gives, for each of a set of things in a
tree, the segments needed to tell it apart from the others.

- A path is the list of `{ type, name }` segments from the top
  configuration down to the thing, ending in its name. A system is
  a segment of type `system`.
- The result has, for each path in order, the segments kept, as
  strings.

The rule keeps the last segment in every path, and beyond it only the
segments where paths that end in the same name fork. Among those
paths it drops the prefix they share, keeps the segment at which they
first differ, and does the same within each branch. A path that ends
at the fork has no segment there, so it keeps its last segment alone.

So a name that is alone stays bare, whatever sits above it, and names
that collide gain what tells them apart: `hostname1` evaluated for a
single system stays `hostname1`, and `hostname2` evaluated for
`x86_64-linux` and `aarch64-linux` keeps the system. A NixOS
configuration `laptop` and a NixOS configuration `installer` nested
in it each have a `toplevel` check. The paths to those checks have
segments named `[ "laptop" "toplevel" ]` and
`[ "laptop" "installer" "toplevel" ]`. They fork after `laptop`,
where the first path ends, so they keep `[ "toplevel" ]` and
`[ "installer" "toplevel" ]`.

A segment is kept as its name, or as `type/name` where the branches
at that fork hold the same name under several types. How the kept
segments are written out as a name, and a clash between equal paths,
are for whoever publishes them.

### Finding a manifest: `manifestOf`

Every manifest carries `_type = "caisson-manifest"`, and `manifestOf`
finds it in whatever a file returns:

- a manifest;
- an attribute set carrying `caisson.manifest`;
- an evaluated configuration carrying `config.caisson.manifest`;
- a library, or a package set through `pkgs.lib`, carrying the phase
  manifests, where the last manifest filled in is the manifest.

It returns null when the value carries none.

### The project of a file: `projectOfFile`

`projectOfFile manifest file` names the project whose source holds
`file`, among the sources that the lib manifest `manifest` records. It names a
project as the module keys and the `origin` of a history event name
it:

- a file under the directory of the `root` is in the project `name`,
  or in no named project where the manifest declares no `name`;
- a file under the `root` of the manifest of a project that
  `projects` lists, or under its `outPath`, is in the project of the
  name that manifest declares, or of the name the project is listed
  under where it declares none, and so is a file of a project that a
  listed project lists, at any depth;
- a file under the `outPath` of a dependency is in the project of the
  name of the dependency.

The longest directory that holds the file decides. The directory of
the root is its `path`, and its `outPath` where the `path` is null. The
function returns null for a file that no source holds. Bound to a
manifest, it lists the sources once, so a caller binds
`projectOfFile manifest` once for every file.

### Name paths: `namePathOf`

`namePathOf` gives the name path to a manifest. That path is the
`{ type; name; }` of every manifest beneath the top configuration down
to it, which is its address under `children` in the manifest for the
top configuration. The top configuration is the first manifest in the
chain that is a configuration, neither a lib nor a system. It and what
is above it have the empty path. The `history` events name their
manifest by this path.

Higher layers can project the `libOverlays` and `modules` flake
outputs from the manifest, and the `projects` argument consumes those
projections one level down when the project carries no manifest,
which is how dictionaries populate across flakes. The manifest carries
no checks here: producers validate their manifests, and consuming
integrations type-check on the export side.

## Dependencies and the root

A tree is built from its dependencies. `mkLib` takes them as
`dependencies`, an attribute set by name, and takes `root`, which
identifies the tree being built. caisson-core reads no pin files: how
a flake's inputs, a `flake.lock` or another pin system's files become
`dependencies` and `root` is for a reader written on top of it (the
caisson framework has pin readers for flakes, flake-compat and npins,
and root readers for flakes and git working trees).

- A dependency is an attribute set with an `outPath`, as its pin
  system hands it over, optionally with `pin`, the record of how it is
  pinned. A dependency can also be a path, or a string that names a
  store path, which carries no `pin`, so no pin system moves it.
- `root` is `{ outPath; path; dirty; rev; … }`, or null for a
  library that no project tree is built from, such as one composed
  inside a test or a check. `outPath` and the
  source-info fields identify the tree. `outPath` is required, and
  `mkLib` refuses a root whose `outPath` is null where it uses the
  out path. `path` is where the tree is,
  as a path value such as `./.` at the call site, or null where the
  root names none. A reader that fetches the tree from a git working
  tree gives the directory in the working tree as `path` and the
  fetched copy as `outPath`.
- When `pin.dir` names the directory that holds the pin files and
  that directory lies inside `root.path` or `root.outPath`, the
  manifest records the pin files relative to the root. `root.path`
  is tried first. `root.outPath` is used only for a `pin.dir` outside
  `root.path`, since inside a flake's `outputs` `self.outPath`
  cannot be forced while the outputs are being computed.
- `conventions` takes `root.path` and gives the registrations under
  it (see
  [Registering from directories](#registering-from-directories)).

`upgrades` names the default updater for a dependency: the program
on the workstation that moves it to a newer revision, which a tool
such as `topside dependency upgrade` runs. It is plain data, an attribute set by
dependency name whose entries hold an updater name and its arguments:

```nix
upgrades = {
  caisson.updater = "release";
  colmena = { updater = "tag"; args.pattern = "^v[0-9]+\\.[0-9]+\\.[0-9]+$"; };
};
```

The manifest records it on each dependency with a `pin`, at
`dependencies.<name>.upgrade`:

```nix
dependencies.colmena.upgrade = {
  updater = "tag";
  args = { pattern = "^v[0-9]+\\.[0-9]+\\.[0-9]+$"; };
  position = { project = "my-project"; file = "flake.nix"; line = 42; };
};
```

- `args` is `{ }` where the entry leaves it out.
- `position` is the file and line number where the `mkLib` call
  writes the entry, or where it writes the `upgrades` attribute when
  the entry has no position. A file inside a source in the Nix store
  is written relative to that source. `project` is the project whose
  source holds the file (`projectOfFile`), null where no source the
  manifest records holds it.
- A dependency with a `pin` that `upgrades` does not name carries
  `{ updater = "native"; args = { }; position = null; }`: it moves by
  the pin system's updater (`nix flake update <name>`,
  `npins update <name>`).
- A dependency without a `pin` (a bare path or string, or an
  attribute set with no `pin`) has no pin system to move it and
  carries no `upgrade`.
- The updater name is a string and not a registry key, since the
  updater is a program on the workstation and not part of the
  composition. An argument is a string without a store path in it, a
  number or a boolean. A function, a path, a derivation or a list
  could carry code for the workstation to run, and `mkLib` refuses it,
  as it refuses an entry with fields other than `updater` and `args`,
  an entry that names no dependency in `dependencies` (naming the
  dependencies there are), an entry for a dependency without a
  `pin`, and an entry for a dependency whose `pin.follows` is set, an
  input declared as a `follows`, which has no lock entry to move
  (naming the input it follows).
- The refusal of an entry for a `follows` input is raised where a
  field of the dependency's `upgrade` is forced. The names of `upgrade`
  are fixed. A flake reader reads `pin.follows`
  from the lock in `self`, which the outputs of a flake cannot read
  while they are being computed, so `mkLib` does not force it when it
  checks `upgrades`. The other refusals are raised as soon as the
  library is used.

## Tests

The test suite is hermetic pure evaluation:

```sh
nix eval -f tests summary
```

## Status

Pre-release. The contract described above is intended to freeze;
until the first release it may still change. The
[caisson framework](https://github.com/nix-caisson/caisson) builds
on this repository, and its pinned-world check tests the family
against pinned upstreams.

## License

MIT. See [LICENSE](LICENSE).

Despite the org name, caisson-core is an independent project, not
affiliated with or endorsed by the NixOS Foundation. Nix and NixOS
are trademarks of the NixOS Foundation.
