# SPDX-License-Identifier: MIT
#
# The library lifecycle: building a composed library from registered
# overlays and modules over the empty seed, with the `caisson-core`
# namespace (machinery, registries, manifest) composed into the result
# from caisson-core's entries. mkLib is the entry point.
#
# Contracts, shared with `compose`:
#
#   - Nothing is composed over: every function a library holds
#     arrives as an entry. caisson-core ships no entry for any
#     ecosystem; an entry that loads a library from a source reads the
#     source the composition supplies from `prev` (`ecosystemSrc`).
#   - The `caisson-core` namespace is contributed by caisson-core's
#     entries and nothing else.  The manifest (the capture of what
#     mkLib consumed) enters through composition as a synthetic final
#     overlay, the same channel as everything else.
#
# This overlay takes the bootstrap closure of caisson-core's
# entries: the dependencies of this composition, `compose` and
# `coreEntries`, the function that makes these entries for a
# composition. It uses builtins only, on purpose.
{
  dependencies,
  compose,
  coreEntries,
  # The default source per ecosystem that the composition these
  # entries are made for declares.
  defaultEcosystemSrc ? { },
  ...
}:
let

  # The source a composition supplies for an ecosystem, by exact name:
  # the default it declares, else the source it pins under that name,
  # else null. It is fixed by the arguments of the mkLib call these
  # entries are made for and reads nothing from the composed library,
  # so an overlay composed after caisson-core may read it from `prev`
  # to decide what it adds. An entry a project contributes therefore
  # gets the source of the composition that composes it, and not the
  # source of the project that wrote it.
  ecosystemSrc =
    name:
    builtins.import ../resolve/resolve.nix {
      inherit name;
      defaults = defaultEcosystemSrc;
      inherit dependencies;
    };

  # Overlay registries. A library and a package set are built the same
  # way: keyed overlays over an empty set, held in a registry that
  # merges what consumed projects contribute with what the tree
  # registers, from which a selection is applied. `rekeyEntry` and
  # `linkRegistry` below, with the walk of `compose`, are that
  # behavior, shared by the lib overlay registry and the package
  # overlay registry, so a rule for one is the rule for the other:
  #
  #   - An entry is `{ imports ? [ ]; overlay; }` under a name, and its
  #     key is its name in the registry of the tree that composes it.
  #   - A project's entries join as `<project>/<name>`, and the keys
  #     their imports carry are renamed with them, so an entry that
  #     imports its neighbour still meets the neighbour here.
  #   - An import is a name or an entry. A name is looked up in the
  #     registry of the tree that registers the importer. An entry
  #     under a key the registry holds is read from the registry, so
  #     registering under a name replaces that entry for everything
  #     that imports it.
  #   - A selection applies each entry after the entries it imports
  #     and each key once: where the key first occurs, with the value
  #     of its last occurrence. Two entries built from different
  #     files under one key are refused.

  # Key an entry and its imports for a registry. `keyOf` maps the key
  # an entry carried, or the name an import states, to the key or name
  # it has here. An import that is an entry without a key gets a key
  # derived from its importer and its position, so it keeps that
  # position without claiming a name; the derived key holds no `/`,
  # so it is renamed with its importer when the entry is consumed.
  rekeyEntry =
    keyOf: key: entry:
    entry
    // {
      inherit key;
      imports = builtins.genList (
        i:
        let
          raw = builtins.elemAt (entry.imports or [ ]) i;
          carried = raw.key or null;
        in
        if builtins.isString raw then
          keyOf raw
        else
          rekeyEntry keyOf (if carried == null then "${key}#import-${builtins.toString i}" else keyOf carried) raw
      ) (builtins.length (entry.imports or [ ]));
    };

  # The key an entry of the project `projectName` has in a tree that
  # consumes the project. A key without a `/` is one of the names of
  # the project and takes the project as prefix; a key with a `/`
  # names an entry the project itself took from another project and
  # keeps it, so two projects importing the same entry of a third
  # import one entry.
  projectKey =
    projectName: key: if builtins.match ".*/.*" key != null then key else "${projectName}/${key}";

  # Why `projectName` cannot name a project, one sentence for each
  # reason, and none when it can. A project name is a part of the keys
  # of the project's entries, and those keys are split at `@` and `/`.
  # `mkLib` refuses a `name`, and a project `projects` returns, whose
  # name has any of these.
  projectNameProblems =
    projectName:
    let
      holds = character: builtins.length (builtins.split character projectName) > 1;
    in
    (
      if projectName == "" then
        [
          "It is empty. A module of the registry is keyed `modules.<class>.<name>@<project>`, and an empty project in that key is read as no project."
        ]
      else
        [ ]
    )
    ++ (
      if holds "@" then
        [
          "It holds `@`. A module of the registry is keyed `modules.<class>.<name>@<project>`, and the project is read as what follows the last `@`."
        ]
      else
        [ ]
    )
    ++ (
      if holds "/" then
        [
          "It holds `/`. An entry of a consumed project is named `<project>/<name>`, and a name that holds `/` is read as the name of an entry the project took from another project."
        ]
      else
        [ ]
    );

  # Link a registry: `keyed` holds the entries under their names here,
  # each already keyed with `rekeyEntry`. Every import becomes the
  # entry it stands for: a name, or an entry under a registered key,
  # becomes the registered entry; any other entry stays, with its own
  # imports linked. `what` names the kind of overlay in the error for
  # a name nothing registers.
  linkRegistry =
    what: keyed:
    let
      registry = builtins.mapAttrs (_name: link) keyed;
      link =
        entry:
        entry
        // {
          imports = builtins.map (linkImport entry) (entry.imports or [ ]);
        };
      linkImport =
        importer: imported:
        if builtins.isString imported then
          registry.${imported} or (builtins.throw ''
            caisson-core: the ${what} `${importer.key}` imports `${imported}`, and this
            composition registers no ${what} under that name. It registers:
            ${builtins.concatStringsSep ", " (builtins.attrNames registry)}.
            An entry of a consumed project is named `<project>/<name>`.
          '')
        else if registry ? ${imported.key} then
          registry.${imported.key}
        else
          link imported;
    in
    registry;

  # A selection of either kind is walked by `compose`, the primitive
  # in lib/default.nix: each entry after the entries it imports, a key
  # at the position of its first occurrence with the value of its
  # last, and two occurrences built from different files refused.
  # `mkLib` applies the result as the library; `pkgOverlaysFor` reads
  # the order and the entries from the same walk and applies nothing.

  # Compose registered overlays into a library. The seed is the empty
  # attribute set: nothing is composed over, and everything a library
  # holds arrives as an entry. A keyed overlay keeps its key, so
  # `compose` deduplicates it and a same-key overlay registered later
  # replaces it; a keyless overlay joins the tail in list order.
  # Keyless imports are flattened in front of their importer; keyed
  # imports stay imports, which `compose` walks.
  #
  # `registry` is the linked lib overlay registry of the composing
  # tree (see `linkRegistry`). The entries of a selection usually come
  # from it and are linked already. A selection may also hold an entry
  # written in place; what it imports is treated as an import of a
  # registered entry is: a name, or an entry under a registered key,
  # is read from the registry, and an entry without a key gets one
  # derived from its importer. Two entries built from different files
  # under one key are refused here, before anything is composed.
  composeRegistered =
    {
      registry ? { },
    }:
    let
      isKeyed = overlay: (overlay.key or null) != null;
      # Resolves an element of a selection or of an import list to
      # the entry it stands for. `naming` says where a name was
      # given. The message for a name that nothing registers begins
      # with it.
      resolved =
        naming: raw:
        if builtins.isString raw then
          registry.${raw} or (builtins.throw (
            if registry == { } then
              ''
                caisson-core: ${naming} `${raw}`, and this composition has no registry, so
                a name stands for no entry. Give the entry, such as `mkLibOverlay` returns.
              ''
            else
              ''
                caisson-core: ${naming} `${raw}`, and this composition registers no lib overlay
                under that name. It registers: ${builtins.concatStringsSep ", " (builtins.attrNames registry)}.
              ''
          ))
        else if !(builtins.isAttrs raw && raw ? overlay) then
          builtins.throw ''
            Library overlays are `{ imports, overlay }` attrsets (build them
            with mkLibOverlay, or use another flake's exported overlays), but
            composition encountered a ${builtins.typeOf raw}.
          ''
        else if isKeyed raw && registry ? ${raw.key} then
          registry.${raw.key}
        else
          raw;
      # A keyed overlay's imports stay imports, which `compose` walks
      # before the importer; a keyless import among them gets a stable
      # key derived from the importer key, so it keeps that position
      # rather than falling into the keyless tail.
      keyedImports =
        key: imports:
        builtins.genList (
          i:
          let
            entry = resolved "the lib overlay `${key}` imports" (builtins.elemAt imports i);
            entryKey = if isKeyed entry then entry.key else "${key}#import-${builtins.toString i}";
          in
          entry
          // {
            key = entryKey;
            imports = keyedImports entryKey (entry.imports or [ ]);
          }
        ) (builtins.length imports);
      flattenOverlay =
        raw:
        let
          overlay = resolved "the selection names" raw;
          imports = builtins.map (resolved "a selected lib overlay imports") (overlay.imports or [ ]);
        in
        if isKeyed overlay then
          # `intersectAttrs` keeps the overlay value itself, so `compose`
          # finds this entry the same as the entry an import reaches
          # under its key, and does not walk it again.
          [
            (
              builtins.intersectAttrs {
                key = null;
                overlay = null;
              } overlay
              // {
                origin = overlay.origin or null;
                imports = keyedImports overlay.key (overlay.imports or [ ]);
              }
            )
          ]
        else
          let
            keyless = builtins.filter (i: !(isKeyed i)) imports;
            keyed = builtins.filter isKeyed imports;
          in
          (builtins.concatMap flattenOverlay keyless)
          ++ [
            {
              key = null;
              imports = builtins.map (
                entry:
                entry
                // {
                  imports = keyedImports entry.key (entry.imports or [ ]);
                }
              ) keyed;
              overlay = overlay.overlay;
            }
          ];
    in
    # The whole `compose` result: the lib, and `meta` with the keyed
    # order, which is computed from keys and imports alone, so reading
    # it applies no overlay.
    overlays: compose { entries = builtins.concatMap flattenOverlay overlays; };

  mkExtendedLib = overlays: (composeRegistered { } overlays).lib;

  # Apply `function`, the function a registered file or value is, to
  # `closure`, the closure attrset of its kind. A function whose first
  # argument requires an attribute the closure attrset does not hold
  # is refused with a message that names the attributes, the file in
  # `provenance`, and the closure attrset in `pattern`. Nix reports
  # the missing argument of a call by itself, but `nix eval` and
  # `nix build` report a flake output that fails this way as an
  # attribute the flake does not provide, without the message. A module
  # written without the closure layer (`{ config, lib, ... }: { … }`)
  # fails this way.
  applyToClosure =
    {
      # "module", "lib overlay" or "package overlay".
      kind,
      # The closure attrset as a pattern, for the message.
      pattern,
      # The first line of the message, naming the file, or "".
      provenance,
      # What the function returns after the closure attrset, for the
      # message.
      returns,
      closure,
    }:
    function:
    let
      args = builtins.functionArgs function;
      # The attributes the first argument requires: those it names
      # without a default.
      missing = builtins.filter (name: !args.${name} && !(closure ? ${name})) (builtins.attrNames args);
      count = builtins.length missing;
      quoted = builtins.map (name: "`${name}`") missing;
      listed =
        if count == 1 then
          builtins.head quoted
        else
          builtins.concatStringsSep ", " (builtins.genList (i: builtins.elemAt quoted i) (count - 1))
          + " and "
          + builtins.elemAt quoted (count - 1);
    in
    if missing == [ ] then
      function closure
    else
      builtins.throw ''
        ${provenance}A ${kind} is a function of the closure attrset
        (`${pattern}`) that returns ${returns}. The first argument of this
        ${kind} requires ${listed}, which the closure attrset does not hold.${
          if kind == "module" then
            "\nA module that takes ${listed} is the function the closure attrset returns:\n`{ closure-lib, ... }: { config, lib, ... }: { … }`."
          else
            ""
        }
      '';

  # Build a composition-bound mkLibOverlay: everything passed to it
  # takes the closure attrset,
  # `{ closure-lib, mkLibOverlay, mkModule, ... }:`, as its
  # first arg list, and returns an `{ imports ? [ ], overlay }`
  # attrset.  Already-built overlays (e.g. another flake's exported
  # libOverlays) are registered directly rather than wrapped.
  mkLibOverlayFor =
    {
      # Extra attrs merged into the closure applied to overlay files;
      # the composed fixpoint (closure-lib, so an overlay's functions
      # reach the registry of the composition that registered them)
      # and the mkModule of the composition arrive through here, closed
      # over the flake of the overlay. Bound lazily: an overlay
      # reads them inside `overlay = final: prev:` or inside a
      # function it defines, never while it is being registered.
      extraOverlayClosure ? { },
    }:
    let
      mkLibOverlay =
        freeformOverlay:
        (
          let
            requiresImport = (builtins.isPath freeformOverlay) || (builtins.isString freeformOverlay);
            provenance =
              if requiresImport then
                "In lib overlay imported from `${builtins.toString freeformOverlay}`.\n"
              else
                "";
            reified = if requiresImport then builtins.import freeformOverlay else freeformOverlay;
            applied =
              if builtins.isFunction reified then
                applyToClosure {
                  kind = "lib overlay";
                  pattern = "{ closure-lib, mkLibOverlay, mkModule, ... }";
                  inherit provenance;
                  returns = "an `{ imports ? [ ], overlay }` attrset";
                  closure = { inherit mkLibOverlay; } // extraOverlayClosure;
                } reified
              else
                builtins.throw ''
                  ${provenance}mkLibOverlay expects a function taking the closure attrset
                  (`{ closure-lib, mkLibOverlay, mkModule, ... }:`) as its first arg
                  list, but got a ${builtins.typeOf reified}. Register already-built overlays
                  directly instead of wrapping them in mkLibOverlay.
                '';
          in
          if (builtins.isAttrs applied) && (builtins.hasAttr "overlay" applied) then
            {
              imports = applied.imports or [ ];
              overlay = applied.overlay;
            }
            # The file the entry was built from, recorded as its origin
            # in the manifest's history; an entry built from a function
            # has none.
            // (if requiresImport then { origin = builtins.toString freeformOverlay; } else { })
          else
            builtins.throw ''
              ${provenance}After the closure arg list, a lib overlay is an
              `{ imports ? [ ], overlay }` attrset: put the `final: prev:` function
              under `overlay`, and any overlays it depends on under `imports`. Got
              a ${builtins.typeOf applied} instead.
            ''
        );
    in
    mkLibOverlay;

  # Build a composition-bound mkPkgOverlay, the package overlay
  # constructor: everything passed to it takes the closure attrset
  # `{ closure-lib, mkPkgOverlay, ... }:` as its first
  # arg list and returns `{ imports ? [ ], overlay }`, the lib overlay
  # entry's shape, with `overlay = final: prev: ...` an overlay of a
  # package set.
  # An entry built from a file records the file as its `origin`, the
  # identity the selection compares when a key is reached twice; an
  # entry built from a function has none. An entry imports a sibling
  # by reading it from the registry of the composition that registered
  # it, `closure-lib.caisson-core.libManifest.pkgOverlays.<name>`,
  # where it already carries its key. Already-built entries (another
  # flake's exported pkgOverlays) arrive through `projects`.
  mkPkgOverlayFor =
    {
      # The composed fixpoint, bound lazily.
      finalLib,
    }:
    let
      mkPkgOverlay =
        freeformOverlay:
        let
          requiresImport = (builtins.isPath freeformOverlay) || (builtins.isString freeformOverlay);
          provenance =
            if requiresImport then
              "In package overlay imported from `${builtins.toString freeformOverlay}`.\n"
            else
              "";
          reified = if requiresImport then builtins.import freeformOverlay else freeformOverlay;
          applied =
            if builtins.isFunction reified then
              applyToClosure {
                kind = "package overlay";
                pattern = "{ closure-lib, mkPkgOverlay, ... }";
                inherit provenance;
                returns = "an `{ imports ? [ ], overlay }` attrset";
                closure = {
                  closure-lib = finalLib;
                  inherit mkPkgOverlay;
                };
              } reified
            else
              builtins.throw ''
                ${provenance}mkPkgOverlay expects a function taking the closure attrset
                (`{ closure-lib, mkPkgOverlay, ... }:`) as its first arg
                list, but got a ${builtins.typeOf reified}. Register already-built package
                overlays through `projects` instead of wrapping them in mkPkgOverlay.
              '';
        in
        if
          (builtins.isAttrs applied)
          && (builtins.hasAttr "overlay" applied)
          && builtins.isFunction applied.overlay
        then
          {
            imports = applied.imports or [ ];
            overlay = applied.overlay;
            origin = if requiresImport then builtins.toString freeformOverlay else null;
          }
        else
          builtins.throw ''
            ${provenance}After the closure arg list, a package overlay is an
            `{ imports ? [ ], overlay }` attrset: put the package set overlay
            (`final: prev:`) under `overlay`, and the package overlays it depends
            on under `imports`. Got a ${builtins.typeOf applied} instead.
          '';
    in
    mkPkgOverlay;

  # The package overlays a selection applies, in order, as the list of
  # overlays to hand a package set: the selection walked by `compose`,
  # the walk a lib overlay selection takes, read from its `meta` so
  # that nothing is applied. The entries come from the registry, where
  # they are keyed and linked.
  pkgOverlaysFor =
    selection:
    let
      check =
        e:
        if !builtins.isAttrs e || !builtins.isFunction (e.overlay or null) then
          builtins.throw "caisson-core.pkgOverlaysFor: a package overlay is an `{ key, imports ? [ ], overlay }` attrset whose `overlay` is a function (final: prev: { ... }); select entries from a registry (`libManifest.pkgOverlays`)"
        else if !builtins.isString (e.key or null) then
          builtins.throw "caisson-core.pkgOverlaysFor: a selected package overlay has no key; select entries from a registry (`libManifest.pkgOverlays`), where every entry carries its registry name"
        else
          e
          // {
            imports = builtins.map check (e.imports or [ ]);
          };
    in
    if !builtins.isList selection then
      builtins.throw "caisson-core.pkgOverlaysFor expects a list of package overlay entries (e.g. `[ registry.default ]`), but got a ${builtins.typeOf selection}."
    else
      let
        walked = (compose { entries = builtins.map check selection; }).meta;
      in
      builtins.map (key: walked.winners.${key}.overlay) walked.order;

  # Apply `f` to the module that `module` holds. A module given as a
  # path is imported, and the result is wrapped as
  # `{ _file = <path>; imports = [ <result> ]; }`. A wrapper is an
  # attribute set with `_file` and an `imports` list of one entry, as
  # the module system and `mkModule` write them: `f` applies to that
  # entry, and every other attribute of the wrapper, such as `key`,
  # `options` or `config`, is kept as it is.
  moduleMap =
    f: module:
    (
      let
        requiresImport = (builtins.isPath module) || (builtins.isString module);
        reifiedModule = (if requiresImport then builtins.import module else module);
        applied = (
          if
            (
              (builtins.isAttrs reifiedModule)
              && (builtins.hasAttr "_file" reifiedModule)
              && (builtins.hasAttr "imports" reifiedModule)
              && (builtins.isList reifiedModule.imports)
              && ((builtins.length reifiedModule.imports) == 1)
            )
          then
            reifiedModule
            // {
              imports = builtins.map (m: moduleMap f m) reifiedModule.imports;
            }
          else
            f reifiedModule
        );
      in
      (
        if requiresImport then
          {
            _file = module;
            imports = [ applied ];
          }
        else
          applied
      )
    );

  importApply = module: staticArgs: moduleMap (m: m staticArgs) module;

  # Find the manifest in whatever a file returns: a manifest itself,
  # an attrset carrying `caisson.manifest`, an evaluated configuration
  # carrying `config.caisson.manifest`, or a lib (or a package set,
  # through `pkgs.lib`) carrying the phase manifests, where the last
  # manifest filled in is the manifest.  Null when the value carries none.
  manifestOf =
    value:
    let
      isManifest = v: builtins.isAttrs v && (v._type or null) == "caisson-manifest";
      # The last filled in of a composed lib's phase manifests, or null.
      lastFilled =
        composed:
        let
          phases = composed.caisson-core;
        in
        if phases.evalManifest or null != null then
          phases.evalManifest
        else if phases.pkgsManifest or null != null then
          phases.pkgsManifest
        else
          phases.libManifest or null;
      candidates = [
        value
        (value.caisson.manifest or null)
        (value.config.caisson.manifest or null)
        (if builtins.isAttrs value && value ? caisson-core then lastFilled value else null)
        (if builtins.isAttrs value && value ? lib.caisson-core then lastFilled value.lib else null)
      ];
      found = builtins.filter isManifest candidates;
    in
    if found == [ ] then null else builtins.head found;

  # The registry keys that name the entry `name` in the composition
  # the lib manifest `manifest` records: `<project>/<name>` for each
  # project the manifest lists in `projects`, in the order of their
  # names, then `name`, the entry the composition registers. A key
  # with more than one `/` is not among them, such as
  # `<project>/<other>/<name>` for an entry that a listed project
  # re-exports from a project it lists. By this rule the entries named
  # `core` and `default` carry meaning in every registry: the lib
  # overlays here, and the modules and package overlays of the layer
  # that evaluates modules and builds package sets.
  namedKeys =
    manifest: name:
    builtins.map (project: "${project}/${name}") (builtins.attrNames (manifest.projects or { }))
    ++ [ name ];

  # The project whose source holds `file`, as the lib manifest
  # `manifest` knows the sources, or null where none holds it. The
  # project is named as the module keys and the history name it:
  #
  # - the tree of the manifest, under the directory of its `root`, is
  #   the project `name`, null where the manifest declares no name;
  # - a project the manifest lists in `projects`, under the `root` of
  #   its manifest or its `outPath`, is the name its manifest declares,
  #   or the name it is listed under where it declares none, and so is
  #   each project a listed project lists, at any depth;
  # - a dependency of the manifest, under its `outPath`, is the name of
  #   the dependency.
  #
  # The source with the longest directory that holds the file names
  # it, and of two with the same directory the first in that order. The
  # directory of the root is its `path`, and its `outPath` where the
  # `path` is null. Inside a flake's `outputs`, the `outPath` of a root
  # comes from `self`, which needs the names of the outputs. Bound to a
  # manifest, the function lists the sources once for every file it is
  # given.
  projectOfFile =
    manifest:
    let
      directoryOf =
        value:
        if value == null then
          null
        else if builtins.isAttrs value then
          if (value.outPath or null) == null then null else builtins.toString value.outPath
        else
          builtins.toString value;
      root = manifest.root or null;
      local =
        if root == null then
          [ ]
        else
          [
            {
              project = manifest.name or null;
              directory =
                if (root.path or null) != null then builtins.toString root.path else builtins.toString root.outPath;
            }
          ];
      listedIn =
        projects:
        builtins.concatMap (
          listedAs:
          let
            project = projects.${listedAs};
            listed = manifestOf project;
            listedRoot = if listed == null then null else listed.root or null;
            name = if listed != null && listed ? name then listed.name else listedAs;
            directories = [
              (
                if listedRoot == null || (listedRoot.path or null) == null then
                  null
                else
                  builtins.toString listedRoot.path
              )
              (directoryOf listedRoot)
              (if builtins.isAttrs project then directoryOf project else null)
            ];
          in
          builtins.map (directory: {
            project = name;
            inherit directory;
          }) directories
          ++ (if listed == null then [ ] else listedIn (listed.projects or { }))
        ) (builtins.attrNames projects);
      dependencies = manifest.dependencies or { };
      sources = builtins.filter (source: source.directory != null) (
        local
        ++ listedIn (manifest.projects or { })
        ++ builtins.map (name: {
          project = name;
          directory = directoryOf dependencies.${name};
        }) (builtins.attrNames dependencies)
      );
    in
    file:
    let
      string = builtins.toString file;
      holds =
        directory:
        string == directory
        || builtins.substring 0 (builtins.stringLength directory + 1) string == directory + "/";
      best = builtins.foldl' (
        found: source:
        if
          holds source.directory
          && (found == null || builtins.stringLength source.directory > builtins.stringLength found.directory)
        then
          source
        else
          found
      ) null sources;
    in
    if best == null then null else best.project;

  # Whether a value can be called: a function, or an attribute set
  # with `__functor`.
  isCallable = value: builtins.isFunction value || (builtins.isAttrs value && value ? __functor);

  # The arguments a callable value names, as `builtins.functionArgs`
  # gives them for a function (`functions.functionArgs`).
  callableArgs =
    value:
    if builtins.isAttrs value then
      value.__functionArgs or (callableArgs (value.__functor value))
    else
      builtins.functionArgs value;

  # Finalize a child configuration. What an integration's
  # `mkConfiguration` returns is an attribute set holding the
  # integration as `type`, callable through `__functor` as a function
  # `{ name, parent }: <manifest>`, since a configuration learns its
  # name and its parent from where it is declared; the parent calls
  # it with the name the child is declared under and its childless
  # manifest. A plain function of `{ name, parent }` is finalized
  # too. The pattern must name exactly `name` and `parent`, so
  # anything else declared where a configuration belongs is refused
  # there. `what` names the declaration in the messages. The result
  # must be a manifest, or, for a configuration evaluated at a
  # system, its evaluations: an attribute set of manifests by system.
  # Where no system is in force such a configuration returns no
  # evaluations (`isNoEvaluations`), and the result is `{ }`.
  #
  # `crossChildLevels` is what the evaluation that finalizes the child
  # gives the configurations nested in it of the classes it names in
  # `unsafeCrossChildReferences` (`crossChildLevelsBeneath`). The lib
  # of a full evaluation carries a `finalizeChild` bound to it
  # (`withEvaluation`), and the exported `finalizeChild` is bound to
  # none. A configuration made by `mkConfiguration` receives it with
  # its parent, which strips it (`configurationFor`), so no manifest
  # holds it.
  finalizeChildWith =
    crossChildLevels:
    {
      name,
      parent,
      what ? "`${name}`",
    }:
    child:
    let
      expected = {
        name = false;
        parent = false;
      };
    in
    if !(isCallable child && callableArgs child == expected) then
      builtins.throw ''
        ${what} is declared with ${
          if isCallable child then
            "a function that does not take exactly `{ name, parent }`"
          else
            "a ${builtins.typeOf child}"
        }, where a configuration is expected: a function of
        `{ name, parent }` returning a manifest, as an integration's
        `mkConfiguration` builds it.
      ''
    else
      let
        result = child {
          inherit name;
          parent =
            if child ? ${configurationMarker} then withCrossChildLevels crossChildLevels parent else parent;
        };
      in
      if isManifest result || isEvaluations result then
        result
      else if isNoEvaluations result then
        { }
      else
        builtins.throw "The configuration ${what} did not return a manifest, or manifests by system.";

  finalizeChild = finalizeChildWith noCrossChildLevels;

  # What an evaluation gives the configurations nested in it through
  # `unsafeCrossChildReferences`, where it gives nothing.
  noCrossChildLevels = {
    from = { };
    nearest = { };
    direct = { };
  };

  # The attribute that carries `crossChildLevels` beside a parent on
  # the way into `configurationFor`, which removes it.
  crossChildLevelsKey = "_crossChildLevels";

  # The attribute that marks a configuration `mkConfiguration` made,
  # which `finalizeChild` hands `crossChildLevels`. `deferChild` hands
  # them to every deferred configuration, which is marked by its
  # `_type`.
  configurationMarker = "_caissonConfiguration";

  # `parent` carrying `crossChildLevels` into a configuration. Nothing
  # of `crossChildLevels` is read here, so finalizing a child does not
  # evaluate its parent.
  withCrossChildLevels =
    crossChildLevels: parent: parent // { ${crossChildLevelsKey} = crossChildLevels; };

  isManifest = value: builtins.isAttrs value && (value._type or null) == "caisson-manifest";

  # What a per-system configuration returns where no system is in
  # force: no evaluation, with the integration as `type`
  # (`mkConfiguration`).
  isNoEvaluations =
    value: builtins.isAttrs value && (value._type or null) == "caisson-no-evaluations";

  # A deferred configuration: a configuration whose evaluation waits
  # for args, values supplied after the flake is evaluated, such as
  # the outputs of the resources a deployment tool applies.
  # `configuration` is a function of exactly `{ name, parent, args }`
  # returning a manifest, as a configuration is a function of exactly
  # `{ name, parent }`, so neither can be finalized as the other.
  # `type` and `class` are known before any args are, so the parent
  # records them, and the additions for the nearest children of the
  # class connect at the deferred configuration. `record` is plain data
  # the entry carries beside them, as `record` of `mkConfiguration` is
  # data a manifest carries, such as how the entry is published.
  #
  # The manifest the configuration returns says which args it takes
  # and how to find them, in `argsNeeded` and `discoverArgs`, as every
  # manifest does (`mkConfiguration`).
  mkDeferredConfiguration =
    {
      type,
      class ? null,
      record ? { },
      configuration,
    }:
    if
      !(
        isCallable configuration
        && callableArgs configuration == {
          name = false;
          parent = false;
          args = false;
        }
      )
    then
      builtins.throw ''
        caisson-core.mkDeferredConfiguration: the `${type}` deferred configuration's
        `configuration` must be a function of exactly `{ name, parent, args }`
        returning a manifest.
      ''
    else
      {
        _type = "caisson-deferred-configuration";
        inherit
          type
          class
          record
          configuration
          ;
      };

  isDeferredConfiguration =
    value: builtins.isAttrs value && (value._type or null) == "caisson-deferred-configuration";

  # The entry a parent holds under `children` for a deferred child, in
  # place of a manifest: the `record` of the deferred configuration,
  # and its name, type and class, the parent it is finalized against
  # (the childless manifest of the parent), and `finalize`. Nothing in
  # it is evaluated at flake time.
  #
  # `finalize { args, argsSource }` calls the deferred configuration
  # with the name, the parent and the args, and returns its manifest
  # with `argsSource` added. `argsSource` is a function from the path
  # of an arg, a list of names, to a sentence saying where its value
  # came from. Before the call, the args are filled against the
  # `argsNeeded` of the manifest the call returns (`fillArgs`), so an
  # arg the caller did not give fails when it is read, and names
  # itself. Every tool that finalizes a deferred configuration calls
  # this function, as does a parent that gives its deferred children
  # their args. The parent the call receives carries
  # `crossChildLevels`, as for `finalizeChild`; the entry holds the
  # parent without it.
  isDeferred = value: builtins.isAttrs value && (value._type or null) == "caisson-deferred";

  deferChild = deferChildWith noCrossChildLevels;

  deferChildWith =
    crossChildLevels:
    {
      name,
      parent,
      what ? "`${name}`",
    }:
    child:
    if !(isDeferredConfiguration child) then
      builtins.throw "${what} is declared with a ${builtins.typeOf child} where caisson-core.deferChild expects a deferred configuration (`mkDeferredConfiguration`)."
    else
      child.record
      // {
        _type = "caisson-deferred";
        inherit name parent;
        inherit (child) type class;
        finalize =
          { args, argsSource }:
          let
            manifest = child.configuration {
              inherit name;
              parent = withCrossChildLevels crossChildLevels parent;
              args = fillArgs manifest.argsNeeded args;
            };
          in
          if isManifest manifest then
            manifest // { inherit argsSource; }
          else
            builtins.throw "The deferred configuration ${what} did not return a manifest.";
      };

  # One arg a deferred configuration takes, a leaf of `argsNeeded`.
  # `cacheable` says whether a tool may keep a value it discovered in a
  # cache only its user can read; it is false unless the integration
  # or the user marks the arg. `type` is optional, for a tool that
  # checks args a user gives.
  mkArg =
    {
      cacheable ? false,
      type ? null,
      description ? null,
    }:
    {
      _type = "caisson-arg";
      inherit cacheable type description;
    };

  isArg = value: builtins.isAttrs value && (value._type or null) == "caisson-arg";

  # The args a deferred configuration is called with: `given`, with
  # each arg `needed` declares that `given` lacks replaced by an error
  # with the fixed text `caisson-deferred: needs <path>`, which tools
  # read. A given value is passed on without being evaluated. The
  # evaluation reads `needed` from the manifest it returns, so each
  # level of `needed` is read only when the args at that level are,
  # and the names at a level must not depend on the args below that
  # level.
  # Where `needed` declares args beneath a name, the value given there
  # must be an attribute set, or the args there fail with an error that
  # names the path.
  fillArgs =
    let
      walk =
        path: needed: given:
        if !(builtins.isAttrs given) then
          builtins.throw "caisson-deferred: the args given at ${
            if path == [ ] then "the top" else builtins.concatStringsSep "." path
          } are a ${builtins.typeOf given}, where `argsNeeded` declares an attribute set of args."
        else
          given
          // builtins.mapAttrs (
            name: value:
            if isArg value then
              given.${name}
                or (builtins.throw "caisson-deferred: needs ${builtins.concatStringsSep "." (path ++ [ name ])}")
            else if builtins.isAttrs value then
              walk (path ++ [ name ]) value (given.${name} or { })
            else
              value
          ) needed;
    in
    walk [ ];

  # The evaluations of a configuration evaluated at a system: manifests
  # by system.
  isEvaluations =
    value:
    builtins.isAttrs value && !(value ? _type) && builtins.all isManifest (builtins.attrValues value);

  # The system above a configuration evaluated at that system, beneath
  # `parent`, holding `children`, by integration and then name.
  systemNode =
    {
      parent,
      system,
      childless,
      children,
    }:
    inheritedFrom parent
    // {
      _type = "caisson-manifest";
      type = "system";
      name = system;
      # The parent the system stands under, whose `forDirectChildren`
      # the configurations evaluated at the system receive.
      directParent = parent;
      inherit
        system
        parent
        childless
        children
        ;
      ancestors = (parent.ancestors or [ ]) ++ [ parent ];
      nearest =
        (parent.nearest or { })
        // (if (parent.type or "lib") == "lib" then { } else { ${parent.type} = parent; });
      inputs = evaluatedChildren children;
      history = historyWithChildren (parent.history or [ ]) children;
    };

  # The children, by integration and then name, that are manifests,
  # leaving out the entries of deferred children.
  evaluatedChildren =
    children:
    builtins.filter (child: !(isDeferred child)) (
      builtins.concatMap builtins.attrValues (builtins.attrValues children)
    );

  # The name path of a manifest: the `{ type, name }` of every manifest
  # beneath the top down to it, which is its address under `children`
  # of the top's manifest. The top is the first manifest of the chain
  # that is a configuration, neither a lib nor a system: a top
  # evaluated per system sits beneath its system. The top, and what is
  # above it, have the empty path.
  namePathOf =
    manifest:
    let
      chain = (manifest.ancestors or [ ]) ++ [ manifest ];
      isTop = member: !(builtins.elem (member.type or "lib") [ "lib" "system" ]);
      beneathTop =
        builtins.foldl'
          (
            acc: member:
            if acc.found then
              acc
              // {
                segments = acc.segments ++ [
                  {
                    inherit (member) type name;
                  }
                ];
              }
            else
              acc // { found = isTop member; }
          )
          {
            found = false;
            segments = [ ];
          }
          chain;
    in
    beneathTop.segments;

  # The events an evaluation records itself, as its integration's
  # `evaluate` returns them, made events of `manifest`: each names the
  # manifest by its name path, its type, and its index among the
  # events of its operation.
  ownEventsOf =
    manifest: events:
    let
      indexed = builtins.foldl' (
        acc: event:
        let
          index = acc.counts.${event.operation} or 0;
        in
        {
          counts = acc.counts // {
            ${event.operation} = index + 1;
          };
          events = acc.events ++ [
            (
              event
              // {
                manifest = namePathOf manifest;
                inherit (manifest) type;
                inherit index;
              }
            )
          ];
        }
      ) {
        counts = { };
        events = [ ];
      } events;
    in
    indexed.events;

  # The history of a manifest whose own history up to its children is
  # `prefix`, with what each of its children adds: a child's history
  # begins with the history of its parent, `prefix` itself, so each
  # child adds what follows that.
  historyWithChildren =
    prefix: children:
    let
      length = builtins.length prefix;
      # A deferred child has no history until it is finalized with its
      # args.
      beneath = evaluatedChildren children;
    in
    prefix
    ++ builtins.concatMap (
      child:
      let
        history = child.history or [ ];
      in
      builtins.genList (i: builtins.elemAt history (length + i)) (builtins.length history - length)
    ) beneath;

  # The record fields a module evaluation reads from its parent: the
  # declared facts and the registries, which are views over the chain.
  inheritedFields = {
    configs = null;
    defaultEcosystemSrc = null;
    defaultEcosystemSrcNames = null;
    defaultModuleImports = null;
    excludedDefaultModuleImports = null;
    defaultTags = null;
    excludedDefaultTags = null;
    evalDataDirProjects = null;
    evalDataDirs = null;
    libOverlayProjects = null;
    libOverlays = null;
    moduleProjects = null;
    modules = null;
    pkgOverlayProjects = null;
    pkgOverlays = null;
    sourceDirProjects = null;
    sourceDirs = null;
    # The selection of the package set a configuration runs on, where
    # a configuration at or above this manifest made one (a `record`
    # field of its integration): it is in force for everything beneath
    # that configuration, until a configuration beneath records
    # another.
    defaultPkgs = null;
    pkgSets = null;
    projects = null;
    root = null;
    dependencies = null;
    systems = null;
  };

  # The systems the configuration of the manifest `parent` states for
  # the configurations nested in it (`forChildren.systems`), checked:
  # `stated` where it is null or each system it lists is in force where
  # the configuration is declared, else a refusal. An evaluation of a
  # per-system configuration may list any systems. The manifest of a
  # configuration records the list checked, so the refusal is raised
  # whether or not a configuration nested in it is evaluated per
  # system.
  checkedChildSystems =
    parent: stated:
    let
      atSystem = parent ? system && (parent.type or null) != "system";
      perSystemEvaluation = atSystem && (parent.parent.type or null) == "system";
      declaredWith =
        if atSystem then (inheritedFrom parent.parent).systems or null else parent.systems or null;
      allowed = if declaredWith == null then [ ] else declaredWith;
      outside =
        if perSystemEvaluation then
          [ ]
        else
          builtins.filter (system: !(builtins.elem system allowed)) stated;
    in
    if stated == null || outside == [ ] then
      stated
    else
      builtins.throw ''
        caisson-core: the ${parent.type or "unknown"} configuration ${
          if parent ? name then "`${parent.name}`" else "at the top"
        } states the systems ${builtins.concatStringsSep ", " stated} for the
        configurations nested in it (`forChildren.systems`), and ${builtins.concatStringsSep ", " outside}
        ${if builtins.length outside == 1 then "is" else "are"} not among the systems in force where it is declared (${
          if allowed == [ ] then "none" else builtins.concatStringsSep ", " allowed
        }).
      '';

  # What a manifest beneath `parent` inherits from it: the fields
  # above, with the default selections extended by what `parent`
  # adds for the configurations nested in `parent` (`forChildren`). An
  # addition is placed after those from above. A `defaultPkgs` that `parent`
  # gives for its descendants replaces the selection in
  # force at `parent`, and the selection a descendant of `parent`
  # records for itself replaces that in turn. Every level on the way down
  # extends them in turn, so what a configuration gives is inherited by
  # its children and by the configurations nested deeper, until a
  # configuration between them replaces it.
  #
  # Each default selection is a record, `{ select; file; level; }`:
  # `select` the selection, `file` the file that gave it, as the
  # integration of `parent` records it, and `level` the name path of
  # `parent`, which caisson-core adds here.
  #
  # The additions for the nearest children (`forNearestChildren`) are
  # not among the defaults a manifest inherits. A manifest beneath
  # `parent` receives them as `nearestPending` (`nearestPendingBeneath`),
  # and a configuration of their class adds them to its own default
  # (`connectNearest`). The entries a configuration added that way
  # carry `nearest = true`, and this function leaves them out of what
  # the descendants of that configuration inherit. So does it leave out the
  # entries a configuration received from its parent's
  # `forDirectChildren`, which carry `direct = true`.
  #
  # Every per-class list that the containers hand down
  # (`handedDownFields`) is inherited the same way, in the manifest
  # field that holds the lists in force.
  inheritedFrom =
    parent:
    let
      given = parent.forChildren or { };
      level = namePathOf parent;
      # The entries of the manifest field `field` of `parent` that its
      # descendants inherit.
      aboveOf =
        field:
        builtins.mapAttrs (
          _: builtins.filter (entry: !(entry.nearest or false) && !(entry.direct or false))
        ) (parent.${field} or { });
      # The entries in force beneath `parent`, for each handed-down
      # list whose manifest field `parent` holds, or beneath a parent
      # that gives something to its descendants.
      handedDown = builtins.listToAttrs (
        builtins.concatMap (
          container:
          let
            field = handedDownFields.${container};
            above = aboveOf field;
          in
          if parent ? forChildren then
            [
              {
                name = field;
                value =
                  above
                  // builtins.mapAttrs (
                    class: selections:
                    (above.${class} or [ ]) ++ builtins.map (entry: entry // { inherit level; }) selections
                  ) (given.${container} or { });
              }
            ]
          else if parent ? ${field} then
            [
              {
                name = field;
                value = above;
              }
            ]
          else
            [ ]
        ) (builtins.attrNames handedDownFields)
      );
    in
    builtins.intersectAttrs inheritedFields parent
    // {
      nearestPending = nearestPendingBeneath parent;
    }
    // handedDown
    // (
      if parent ? forChildren then
        {
          # Always present beneath such a parent, null where nothing
          # selects: listing the fields of a manifest then evaluates
          # no parent.
          defaultPkgs =
            if (given.defaultPkgs or null) != null then given.defaultPkgs else parent.defaultPkgs or null;
          # The systems in force beneath `parent`: the list `parent`
          # states for its descendants, else the list
          # in force at `parent`. An evaluation of a per-system
          # configuration sets the systems of its children with the
          # list it states, which may hold systems other than the one
          # it is evaluated for. Any other configuration narrows: the
          # list it states is taken from the systems in force where it
          # is declared, which for a configuration evaluated once that
          # states its system is the list in force beneath the parent
          # that declares it (`checkedChildSystems`).
          systems =
            let
              stated = given.systems or null;
            in
            if stated == null then parent.systems or null else checkedChildSystems parent stated;
        }
      else
        { }
    );

  # The per-class lists that `forChildren`, `forNearestChildren`, and
  # `forDirectChildren` hand down, by the name of the field in each
  # container, with the name of the manifest field that holds the
  # entries in force for a configuration. Each goes to the
  # configurations of its class by the rule of its container, and
  # each entry is a record as `inheritedFrom` describes it:
  #
  # - `extraDefaultModuleImports`, additions to the default selection
  #   of modules, in force as `defaultModuleImports`;
  # - `excludedDefaultModuleImports`, modules removed from that
  #   default selection, in force as `excludedDefaultModuleImports`;
  # - `extraDefaultTags`, tags added to the default tags of a
  #   configuration, in force as `defaultTags`;
  # - `excludedDefaultTags`, tags removed from those default tags, in
  #   force as `excludedDefaultTags`.
  #
  # caisson-core reads no entry: the integration applies them.
  handedDownFields = {
    extraDefaultModuleImports = "defaultModuleImports";
    excludedDefaultModuleImports = "excludedDefaultModuleImports";
    extraDefaultTags = "defaultTags";
    excludedDefaultTags = "excludedDefaultTags";
  };

  # What the container `container` of an evaluation hands down,
  # read from what its integration's `evaluate` returned: each list of
  # `handedDownFields`, by class, empty where `evaluate` gives none.
  handedDownOf =
    evaluated: container:
    builtins.listToAttrs (
      builtins.map (field: {
        name = field;
        value = (evaluated.${container} or { }).${field} or { };
      }) (builtins.attrNames handedDownFields)
    );

  # The entries for the nearest children that a manifest beneath
  # `parent` receives, by field of `forNearestChildren`
  # (`handedDownFields`) and then class: those that `parent` received
  # and did not connect, then those `parent` gives. An entry connects
  # in a configuration of its class, so a configuration of class C
  # passes on none of the entries for C that it received. A
  # configuration of another class, a system, and a configuration
  # with no class pass them on unchanged. Each entry is a record as
  # `inheritedFrom` describes it, with `level`, the name path of the
  # level that gave it, and `nearest = true`. The entries of a class
  # are in tree order, those of the levels above first.
  nearestPendingBeneath =
    parent:
    let
      connectedHere = parent.class or null;
      level = namePathOf parent;
      beneath =
        container:
        let
          reached = (parent.nearestPending or { }).${container} or { };
          passed = if connectedHere == null then reached else builtins.removeAttrs reached [ connectedHere ];
          given = builtins.mapAttrs (
            _:
            builtins.map (
              entry:
              entry
              // {
                inherit level;
                nearest = true;
              }
            )
          ) ((parent.forNearestChildren or { }).${container} or { });
        in
        passed // builtins.mapAttrs (class: entries: (passed.${class} or [ ]) ++ entries) given;
    in
    builtins.listToAttrs (
      builtins.map (container: {
        name = container;
        value = beneath container;
      }) (builtins.attrNames handedDownFields)
    );

  # Whether an evaluation sets `unsafeCrossChildReferences` for some
  # class in any of the three containers, read from what its
  # integration's `evaluate` returned.
  crossChildSetBy =
    evaluated:
    builtins.any
      (container: filterTrue ((evaluated.${container} or { }).unsafeCrossChildReferences or { }) != { })
      [
        "forChildren"
        "forNearestChildren"
        "forDirectChildren"
      ];

  # The classes an attrset of flags by class sets to true.
  filterTrue =
    flags:
    builtins.removeAttrs flags (
      builtins.filter (class: flags.${class} != true) (builtins.attrNames flags)
    );

  # By class, the level a setting of `unsafeCrossChildReferences` at
  # `level` selects: `level` for a class set to true, null for a class
  # set to false. A null takes part in precedence as a level does, so a
  # nearer parent, or a container that beats another, turns the
  # setting off.
  crossLevelsSetBy = level: builtins.mapAttrs (_: on: if on then level else null);

  # What the full evaluation `full` of a configuration gives the
  # configurations it finalizes through `unsafeCrossChildReferences`,
  # given `crossChildLevels`, what reached that configuration, and
  # `childless`, its childless manifest, which the settings are read
  # from. Each of the three fields holds, by class, the full manifest
  # of the level that set it to true, or null where that level set it
  # to false:
  #
  # - `from`, the settings through `forChildren`: those that reached
  #   the configuration, replaced by those the configuration makes, so
  #   the nearest parent that set it wins.
  # - `nearest`, the settings through `forNearestChildren`, which pass
  #   on as the additions for the nearest children do
  #   (`nearestPendingBeneath`): a configuration of class C connects
  #   the setting for C and passes it no further, and the settings the
  #   configuration makes replace those that reached it.
  # - `direct`, the settings the configuration makes through
  #   `forDirectChildren`. A structural configuration passes on those
  #   it received, replaced by those it makes, as it passes on the
  #   additions for the direct children (`directLevelsOf`).
  #
  # A system between a configuration and those it evaluates per
  # system is no level, so the configurations at the system receive
  # these as they are. They travel through the `finalizeChild` and
  # `deferChild` of the lib of the full evaluation (`withEvaluation`),
  # and no manifest holds them. A configuration reads the full
  # evaluation of a level only as its `crossChildLevel`, which its
  # full manifest alone holds (`configurationFor`).
  crossChildLevelsBeneath =
    crossChildLevels: childless: full:
    let
      setBy =
        container: crossLevelsSetBy full ((childless.${container} or { }).unsafeCrossChildReferences or { });
      connectedHere = childless.class or null;
    in
    {
      from = crossChildLevels.from // setBy "forChildren";
      nearest =
        (
          if connectedHere == null then
            crossChildLevels.nearest
          else
            builtins.removeAttrs crossChildLevels.nearest [ connectedHere ]
        )
        // setBy "forNearestChildren";
      direct =
        (if childless.structural or false then crossChildLevels.direct else { })
        // setBy "forDirectChildren";
    };

  # The levels whose `forDirectChildren` a configuration declared
  # beneath `parent` receives, those further up first. A system is no
  # level: `directParent` names the parent the system stands under. A
  # structural configuration groups the configurations nested in it
  # and is no level either, so the configurations declared in it
  # receive what its parent gives the direct children, then what it
  # gives them itself. The levels end with the first configuration
  # above that is not structural, or with the caisson top.
  directLevelsOf =
    parent:
    let
      level = parent.directParent or parent;
    in
    (if level.structural or false then directLevelsOf level.parent else [ ]) ++ [ level ];

  # The fields a configuration of class `class` inherits from `parent`
  # (`inheritedFrom`), with the additions for the nearest children of
  # that class that reached it placed after the default of that class
  # it inherits, and the additions its parent gives its direct children
  # of that class (`forDirectChildren`) after those. They connect
  # there, and the descendants of the configuration do not inherit
  # them.
  #
  # The levels whose `forDirectChildren` the configuration receives
  # are those `directLevelsOf` gives: a system or a structural
  # configuration between a level and the configuration is no level.
  # A structural configuration, `structural`, is no direct child, so
  # it receives none of them and passes them on.
  #
  # `crossChildLevel` is the full manifest of the level whose children
  # this configuration may read (`unsafeCrossChildReferences`), taken
  # from `crossChildLevels`, what the evaluation that finalized it gave
  # it (`crossChildLevelsBeneath`), null where none set it for the
  # class or the setting that wins is false. A setting through
  # `forDirectChildren` beats one through `forNearestChildren`, which
  # beats one through `forChildren`, and a false wins as a true does. A
  # setting through `forNearestChildren` connects here whether or not
  # it wins.
  connectNearest =
    {
      class,
      structural ? false,
    }:
    crossChildLevels: parent:
    let
      inherited = inheritedFrom parent;
      # The entries of the field `container` of `forDirectChildren`
      # that the configuration receives.
      direct =
        container:
        if structural then
          [ ]
        else
          builtins.concatMap (
            level:
            builtins.map (
              entry:
              entry
              // {
                level = namePathOf level;
                direct = true;
              }
            ) (((level.forDirectChildren or { }).${container} or { }).${class} or [ ])
          ) (directLevelsOf parent);
      # Each handed-down list in force for the configuration, with the
      # entries for its class that connect here.
      connected = builtins.listToAttrs (
        builtins.map (
          container:
          let
            field = handedDownFields.${container};
            inForce = inherited.${field} or { };
          in
          {
            name = field;
            value = inForce // {
              ${class} =
                (inForce.${class} or [ ])
                ++ ((inherited.nearestPending.${container} or { }).${class} or [ ])
                ++ direct container;
            };
          }
        ) (builtins.attrNames handedDownFields)
      );
      crossLevel =
        if !structural && crossChildLevels.direct ? ${class} then
          crossChildLevels.direct.${class}
        else if crossChildLevels.nearest ? ${class} then
          crossChildLevels.nearest.${class}
        else
          crossChildLevels.from.${class} or null;
    in
    if class == null then
      inherited
    else
      inherited
      // connected
      // {
        crossChildLevel = crossLevel;
        crossChildLevelPath = if crossLevel == null then null else namePathOf crossLevel;
      };

  # The fields `mkConfiguration` writes, which an integration's `record`
  # may not name.
  configurationFields = [
    "_type"
    "ancestors"
    "args"
    "childless"
    "childlessManifest"
    "children"
    "class"
    "crossChildLevel"
    "crossChildLevelPath"
    "argsNeeded"
    "argsSource"
    "defaultModuleImports"
    "defaultTags"
    "directParent"
    "discoverArgs"
    "excludedDefaultModuleImports"
    "excludedDefaultTags"
    "forChildren"
    "forDirectChildren"
    "forNearestChildren"
    "history"
    "inputs"
    "name"
    "nearest"
    "nearestPending"
    "outputs"
    "parent"
    "structural"
    "system"
    "type"
    "value"
  ];

  # A module evaluation as a configuration, what an integration's
  # constructor returns: an attribute set that holds the integration as
  # `type`, which is read without calling it, and that is called
  # through `__functor` as a function of `{ name, parent }`, which
  # builds the evaluation's manifest once its name and its parent are
  # known. `final` is the lib the constructor lives in, the lib the
  # configuration is declared under.
  #
  # `type` is the integration's name. `evaluate` performs the
  # evaluator's call: it takes `{ lib, manifest }`, the lib the
  # evaluation runs on and the manifest being built, and returns
  # `value` (the evaluation as the evaluator returned it), `outputs`
  # (the integration's references into the value) and `children` (the
  # finalized configurations declared beneath, by integration and then
  # name). `record` is plain data the integration adds to the manifest.
  #
  # `evaluate` may also return `forChildren`, what the evaluation
  # gives its descendants: `extraDefaultModuleImports`,
  # by class a list of default selections, each `{ select; file; }`,
  # `select` a function of a lib returning registered modules and
  # `file` the file that gave it, which are added to the default
  # selection of that class beneath; `defaultPkgs`, a selection of the
  # package set in force beneath, null when the evaluation makes none;
  # and `systems`, the list of systems in force beneath, null when the
  # evaluation states none. They are read from the childless view.
  # The children of the evaluation inherit them, and so do the
  # configurations nested deeper. Each descendant may replace the
  # package set and the systems for itself and its descendants, and
  # each may add to the default selections.
  # The evaluation that gives them does not inherit them. The
  # manifest of an evaluation holds the default selections in force
  # at it as `defaultModuleImports`, each with the name path of the
  # level that gave it as `level`.
  #
  # Each of the three containers may also hold
  # `excludedDefaultModuleImports`, by class a list of records of the
  # same shape, whose `select` returns the modules to remove from the
  # default selection of that class. They go to the configurations
  # beneath as the additions of their container do, and the manifest
  # holds those in force as `excludedDefaultModuleImports`. The
  # integration removes them (`handedDownFields`). In the same way each
  # container may hold `extraDefaultTags` and `excludedDefaultTags`,
  # by class a list of records `{ tags; file; }`, whose tags the
  # integration adds to and removes from the default tags of a
  # configuration of the class. The manifest holds those in force as
  # `defaultTags` and `excludedDefaultTags`.
  #
  # `class` is the module class of the evaluation, null for an
  # evaluation that has none. It is recorded on the manifest. `evaluate`
  # may also return `forNearestChildren`, what the evaluation gives the
  # nearest descendants of a class:
  # `extraDefaultModuleImports`, by class a list of default selections
  # of the same shape as those of `forChildren`. It is read from the
  # childless view. An addition for class C passes through the
  # configurations of other classes and the systems beneath the
  # evaluation, and it is added to the default of C at each
  # configuration of class C it reaches, after the default that
  # configuration inherits. The configurations beneath such a
  # configuration do not inherit it. In `defaultModuleImports` such an
  # entry carries `nearest = true` beside its `level` and `file`. The
  # entries on their way down are carried as `nearestPending`, by
  # field of the container and then class (`nearestPendingBeneath`).
  #
  # `evaluate` may also return `forDirectChildren`, with the same
  # per-class `extraDefaultModuleImports`, for the configurations of
  # the class among its direct children (`connectNearest`). A direct
  # child is the first configuration beneath the evaluation, on each
  # path down, that is not structural: systems and structural
  # configurations between them pass the additions on.
  #
  # `structural` is true for a configuration that groups the
  # configurations nested in it, as caisson's structural integration
  # does. It is recorded on the manifest as `structural`. Such a
  # configuration is no direct child: it receives no additions through
  # `forDirectChildren` and no setting of `unsafeCrossChildReferences`
  # through it. It passes both on to the configurations declared in it
  # (`directLevelsOf`). The additions it gives through
  # `forDirectChildren` follow those it passes on, and the settings it
  # makes there replace those it received. Each of
  # the three may hold `unsafeCrossChildReferences`, by class a
  # boolean. Set through `forChildren`, it applies to the
  # configurations of the class nested in this one at any depth.
  # Set through `forNearestChildren`, it applies to the nearest of
  # them. Set through `forDirectChildren`, it applies to those among
  # its direct children. The configurations it applies to get the
  # full evaluation of this one as `crossChildLevel` on their full
  # manifests, beside the childless manifest every reader of the
  # parent gets. Their childless manifests, which their children
  # receive as `parent` and their descendants find among their
  # ancestors, hold null there, so a configuration of another class
  # reads the full evaluation on no manifest of an ancestor. A
  # classless configuration has no `crossChildLevel` field.
  #
  # `evaluate` may name `crossChildFull` in its pattern. It then
  # receives the full manifest of the configuration in both views,
  # where the configuration sets `unsafeCrossChildReferences` for some
  # class, and null elsewhere: the route by which a childless
  # evaluation reads the children of the configuration, as a composite
  # of the nixops4 integration reads its members. It is an argument of
  # the call alone, so no manifest and no lib holds it.
  #
  # `evaluate` may also return `argsNeeded` and `discoverArgs`, for a
  # deferred configuration (`mkDeferredConfiguration`), which the
  # manifest carries under those names. `argsNeeded` is the args the
  # evaluation takes, an attrset whose leaves are made by `mkArg`;
  # empty for a configuration that takes none. Its names at each level
  # must not depend on the args beneath that level (`fillArgs`).
  # `discoverArgs` is a function of `{ system }` returning a derivation
  # whose program prints, as JSON on its standard output, the args it
  # finds, built for and run on `system`, the system of the tool that
  # runs it; or null where there is no such program, as the default
  # returns.
  #
  # `evaluate` may also return `events`, the events the evaluation
  # records, in the order they happened: each with its `operation`
  # (`declaration` for what is handed to the evaluator), its `key` and
  # its `origin`, `{ project, file }`. They are read from the
  # childless view. The manifest's `history` is the history of its
  # parent, then these events, each with the manifest's name path,
  # its type and its index within its operation, then, on the full
  # manifest, what the configurations beneath add to that.
  #
  # `evaluate` may also return `record`, plain data the evaluation adds
  # to its manifest, such as the account of how it selected its
  # modules. `recordFromEvaluation` lists the names of those fields,
  # since the names of the fields of a manifest are known before
  # anything evaluates: the evaluation reads its manifest. Each view
  # records what its evaluation returns under those names. As for the
  # `record` of the integration, they may not name a field
  # mkConfiguration writes.
  #
  # The evaluation has a childless view and a full view. Each is a
  # manifest, and each runs on the lib of the declaration rebuilt
  # with that manifest as `evalManifest`. The childless view is the
  # evaluation without its child configurations, and it is what the
  # children are finalized against: the full
  # manifest carries it as `childlessManifest`, and `evaluate` hands it
  # to `finalizeChild` as the parent of each child. The full view is
  # the manifest returned, and its `children` are read from the full
  # evaluation alone. Nothing forces the childless evaluation until a
  # child, or a reader of `childlessManifest`, reads its value, so a
  # configuration with no children is evaluated once.
  #
  # With `perSystem`, the integration evaluates a configuration at a
  # system, and a declared configuration is an evaluation for every
  # system in force where it is declared: the function returns those
  # evaluations by system, as many as there are systems in force.
  # Where none is in force it evaluates nothing and returns
  # `{ _type = "caisson-no-evaluations"; type; }` (`isNoEvaluations`),
  # so the integration can be read from what a plain function of
  # `{ name, parent }` returns. `finalizeChild` turns that into no
  # evaluations, `{ }`, so the configuration adds no outputs and no
  # children to its parent. In the tree the system sits above the
  # name. Each evaluation is a manifest as above, under the name it is
  # declared by, with its system as `system`, and its parent is the
  # system: a manifest of type `system`, named by the system, beneath
  # the parent that declares the configuration. The configuration sees
  # that system without what is declared under it. The parent's full
  # manifest holds each system under `children.system`, with the
  # evaluations declared at it by integration and then name, beside
  # the configurations that are evaluated once for every system,
  # which stay under `children.<integration>`.
  #
  # Where a configuration that is evaluated per system is nested in
  # another per-system configuration, the system of its parent is the
  # default. A home-manager configuration nested in a NixOS
  # configuration evaluated for x86_64-linux is evaluated for
  # x86_64-linux, unless the NixOS configuration says otherwise. A parent says
  # otherwise by returning `forChildren.systems`, the systems its
  # per-system children are evaluated for, taken from the systems
  # allowed where that parent is declared.
  #
  # `system` is the system a configuration evaluated once is evaluated
  # for, null for none. Its manifest holds it as `system`, as each
  # evaluation of a per-system configuration holds its system, and the
  # configurations nested in it are evaluated for that system only,
  # unless it returns `forChildren.systems`. It has to be among the
  # systems in force where the configuration is declared. A per-system
  # configuration takes its system from there, so it may not state one.
  #
  # The configuration holds its integration as `type`, which a reader
  # reads without finalizing it, and it is called as the function
  # `{ name, parent }` through `__functor`. It carries the marker
  # `configurationMarker`, so `finalizeChild` hands it
  # `crossChildLevels` with its parent.
  mkConfigurationFor =
    final: args:
    let
      # Applying the pattern checks the arguments when `type` is read.
      configuration = configurationFor final args;
    in
    builtins.seq configuration {
      inherit (args) type;
      ${configurationMarker} = true;
      __functor = _self: configuration;
    };

  # The function `{ name, parent }` of a configuration
  # (`mkConfigurationFor`). The parent may carry `crossChildLevels`
  # (`finalizeChild`, `deferChild`), which is removed from it here, so
  # the manifest records the parent without it.
  configurationFor =
    final:
    {
      type,
      evaluate,
      class ? null,
      record ? { },
      recordFromEvaluation ? [ ],
      perSystem ? false,
      system ? null,
      structural ? false,
    }:
    { name, parent }:
    let
      crossChildLevels = parent.${crossChildLevelsKey} or noCrossChildLevels;
      declaredUnder =
        if parent ? ${crossChildLevelsKey} then builtins.removeAttrs parent [ crossChildLevelsKey ] else parent;
      owned = builtins.filter (
        field: record ? ${field} || builtins.elem field recordFromEvaluation
      ) configurationFields;
      checkedRecord =
        if owned == [ ] then
          record
        else
          builtins.throw ''
            caisson-core.mkConfiguration: the `${type}` integration's `record` or
            `recordFromEvaluation` names `${builtins.head owned}`, a field
            mkConfiguration writes.
          '';
      libManifest = final.caisson-core.libManifest;

      # The fields of a manifest of this integration declared under
      # `name` beneath `parent`.
      baseUnder =
        parent:
        connectNearest { inherit class structural; } crossChildLevels parent
        // checkedRecord
        // {
          _type = "caisson-manifest";
          inherit
            type
            class
            parent
            structural
            ;
          ancestors = (parent.ancestors or [ ]) ++ [ parent ];
          # The nearest ancestor of each integration. A lib is the root
          # of the chain and no integration, so it is not among them.
          nearest =
            (parent.nearest or { })
            // (if (parent.type or "lib") == "lib" then { } else { ${parent.type} = parent; });
        }
        // (if name == null then { } else { inherit name; });

      # The configurations an evaluation declares, as its manifest
      # holds them: those evaluated once under their integration, and
      # the evaluations of those evaluated at a system under that
      # system.
      childrenOf =
        childlessManifest: declared:
        let
          select =
            keep:
            let
              kept = builtins.mapAttrs (
                _: byName:
                builtins.listToAttrs (
                  builtins.concatMap (
                    child:
                    let
                      value = keep byName.${child};
                    in
                    if value == null then
                      [ ]
                    else
                      [
                        {
                          name = child;
                          inherit value;
                        }
                      ]
                  ) (builtins.attrNames byName)
                )
              ) declared;
            in
            builtins.removeAttrs kept (
              builtins.filter (integration: kept.${integration} == { }) (builtins.attrNames kept)
            );
          # A deferred child is held under its integration, as a
          # configuration evaluated once is.
          direct = select (
            finalized: if isManifest finalized || isDeferred finalized then finalized else null
          );
          systems = builtins.attrNames (
            builtins.foldl' (
              seen: byName:
              builtins.foldl' (
                seen: finalized: if isManifest finalized || isDeferred finalized then seen else seen // finalized
              ) seen (builtins.attrValues byName)
            ) { } (builtins.attrValues declared)
          );
          bySystem = builtins.listToAttrs (
            builtins.map (system: {
              name = system;
              value = systemNode {
                parent = childlessManifest;
                inherit system;
                childless = false;
                children = select (
                  finalized:
                  if isManifest finalized || isDeferred finalized then null else finalized.${system} or null
                );
              };
            }) systems
          );
        in
        direct // (if systems == [ ] then { } else { system = bySystem; });

      # An evaluation on `base`: its full manifest, which carries the
      # childless manifest.
      evaluation =
        base:
        let
          view =
            childless:
            let
              # The lib of the full evaluation finalizes the children
              # with what this configuration gives them through
              # `unsafeCrossChildReferences`. The childless evaluation
              # finalizes none, so its lib, which its readers reach
              # through its value, carries nothing.
              evaluated = evaluate (
                {
                  lib = final.caisson-core.withEvaluation {
                    evalManifest = manifest;
                    crossChildLevels =
                      if childless then
                        noCrossChildLevels
                      else
                        crossChildLevelsBeneath crossChildLevels childlessManifest fullManifest;
                  };
                  inherit manifest;
                }
                // (
                  if callableArgs evaluate ? crossChildFull then
                    { crossChildFull = if crossChildSetBy evaluated then fullManifest else null; }
                  else
                    { }
                )
              );
              # The checked `forChildren.systems`. A refused list fails
              # the children of the full manifest, which the output
              # names of a caisson top read, so it fails every output
              # whatever is nested in the configuration.
              childSystems = checkedChildSystems manifest ((evaluated.forChildren or { }).systems or null);
              children =
                if childless then
                  { }
                else
                  builtins.seq childSystems (childrenOf childlessManifest (evaluated.children or { }));
              manifest =
                base
                // {
                  inherit childless children;
                  value = evaluated.value;
                  outputs = builtins.seq childSystems (evaluated.outputs or { });
                  argsNeeded = evaluated.argsNeeded or { };
                  discoverArgs = evaluated.discoverArgs or ({ system }: null);
                  forChildren = handedDownOf evaluated "forChildren" // {
                    defaultPkgs = (evaluated.forChildren or { }).defaultPkgs or null;
                    systems = childSystems;
                    unsafeCrossChildReferences = (evaluated.forChildren or { }).unsafeCrossChildReferences or { };
                  };
                  forNearestChildren = handedDownOf evaluated "forNearestChildren" // {
                    unsafeCrossChildReferences =
                      (evaluated.forNearestChildren or { }).unsafeCrossChildReferences or { };
                  };
                  forDirectChildren = handedDownOf evaluated "forDirectChildren" // {
                    unsafeCrossChildReferences =
                      (evaluated.forDirectChildren or { }).unsafeCrossChildReferences or { };
                  };
                }
                // builtins.listToAttrs (
                  builtins.map (field: {
                    name = field;
                    value = evaluated.record.${field} or null;
                  }) recordFromEvaluation
                )
                // {
                  inputs =
                    [ libManifest ]
                    ++ (
                      if childless then
                        [ ]
                      else
                        [ childlessManifest ] ++ evaluatedChildren children
                    );
                  # The history of the childless view is the history of
                  # its parent, then the events its evaluation records.
                  # The history of the full view is the history of the
                  # childless view, then what the configurations beneath
                  # add.
                  history =
                    if childless then
                      (base.parent.history or [ ]) ++ ownEventsOf manifest (evaluated.events or [ ])
                    else
                      historyWithChildren childlessManifest.history children;
                }
                // (if childless then { } else { inherit childlessManifest; })
                # The childless manifest is the parent of the children,
                # their ancestors hold it, and its lib is what its
                # readers reach through its value. It holds null as
                # `crossChildLevel` and `crossChildLevelPath`, so only
                # the full evaluation of a configuration reads the
                # level that `unsafeCrossChildReferences` gives it.
                // (
                  if childless && base ? crossChildLevel then
                    {
                      crossChildLevel = null;
                      crossChildLevelPath = null;
                    }
                  else
                    { }
                );
            in
            manifest;
          childlessManifest = view true;
          fullManifest = view false;
        in
        fullManifest;

      # The evaluations of a configuration evaluated at a system: for
      # every system in force where it is declared, the evaluation
      # beneath that system.
      inForce = (inheritedFrom declaredUnder).systems or null;
      systems = if inForce == null then [ ] else inForce;
      evaluations = builtins.listToAttrs (
        builtins.map (system: {
          name = system;
          value = evaluation (
            baseUnder (systemNode {
              inherit system;
              parent = declaredUnder;
              childless = true;
              children = { };
            })
            // {
              inherit system;
              # The configurations nested in this evaluation are
              # evaluated for its system only, until it or a
              # configuration nested in it returns another list
              # (`forChildren.systems`).
              systems = [ system ];
            }
          );
        }) systems
      );

      # The configuration evaluated once, for `system` where it states
      # one.
      once =
        let
          base = baseUnder declaredUnder;
          allowed = if base.systems or null == null then [ ] else base.systems;
          what = "the ${type} configuration${if name == null then "" else " `${name}`"}";
        in
        if system == null then
          evaluation base
        else if !(builtins.isString system) then
          builtins.throw "caisson-core.mkConfiguration: the `system` of ${what} must be a string."
        else if builtins.elem system allowed then
          evaluation (
            base
            // {
              inherit system;
              # As for an evaluation of a per-system configuration.
              systems = [ system ];
            }
          )
        else
          builtins.throw ''
            caisson-core.mkConfiguration: ${what} states the system ${system}, which is not
            among the systems in force where it is declared (${
              if allowed == [ ] then "none" else builtins.concatStringsSep ", " allowed
            }).
          '';
    in
    if perSystem then
      if system != null then
        builtins.throw ''
          caisson-core.mkConfiguration: the `${type}` integration evaluates its configurations
          per system, so a configuration of it takes its system from where it is declared
          and states no `system`.
        ''
      else if systems == [ ] then
        {
          _type = "caisson-no-evaluations";
          inherit type;
        }
      else
        evaluations
    else
      once;

  # The segments needed to tell the things in a tree apart, from the
  # path of each. A path is the list of `{ type, name }` segments from
  # the top down to the thing, whose last segment is the name of the
  # thing. The result has, for each path in order, the segments kept,
  # as strings, in path order.
  #
  # The rule keeps the last segment of every path, and beyond it only
  # the segments where paths that end in the same name fork. Among the
  # paths that end in a name, it drops the prefix they share, keeps the
  # segment at which they first differ, and does the same within each
  # branch. A path that ends at the fork has no segment there, so it
  # keeps its last segment alone. A path beneath it keeps the segment
  # where it goes on. So a name that is alone stays bare, and names
  # that collide gain the segments that tell them apart. Of the
  # segments that would tell them apart, the fork is the segment
  # nearest the caisson top, the widest scope that separates them.
  # What differs beneath the fork is left out unless paths within
  # that scope still collide.
  #
  # A segment is kept as its name, or as `type/name` where the branches
  # of that fork hold the same name under several types. A segment is
  # kept as `type/name` too where its name would let the segments of a
  # path in its branch, written out separated by `/`, equal those of a
  # path in another branch of the fork. So two paths whose types and
  # names hold no `/` give names that differ when written out that
  # way, unless the paths differ in no more than the type of their
  # last segment. Such paths are left with equal names, as equal paths
  # are: whoever publishes them reports the clash.
  elide =
    paths:
    let
      indices = builtins.genList (i: i) (builtins.length paths);
      pathAt = i: builtins.elemAt paths i;
      last = path: builtins.length path - 1;
      leafOf = i: (builtins.elemAt (pathAt i) (last (pathAt i))).name;
      groups = builtins.groupBy (i: if pathAt i == [ ] then "0" else "1${leafOf i}") indices;
      written = builtins.concatStringsSep "/";
      bare = i: {
        index = i;
        kept = if pathAt i == [ ] then [ ] else [ (leafOf i) ];
      };

      # For each of `members`, paths that agree before `depth`, the
      # segments kept from `depth` on, as `{ index, kept }`.
      keptFrom =
        members: depth:
        if builtins.length members <= 1 then
          builtins.map bare members
        else
          let
            segmentOf =
              i:
              let
                path = pathAt i;
              in
              if depth < last path then builtins.elemAt path depth else null;
            keyOf =
              i:
              let
                segment = segmentOf i;
              in
              if segment == null then "" else "${segment.type}/${segment.name}";
            branches = builtins.groupBy keyOf members;
            keys = builtins.attrNames branches;
            forking = builtins.filter (key: key != "") keys;
            nameOf = key: (segmentOf (builtins.head branches.${key})).name;
            names = builtins.map nameOf forking;
            shared = name: builtins.length (builtins.filter (other: other == name) names) > 1;
            beneath = builtins.mapAttrs (
              key: branch: if key == "" then builtins.map bare branch else keptFrom branch (depth + 1)
            ) branches;

            # The members of each branch with the segment of the fork in
            # front, as the key `type/name` where `qualified` holds the
            # key and as the name elsewhere.
            renderedWith =
              qualified:
              builtins.mapAttrs (
                key: members:
                if key == "" then
                  members
                else
                  let
                    segment = if builtins.elem key qualified then key else nameOf key;
                  in
                  builtins.map (member: member // { kept = [ segment ] ++ member.kept; }) members
              ) beneath;

            # Qualify the segment of every branch whose members, written
            # out, equal a member of another branch, until none does.
            # Each round qualifies at least one more branch, so it ends.
            settle =
              qualified:
              let
                rendered = renderedWith qualified;
                owners = builtins.groupBy (pair: pair.name) (
                  builtins.concatMap (
                    key:
                    builtins.map (member: {
                      name = written member.kept;
                      inherit key;
                    }) rendered.${key}
                  ) keys
                );
                clashes =
                  key:
                  builtins.any (
                    member: builtins.any (pair: pair.key != key) owners.${written member.kept}
                  ) rendered.${key};
                more = builtins.filter (key: !(builtins.elem key qualified) && clashes key) forking;
              in
              if more == [ ] then builtins.concatMap (key: rendered.${key}) keys else settle (qualified ++ more);
          in
          if builtins.length keys == 1 then
            if keys == [ "" ] then builtins.map bare members else keptFrom members (depth + 1)
          else
            settle (builtins.filter (key: shared (nameOf key)) forking);

      keptByIndex = builtins.listToAttrs (
        builtins.map (member: {
          name = builtins.toString member.index;
          value = member.kept;
        }) (builtins.concatMap (key: keptFrom groups.${key} 0) (builtins.attrNames groups))
      );
    in
    builtins.map (i: keptByIndex.${builtins.toString i}) indices;

  # Finalize the configuration a top ends with: a top has no parent
  # that declares it under an attribute, so it takes the name the
  # composition declares on mkLib, none when the composition declares
  # none, and the lib's manifest as its parent.
  finalizeTopFor =
    final: configuration:
    let
      libManifest = final.caisson-core.libManifest;
    in
    if libManifest == null then
      builtins.throw ''
        caisson-core.finalizeTop finalizes a configuration under a
        composition's manifest, but this library carries none at
        `caisson-core.libManifest`. Compose the library with
        caisson-core.mkLib, which captures a manifest.
      ''
    else
      finalizeChild {
        name = libManifest.name or null;
        parent = libManifest;
        what = "The top configuration";
      } configuration;

  # The layers that define a name, from a manifest's history: given a
  # manifest and an attribute path (`[ "my-project" "helper" ]`), the
  # layer events whose layer defines that path, in composition order,
  # so the last is the winner and the rest are shadowed. A layer that
  # returns `prev.x // { ... }` carries the names already under `x`
  # without defining them: a name counts as carried when it has the
  # same binding position in what the layer returned and in what it
  # received, or, with no position on either side, an equal value.
  # Each carries
  # the event's key, index and origin, the value the path had after
  # that layer, and where the layer binds the name, from
  # `unsafeGetAttrPos`. A position is kept only when it lies within
  # the layer's origin file; a name a layer computes rather than
  # writes has no position there, or a position inside the library
  # that computed it, and is reported with the layer's file alone.
  definers =
    manifest: path:
    let
      has =
        set: p:
        p == [ ]
        || (
          builtins.isAttrs set && set ? ${builtins.head p} && has set.${builtins.head p} (builtins.tail p)
        );
      get = set: p: builtins.foldl' (acc: k: acc.${k}) set p;
      depth = builtins.length path;
      last = builtins.elemAt path (depth - 1);
      parentPath = builtins.genList (i: builtins.elemAt path i) (depth - 1);
      within =
        file: position:
        position != null
        && file != null
        && (
          position.file == file
          || builtins.substring 0 (builtins.stringLength file + 1) position.file == file + "/"
        );
      positionIn = set: builtins.unsafeGetAttrPos last (get set parentPath);
      carried =
        event:
        has event.prev path
        && (
          let
            returned = positionIn event.result;
            received = positionIn event.prev;
            equal = builtins.tryEval (get event.result path == get event.prev path);
          in
          if returned != null || received != null then
            returned == received
          else
            equal.success && equal.value
        );
    in
    builtins.concatMap (
      event:
      if event.operation == "layer" && has event.result path && !(carried event) then
        let
          position = positionIn event.result;
        in
        [
          {
            inherit (event) key index origin;
            value = get event.result path;
            position = if within event.origin.file position then position else null;
          }
        ]
      else
        [ ]
    ) manifest.history;

  # Build a composition-bound mkModule, which takes a registry key.
  # `finalLib` is the composed fixpoint (for closure-lib), bound
  # lazily; a module reaches the registry of the composition that
  # registered it through closure-lib, in the manifest of that
  # composition (`caisson-core.libManifest.modules.<class>`).
  mkModuleForComposition =
    {
      finalLib,
    }:
    let
      mkModuleClass =
        moduleClass:
        let
          mkModule = mkModuleClass moduleClass;
          closureArgs = {
            inherit mkModule;
            closure-lib = finalLib;
          };
        in
        freeformModule:
        (
          # Everything passed to mkModule takes the closure attrset as its first
          # arg list: `{ closure-lib, mkModule, ... }: <module>`.
          let
            # `moduleClass` is the registry key the module is given
            # for, which mkModules reads from the path of the entry
            # (`<dir>/<key>/<name>`). It need not be the class of the
            # module: caisson reads the registered configurations of
            # its flake-parts integration, of the class `flake`, under
            # the key `flake-parts` (`configs/flake-parts/<name>`).
            provenance =
              if requiresImport then
                "In module for the registry key `${moduleClass}` imported from `${builtins.toString freeformModule}`.\n"
              else
                "In module for the registry key `${moduleClass}`.\n";
            applyClosure =
              m:
              if builtins.isFunction m then
                applyToClosure {
                  kind = "module";
                  pattern = "{ closure-lib, mkModule, ... }";
                  inherit provenance;
                  returns = "the module";
                  closure = closureArgs;
                } m
              else
                builtins.throw ''
                  ${provenance}mkModule expects a module function taking the
                  closure attrset (`{ closure-lib, mkModule, ... }:`) as
                  its first arg list, but got a ${builtins.typeOf m}.${
                    if builtins.isAttrs m then
                      " An attribute set is\n"
                      + "taken only as a wrapper, with `_file` and a single entry in `imports`,\n"
                      + "whose entry gets the closure."
                    else
                      ""
                  }
                '';
            requiresImport = (builtins.isPath freeformModule) || (builtins.isString freeformModule);
          in
          if requiresImport then
            # `key` mirrors the module system's identity for path imports: the
            # same file passed through mkModule at two sites deduplicates
            # the same way importing the same path twice would.
            {
              _file = freeformModule;
              key = builtins.toString freeformModule;
              imports = [ (applyClosure (builtins.import freeformModule)) ];
            }
          else
            moduleMap applyClosure freeformModule
        );
    in
    mkModuleClass;

  # mkLib's signature is its pattern, with no `...`: a missing or
  # unexpected argument is Nix's error at the call site, naming
  # mkLib and pointing here.
  mkLib =
    {
      # The tree's dependencies, by name: each an attribute set with
      # an `outPath`, and optionally `pin`, the record of how it is
      # pinned, or a path or a string naming a store path, which has
      # no `pin`. Reading pin files into this shape is for a reader
      # outside caisson-core. The composition's overlays and modules
      # read these from the manifest of `closure-lib`; a composition
      # with no dependencies passes `dependencies = { };`.
      dependencies,
      # The identity of the tree being built: an attribute set with
      # `outPath`, `path`, and the source-info fields of the tree
      # (`rev`, `dirty` and the like); null for a composition that is
      # not a caisson top, a library composed inside a test or a check.
      # `outPath` is required and never null; it is checked when it is
      # read, since a flake's `self.outPath` cannot be read while the
      # flake's outputs are computed. `path` is the location of the tree as a path value, such as
      # `./.` at the call site, or null where the root names none. A
      # pin directory inside `outPath` or `path` is recorded relative
      # to the root.
      root ? null,
      # A function of the root's `path` that returns registry arguments
      # by name (`modules`, `configs`, `libOverlays`, `pkgOverlays`,
      # `evalDataDirs`, `sourceDirs`, `pkgSets`), such as
      # `caisson-core.defaultDirs`. Each of those arguments that the
      # call leaves out or passes as null takes the field of the same
      # name, and a field the result lacks gives no registration. A
      # field that names no registry argument is ignored.
      conventions ? null,
      # The project's name, e.g. "my-project": the name of the
      # parentless configuration and the namespace its overlays
      # contribute to the composed library.
      name ? null,
      # The platforms the tree builds on.
      systems ? null,
      # The tree's default source per ecosystem, by exact name: a
      # function of `dependencies` returning the source of each ecosystem,
      # `dependencies: { nixpkgs-lib = dependencies.nixpkgs; }`.
      defaultEcosystemSrc ? null,
      # The default updater of each dependency, the program on the
      # workstation that moves it to a newer revision, by dependency
      # name: `{ colmena = { updater = "tag"; args.pattern = "^v[0-9.]+$"; }; }`.
      # Plain data: an updater name and its arguments, strings, numbers
      # and booleans. A dependency with a `pin` it does not name moves
      # natively. A dependency without a `pin` takes no entry.
      upgrades ? null,
      # The projects whose registries merge into this one: a function
      # of `dependencies` returning each project by its name,
      # `dependencies: { inherit (dependencies) my-dep; }`.
      projects ? null,
      # `lib: { <class>.<name> = module; }`, given the bootstrap lib;
      # usually `lib: lib.caisson-core.mkModules ./modules`.
      modules ? null,
      # `lib: { <integration>.<name> = configuration; }`, given the bootstrap
      # lib; usually `lib: lib.caisson-core.mkModules ./configs`.
      configs ? null,
      # `lib: { <name> = overlay; }`, given the core lib, whose
      # `caisson-core.mkLibOverlay` makes an entry; usually
      # `lib: lib.caisson-core.mkLibOverlays ./lib-overlays`.
      libOverlays ? null,
      # `lib: [ <entry> ]`: which registered overlays apply to this
      # composition, given the core lib, whose manifest holds the
      # registry as `lib.caisson-core.libManifest.libOverlays.<name>`.
      # It replaces the default selection, the entries named `default`
      # (`default`, `<project>/default`). The entries of caisson-core
      # and the entries named `core` compose whatever it returns.
      libOverlayImports ? null,
      # `lib: [ <entry> ]`: registered overlays added to that
      # selection, whichever it is.
      extraLibOverlayImports ? null,
      # `lib: { <name> = entry; }`, given the bootstrap lib, whose
      # `caisson-core.mkPkgOverlay` makes an entry; usually
      # `lib: lib.caisson-core.mkPkgOverlays ./pkg-overlays`:
      # the package overlays this tree registers, keyed entries whose
      # `overlay` is an overlay of a package set. Nothing here applies
      # them; a
      # package set selects from the registry through pkgOverlaysFor.
      pkgOverlays ? null,
      # `lib: { <kind>.<name> = path; }`, given the bootstrap lib, whose
      # `caisson-core.mkEvalDataDir` makes an entry; usually
      # `lib: lib.caisson-core.mkEvalDataDirs ./eval-data-dirs`: the
      # directories that evaluation reads, such as the flake.lock a pin
      # reader reads, each the path itself, not a store copy.
      evalDataDirs ? null,
      # `lib: { <kind>.<name> = path; }`, given the bootstrap lib, whose
      # `caisson-core.mkSourceDir` makes an entry; usually
      # `lib: lib.caisson-core.mkSourceDirs ./source-dirs`: the
      # directories that end up in the store, such as the source of a
      # package, each copied to a separate store path.
      sourceDirs ? null,
      # `lib: { <name> = <package config evaluation>; }`, given the
      # registered lib: the package configs this tree declares, by config
      # name, each the evaluation an integration's constructor returns.
      # Nothing here interprets them; they are recorded in the full
      # manifest's `pkgSets`.
      pkgSets ? null,
    }@resolvedArgs:
    (
      let
        dependencies =
          if builtins.isAttrs resolvedArgs.dependencies then
            resolvedArgs.dependencies
          else
            builtins.throw ''
              mkLib expects `dependencies` to be an attribute set of pinned trees keyed
              by name, as a pin reader returns it, but got a ${builtins.typeOf resolvedArgs.dependencies}.
            '';

        rawRoot = resolvedArgs.root or null;
        # A root's `outPath` is refused when it is null. The check runs
        # where `outPath` is read, so the root of a flake, whose
        # `outPath` is `self.outPath`, is not read while the outputs
        # are computed.
        root =
          if rawRoot == null then
            null
          else if builtins.isAttrs rawRoot && rawRoot ? outPath then
            rawRoot
            // {
              outPath =
                if rawRoot.outPath == null then
                  builtins.throw ''
                    mkLib expects the `outPath` of `root` to be the location of the tree
                    being built, a path or a string, but got null. A root reader gives the
                    `outPath` of the tree it reads (`lib.caisson.roots.flake inputs ./.` in a
                    flake, `lib.caisson.roots.git ./.` in a git working tree).
                  ''
                else
                  rawRoot.outPath;
            }
          else
            builtins.throw ''
              mkLib expects `root` to be the identity of the tree being built, an
              attribute set with at least `outPath`, or null for a composition that
              is not a top, but got a
              ${if builtins.isAttrs rawRoot then "set without outPath" else builtins.typeOf rawRoot}.
            '';

        # The registry arguments that `conventions` gives for the root's
        # `path`, by name. A field is read with `or null`, so a field
        # that `conventions` does not give is no registration, and a
        # field that names no registry argument is never read.
        # `conventions` needs a root with a `path`, since the path is
        # what it reads the registrations under.
        rawConventions = resolvedArgs.conventions or null;
        conventionArgs =
          let
            rootReaders = "`lib.caisson.roots.flake inputs ./.` in a flake, `lib.caisson.roots.git ./.` in a git working tree";
            result = rawConventions root.path;
          in
          if rawConventions == null then
            { }
          else if !builtins.isFunction rawConventions then
            builtins.throw ''
              mkLib expects `conventions` to be a function of the root's path that
              returns the registry arguments by name, such as `defaultDirs`, but got a
              ${builtins.typeOf rawConventions}.
            ''
          else if root == null then
            builtins.throw ''
              mkLib was given `conventions` and no `root`. `conventions` reads the
              registrations under the root's `path`; pass a `root` that names it, as the
              root readers of caisson give one (${rootReaders}).
            ''
          else if (root.path or null) == null then
            builtins.throw ''
              mkLib was given `conventions` and a `root` whose `path` is null.
              `conventions` reads the registrations under the root's `path`; pass a
              `root` that names it, as the root readers of caisson give one
              (${rootReaders}).
            ''
          else if !builtins.isAttrs result then
            builtins.throw ''
              mkLib expects `conventions` to return the registry arguments as an
              attribute set, but it returned a ${builtins.typeOf result} for the root's
              path `${builtins.toString root.path}`.
            ''
          else
            result;

        # The dependencies as the record keeps them: a directory reader's pin
        # files are relative to the directory it read (`pin.dir`), and
        # the record states them relative to the root when the directory
        # lies inside the root's `path` or its `outPath`. A directory
        # outside both, or a composition with no root, keeps `pin.dir`.
        # A root that a reader fetched from a git working tree has the
        # directory in the working tree as its `path` and the fetched
        # copy as its `outPath`, such as the root `roots.git` of caisson
        # returns, and a directory inside either is stated relative to
        # the root. The root's `outPath` is read only for a dependency
        # with a `pin.dir` outside its `path`: at a flake caisson top
        # the root's out path is `self.outPath`, which the flake's
        # outputs cannot read while they are being computed.
        recordedDependencies =
          let
            relativeTo =
              prefix: dir:
              let
                d = builtins.toString dir;
                n = builtins.stringLength prefix;
              in
              if d == prefix then
                ""
              else if builtins.substring 0 (n + 1) d == prefix + "/" then
                builtins.substring (n + 1) (builtins.stringLength d) d
              else
                null;
            relativeToRoot =
              dir:
              let
                atPath = if (root.path or null) == null then null else relativeTo (builtins.toString root.path) dir;
              in
              if atPath == null then relativeTo (builtins.toString root.outPath) dir else atPath;
            record =
              dependency:
              let
                pin = dependency.pin or null;
                rel = if pin == null || !(pin ? dir) || root == null then null else relativeToRoot pin.dir;
              in
              if rel == null then
                dependency
              else
                dependency
                // {
                  pin = builtins.removeAttrs pin [ "dir" ] // {
                    files = builtins.mapAttrs (_: file: if rel == "" then file else rel + "/" + file) pin.files;
                  };
                };
            # A dependency with a `pin`, as every pin reader returns it,
            # carries its default updater under `upgrade`. A dependency
            # without a `pin` has no pin system to move it and is kept as
            # it is.
            #
            # A dependency a flake reader returns for an input declared
            # as a `follows` carries the path it follows as
            # `pin.follows`. Its tree is the tree of the input it lands
            # on, and it has no lock entry to move, so an `upgrades`
            # entry for it is refused. The refusal is raised where a
            # field of its `upgrade` is read: `pins.flake` reads
            # `pin.follows` from the lock in `self`, which the outputs of
            # a flake cannot read while they are being computed, so mkLib
            # does not read it when it checks `upgrades`. The names of
            # `upgrade` are fixed, as those of a `pin` are.
            withUpgrade =
              name: dependency:
              if pinned dependency then
                record dependency
                // {
                  upgrade =
                    if !(upgrades ? ${name}) then
                      nativeUpgrade
                    else
                      let
                        follows = dependency.pin.follows or null;
                        checked =
                          value:
                          if follows == null then
                            value
                          else
                            builtins.throw ''
                              mkLib: `upgrades` names `${name}`, which follows `${showFollows follows}`. An input
                              declared as a `follows` has the tree of the input it follows and no lock entry to
                              move, so it takes no default updater. The updater of the input it follows moves it.
                            '';
                      in
                      builtins.mapAttrs (_: checked) upgrades.${name};
                }
              else
                dependency;
            showFollows =
              follows:
              if builtins.isList follows then
                builtins.concatStringsSep "/" follows
              else
                builtins.toString follows;
          in
          builtins.mapAttrs withUpgrade dependencies;

        # Whether a dependency has a pin system to move it: an attribute
        # set with a `pin`. A bare path or string, or an attribute set
        # without a `pin`, has none.
        pinned = dependency: builtins.isAttrs dependency && (dependency.pin or null) != null;

        # The default updater of a pinned dependency `upgrades` does not
        # name: the pin system's updater, with no arguments and no
        # declaration.
        nativeUpgrade = {
          updater = "native";
          args = { };
          position = null;
        };

        # `upgrades` as the record keeps it, by dependency name: the
        # updater, its arguments (`{ }` where the entry leaves `args`
        # out), and the position of the entry in the mkLib call, or of
        # the `upgrades` attribute where the entry has none. The
        # updater is a program on the workstation and nothing in the
        # composition, so its name is a string and its arguments are
        # data: strings without a store path in them, numbers and
        # booleans. A function, a path, a derivation or a list could
        # carry code, or name a program to run, and is refused.
        rawUpgrades = resolvedArgs.upgrades or null;
        upgrades =
          let
            given' = if rawUpgrades == null then { } else rawUpgrades;
            names = builtins.attrNames given';
            known = builtins.attrNames dependencies;
            unknown = builtins.filter (name: !(dependencies ? ${name})) names;
            unpinned = builtins.filter (name: dependencies ? ${name} && !(pinned dependencies.${name})) names;
            quoted = list: builtins.concatStringsSep ", " (builtins.map (name: "`${name}`") list);
            # A file inside a source in the Nix store, relative to that
            # source (`flake.nix`); any other file as it is.
            inSource =
              file:
              let
                string = builtins.toString file;
                prefix = builtins.storeDir + "/";
                length = builtins.stringLength prefix;
                inside = builtins.match "[^/]*/(.*)" (
                  builtins.substring length (builtins.stringLength string) string
                );
              in
              if builtins.substring 0 length string == prefix && inside != null then
                builtins.head inside
              else
                string;
            positionOf =
              position:
              if position == null then
                null
              else
                {
                  project = projectOfFile {
                    inherit
                      root
                      name
                      projects
                      dependencies
                      ;
                  } position.file;
                  file = inSource position.file;
                  inherit (position) line;
                };
            attributePosition = builtins.unsafeGetAttrPos "upgrades" resolvedArgs;
            isData =
              value:
              builtins.isInt value
              || builtins.isFloat value
              || builtins.isBool value
              || (builtins.isString value && !(builtins.hasContext value));
            describe =
              value:
              let
                scalar = text: "${text} (${builtins.toJSON value})";
              in
              if builtins.isString value && builtins.hasContext value then
                "a string with a store path in it"
              else if value == "" then
                "an empty string"
              else if builtins.isString value then
                scalar "a string"
              else if builtins.isFunction value then
                "a function"
              else if builtins.isAttrs value && value.type or null == "derivation" then
                "a derivation"
              else if builtins.isAttrs value then
                "an attribute set"
              else if builtins.isInt value then
                scalar "an integer"
              else if builtins.isFloat value then
                scalar "a float"
              else if builtins.isBool value then
                scalar "a Boolean"
              else if value == null then
                "null"
              else
                "a ${builtins.typeOf value}";
            entryOf =
              name: entry:
              let
                what = "upgrades.${name}";
                extra = builtins.filter (key: key != "updater" && key != "args") (builtins.attrNames entry);
                args = entry.args or { };
                refused = builtins.filter (key: !(isData args.${key})) (builtins.attrNames args);
                entryPosition = builtins.unsafeGetAttrPos name given';
              in
              if !(builtins.isAttrs entry) then
                builtins.throw ''
                  mkLib: `${what}` is ${describe entry}. An entry of `upgrades` names a
                  default updater and its arguments: `{ updater = "tag"; args.pattern = "^v[0-9.]+$"; }`.
                ''
              else if extra != [ ] then
                builtins.throw ''
                  mkLib: `${what}` has ${quoted extra}. An entry of `upgrades` holds `updater` and
                  `args` and nothing else.
                ''
              else if !(entry ? updater) then
                builtins.throw ''
                  mkLib: `${what}` names no `updater`. An entry of `upgrades` names a default
                  updater and its arguments: `{ updater = "tag"; args.pattern = "^v[0-9.]+$"; }`.
                ''
              else if
                !(builtins.isString entry.updater) || builtins.hasContext entry.updater || entry.updater == ""
              then
                builtins.throw ''
                  mkLib: `${what}.updater` is ${describe entry.updater}. The updater is named by a
                  non-empty string, the name it is installed under on the workstation.
                ''
              else if !(builtins.isAttrs args) || args.type or null == "derivation" then
                builtins.throw ''
                  mkLib: `${what}.args` is ${describe args}. `args` is an attribute set of
                  the updater's arguments.
                ''
              else if refused != [ ] then
                builtins.throw ''
                  mkLib: `${what}.args` holds ${
                    builtins.concatStringsSep ", " (
                      builtins.map (key: "`${key}` (${describe args.${key}})") refused
                    )
                  }. An updater argument is data: a string without a store path in it,
                  a number or a boolean. A function, a path, a derivation or a list
                  could carry code for the workstation to run, and the composition
                  supplies none.
                ''
              else
                {
                  inherit (entry) updater;
                  inherit args;
                  position = positionOf (if entryPosition != null then entryPosition else attributePosition);
                };
          in
          if !(builtins.isAttrs given') then
            builtins.throw ''
              mkLib expects `upgrades` to be an attribute set of default updaters keyed by
              dependency name, `{ colmena = { updater = "tag"; args.pattern = "^v[0-9.]+$"; }; }`,
              but got a ${builtins.typeOf given'}.
            ''
          else if unknown != [ ] then
            builtins.throw ''
              mkLib: `upgrades` names ${quoted unknown}, which ${
                if builtins.length unknown == 1 then "is not a dependency" else "are not dependencies"
              } of this composition. ${
                if known == [ ] then
                  "No dependencies are passed to mkLib."
                else
                  "The dependencies passed to mkLib are ${quoted known}."
              }
            ''
          else if unpinned != [ ] then
            builtins.throw ''
              mkLib: `upgrades` names ${quoted unpinned}, given in `dependencies` without a
              `pin`, so no pin system moves ${if builtins.length unpinned == 1 then "it" else "them"}. A dependency
              that a pin reader returns has a `pin`; a bare path or string, or an attribute
              set without a `pin`, has none.
            ''
          else
            builtins.mapAttrs entryOf given';

        # The elements of the list `list` that `accepts` refuses, each
        # written as its index and its type, for a message. Null when
        # `accepts` refuses none.
        refusedElements =
          accepts: list:
          let
            refused = builtins.filter (i: !(accepts (builtins.elemAt list i))) (
              builtins.genList (i: i) (builtins.length list)
            );
          in
          if refused == [ ] then
            null
          else
            builtins.concatStringsSep ", " (
              builtins.map (
                i: "index ${builtins.toString i} has type ${builtins.typeOf (builtins.elemAt list i)}"
              ) refused
            );

        # An optional argument left out, or passed as null, takes its
        # default.
        given =
          name: default:
          let
            value = resolvedArgs.${name} or null;
          in
          if value == null then default else value;

        # A registry argument left out, or passed as null, takes the
        # field of the same name that `conventions` gives, and its
        # default where `conventions` gives none or is not passed.
        conventional =
          name: default:
          let
            value = resolvedArgs.${name} or null;
            convention = conventionArgs.${name} or null;
          in
          if value != null then
            value
          else if convention != null then
            convention
          else
            default;

        # A registry argument as a refusal names it: the field of
        # `conventions` where the call left the argument out and
        # `conventions` gave it, and the argument otherwise.
        registryArgument =
          name:
          if (resolvedArgs.${name} or null) == null && (conventionArgs.${name} or null) != null then
            "the `${name}` field that `conventions` returns"
          else
            "`${name}`";

        rawModules = conventional "modules" (_lib: { });
        rawConfigs = conventional "configs" (_lib: { });
        rawLibOverlays = conventional "libOverlays" (_lib: { });
        rawPkgOverlays = conventional "pkgOverlays" (_lib: { });
        rawPkgSets = conventional "pkgSets" (_lib: { });
        rawEvalDataDirs = conventional "evalDataDirs" (_lib: { });
        rawSourceDirs = conventional "sourceDirs" (_lib: { });
        rawLibOverlayImports = given "libOverlayImports" (
          lib: builtins.map (name: lib.caisson-core.libManifest.libOverlays.${name}) defaultNames
        );
        rawExtraLibOverlayImports = given "extraLibOverlayImports" (_lib: [ ]);
        rawEcosystems = given "defaultEcosystemSrc" (_sources: { });
        rawProjects = given "projects" (_dependencies: { });
        rawSystems = resolvedArgs.systems or null;
        rawName = resolvedArgs.name or null;

        # The platforms the tree builds on, declared here and
        # read from the manifest by whatever needs a system list
        # before any evaluation names a host platform. Null when the
        # composition declares none.
        systems =
          let
            refused = refusedElements builtins.isString rawSystems;
          in
          if rawSystems == null then
            rawSystems
          else if !(builtins.isList rawSystems) then
            builtins.throw ''
              mkLib expects `systems` to be a list of system strings (e.g.
              `[ "x86_64-linux" ]`), but got a ${builtins.typeOf rawSystems}.
            ''
          else if refused != null then
            builtins.throw ''
              mkLib expects `systems` to be a list of system strings (e.g.
              `[ "x86_64-linux" ]`), but it holds elements that are not strings:
              ${refused}.
            ''
          else
            rawSystems;

        # The project's name: the name the tree holds for itself,
        # declared here and read from the manifest. A
        # configuration no parent declares takes it as its name, since
        # a name is otherwise the attribute a parent declares a child
        # under and a parentless evaluation has no such attribute, and
        # the project's overlays contribute to the composed library
        # under it. Null when the composition declares none, which
        # leaves such a configuration unnamed.
        name =
          if rawName == null then
            rawName
          else if !builtins.isString rawName then
            builtins.throw ''
              mkLib expects `name` to be the string naming the project, which is
              also the namespace it contributes to the composed library (e.g.
              `"my-project"`, read as `lib.my-project`), but got a ${builtins.typeOf rawName}.
            ''
          else if projectNameProblems rawName != [ ] then
            builtins.throw ''
              mkLib: `name` is ${builtins.toJSON rawName}, which cannot name a project.
              ${builtins.concatStringsSep "\n" (projectNameProblems rawName)}
            ''
          else
            rawName;

        # Consumed projects: whole upstream contributions, registered
        # as units, selected from the dependencies by the function
        # `projects`. A project is the value that function returns for
        # it: a dependency a flake pin reader returns is the flake
        # itself, outputs included, and the function imports a source
        # tree a pin tool fetched (`import dependencies.my-dep`), whose
        # default.nix returns the project's caisson top. What a
        # project contributes is its `libOverlays`, its `pkgOverlays`,
        # its class-keyed `modules` dictionaries, and its kind-keyed
        # `evalDataDirs` and `sourceDirs` dictionaries, which
        # `contributionOf` below finds in the project; the shape is
        # assumed rather than checked (producers validate their
        # exports). The project's overlays join the registered
        # dictionary and its modules join the registry under
        # `<project>/<name>`, as do its data directories under each
        # kind, so the existing selections keep per-item choice:
        # libOverlayImports decides which overlays apply here, and the
        # class registry's selection at each use site decides which
        # modules load.
        projects =
          if builtins.isFunction rawProjects then
            let
              selected = rawProjects dependencies;
              refused = builtins.filter (projectName: projectNameProblems projectName != [ ]) (
                builtins.attrNames selected
              );
              first = builtins.head refused;
            in
            if !builtins.isAttrs selected then
              builtins.throw ''
                mkLib expects `projects` to return an attribute set of the consumed
                projects keyed by project name, but it returned a ${builtins.typeOf selected}.
              ''
            else if refused != [ ] then
              builtins.throw ''
                mkLib: `projects` returns a project named ${builtins.toJSON first}, which cannot name a project.
                ${builtins.concatStringsSep "\n" (projectNameProblems first)}
              ''
            else
              sharingNoProjectKey selected
          else
            builtins.throw ''
              mkLib expects `projects` to be a function of `dependencies` returning
              the consumed projects keyed by project name,
              `dependencies: { inherit (dependencies) my-dep; }`, but got a
              ${builtins.typeOf rawProjects}.
            '';

        # The consumed projects, refused when two of them, or one of them
        # and this project, would key their modules by the same project.
        #
        # A module of the registry is keyed
        # `modules.<class>.<name>@<project>`, and the module it wraps is
        # keyed `registered.modules.<class>.<name>@<project>` by the
        # project that registered it, whichever project re-exports it. The
        # module system imports the modules of one key once and drops
        # the others. The project of a listed project's modules is the
        # name its manifest declares, or the name it is listed under where
        # it declares none. The project of this composition's modules is
        # its `name`.
        #
        # So two listed projects with the same project name are refused,
        # unless they are the same project: both have a source, the
        # `root` of the manifest or the `outPath` of the project, and the
        # sources are the same. The modules of the same project listed
        # under two names share their keys, and each is imported once. A
        # listed project with the project name of this composition is
        # refused whatever its source, since a composition does not list
        # itself. A project that a listed project lists is not checked
        # here: a listed project closes over the dependencies it pins, and
        # a project of the same name at another revision is the same
        # project, whose modules share their keys.
        #
        # A project that declares no name, listed under two names from
        # the same source, is refused too. Its modules would take one key
        # for each name it is listed under, and an entry selected under
        # both names would be imported twice.
        sharingNoProjectKey =
          selected:
          let
            listed = builtins.attrNames selected;
            entryOf =
              listedAs:
              let
                project = selected.${listedAs};
                manifest = manifestOf project;
                declared = manifest != null && manifest ? name;
                root = if manifest == null then null else manifest.root or null;
              in
              {
                inherit listedAs declared;
                key = if declared then manifest.name else listedAs;
                source =
                  if root != null then
                    builtins.toString root.outPath
                  else if builtins.isAttrs project && project ? outPath then
                    builtins.toString project.outPath
                  else
                    null;
              };
            entries = builtins.map entryOf listed;
            keys = builtins.foldl' (acc: key: if builtins.elem key acc then acc else acc ++ [ key ]) [ ] (
              builtins.map (entry: entry.key) entries
            );
            sharing = key: builtins.filter (entry: entry.key == key) entries;
            oneProject =
              group:
              let
                source = (builtins.head group).source;
              in
              source != null && builtins.all (entry: entry.source == source) group;
            clashes = builtins.filter (key: !oneProject (sharing key)) (
              builtins.filter (key: builtins.length (sharing key) > 1) keys
            );
            withThisName = if name == null then [ ] else sharing name;
            unnamedFrom =
              source: builtins.filter (entry: !entry.declared && entry.source == source) entries;
            unnamedTwice = builtins.filter (entry: builtins.length (unnamedFrom entry.source) > 1) (
              builtins.filter (entry: !entry.declared && entry.source != null) entries
            );
            describe =
              entry:
              if entry.declared then
                "- `${entry.listedAs}`, which declares the name ${builtins.toJSON entry.key}"
              else
                "- `${entry.listedAs}`, which declares no name and so is keyed by the name it is listed under";
            listOf = group: builtins.concatStringsSep "\n" (builtins.map describe group);
            explanation = ''
              A module of the registry is keyed `modules.<class>.<name>@<project>`, and
              the module it wraps `registered.modules.<class>.<name>@<project>`. The
              module system imports one module of a key and drops the others, so the
              modules of one project would replace those of the other.'';
          in
          if withThisName != [ ] then
            builtins.throw ''
              mkLib: `name` is ${builtins.toJSON name}, and `projects` lists a project that
              would key its modules by the same project ${builtins.toJSON name}:
              ${listOf withThisName}
              ${explanation}
              Rename this project, or give the listed project another name.
            ''
          else if clashes != [ ] then
            let
              key = builtins.head clashes;
            in
            builtins.throw ''
              mkLib: `projects` lists projects that would key their modules by the same
              project ${builtins.toJSON key}, and they are not the same project:
              ${listOf (sharing key)}
              ${explanation}
              Projects listed under several names are one project when each has a
              source, the `root` of its manifest or its `outPath`, and the sources are
              the same. Rename one of the projects, or list one of them.
            ''
          else if unnamedTwice != [ ] then
            let
              group = unnamedFrom (builtins.head unnamedTwice).source;
            in
            builtins.throw ''
              mkLib: `projects` lists one project, from the source
              ${(builtins.head group).source}, under several names, and it declares no name:
              ${builtins.concatStringsSep "\n" (builtins.map (entry: "- `${entry.listedAs}`") group)}
              A project that declares no name keys its modules by the name it is listed
              under, so each of its modules would take one key for each of these names.
              The module system imports a module once for each key, so an entry selected
              under two of these names would be imported twice.
              Give the project a `name` in its `mkLib`, or list it once.
            ''
          else
            selected;

        prefixNames =
          projectName: attrs:
          builtins.listToAttrs (
            builtins.map (n: {
              name = "${projectName}/${n}";
              value = attrs.${n};
            }) (builtins.attrNames attrs)
          );

        # What a project contributes: its lib overlays, its package
        # overlays, its modules by class, and its data directories by
        # kind.
        #
        # A project that is built with caisson carries a manifest,
        # which `manifestOf` finds. The manifest of its top
        # configuration holds what the project exports, as
        # `outputs.exports`: the entries its `exported` selectors
        # chose. That is what is read, and the other attributes of the
        # project are ignored. A flake built with caisson can therefore
        # export an entry to the flakes that list it in `projects`
        # without publishing that entry as a flake output.
        #
        # A project with no such manifest is read as an attribute set
        # that holds `libOverlays`, `pkgOverlays`, `modules`,
        # `evalDataDirs` and `sourceDirs` itself. A project with none of
        # them is refused, since it would contribute nothing.
        contributionOf =
          projectName:
          let
            project = projects.${projectName};
            manifest = manifestOf project;
          in
          if manifest != null && (manifest.outputs or { }) ? exports then
            manifest.outputs.exports
          else if
            builtins.isAttrs project
            && (
              project ? libOverlays
              || project ? pkgOverlays
              || project ? modules
              || project ? evalDataDirs
              || project ? sourceDirs
            )
          then
            project
          else
            builtins.throw ''
              mkLib: the project `${projectName}` carries no caisson manifest that exports
              entries, and none of `libOverlays`, `pkgOverlays`, `modules`, `evalDataDirs`,
              and `sourceDirs`. It would contribute nothing. A source tree that a pin tool
              fetched, such as a pin that `pins.npins` reads, is the project once its
              default.nix is imported: `${projectName} = import dependencies.${projectName};`.
            '';

        # What consumed projects contribute to an overlay registry, for
        # the lib overlays and the package overlays alike: each entry
        # under `<project>/<name>`, keyed so, with the keys and names
        # its imports carry renamed by `projectKey`. An entry that
        # imports its neighbour therefore meets the neighbour in this
        # registry. Each entry records the project that contributed
        # it in `project`. An entry is read when it is selected or
        # exported, and an error it raises then names the entry and the
        # project (`readingEntry`).
        contributedOverlays =
          what: argument:
          builtins.foldl' (
            acc: projectName:
            let
              contributed =
                entry:
                entry
                // {
                  project = projectName;
                  imports = builtins.map (imported: if builtins.isString imported then imported else contributed imported) (
                    entry.imports or [ ]
                  );
                };
            in
            acc
            // builtins.mapAttrs (
              prefixed: entry:
              contributed (
                rekeyEntry (projectKey projectName) prefixed (
                  readingEntry "the ${what} `${prefixed}`, which the project `${projectName}` exports" entry
                )
              )
            ) (prefixNames projectName ((contributionOf projectName).${argument} or { }))
          ) { } (builtins.attrNames projects);
        projectLibOverlays = contributedOverlays "lib overlay" "libOverlays";
        projectPkgOverlays = contributedOverlays "package overlay" "pkgOverlays";

        # An entry of a registry, read with `what` naming it in the
        # context of an error that reading it raises.
        readingEntry = what: entry: builtins.addErrorContext "while reading ${what}" entry;

        # The project an entry of a registry came from, by name, for the
        # lib overlays and the package overlays: null for a local
        # registration, the name of the project for a contributed entry.
        # It is read from the names alone, so an export selector that
        # keeps the local entries reads no entry.
        contributedProjects =
          argument:
          builtins.foldl' (
            acc: projectName:
            acc
            // builtins.mapAttrs (_: _: projectName) (
              prefixNames projectName ((contributionOf projectName).${argument} or { })
            )
          ) { } (builtins.attrNames projects);

        # What the tree registers itself, for either registry: each
        # entry keyed by its name, with `project` null. An entry among
        # its imports keeps the project it carried, if any.
        localOverlays =
          what: entries:
          let
            carried =
              entry:
              entry
              // {
                project = entry.project or null;
                imports = builtins.map (imported: if builtins.isString imported then imported else carried imported) (
                  entry.imports or [ ]
                );
              };
          in
          builtins.mapAttrs (
            entryName: entry:
            carried (
              rekeyEntry (key: key) entryName (
                readingEntry "the ${what} `${entryName}`, which ${
                  if name == null then "this composition" else "the project `${name}`"
                } registers" entry
              )
            )
            // {
              project = null;
            }
          ) entries;

        # The groups a project contributes to a registry keyed by a
        # group and then a name, `argument` of its contribution, checked
        # to be an attribute set of groups, each an attribute set. A
        # group is checked when it is read.
        groupedContribution =
          argument: projectName:
          let
            grouped = (contributionOf projectName).${argument} or { };
            group = if argument == "modules" then "class" else "kind";
            example = if argument == "modules" then "./module.nix" else "./dir";
          in
          if builtins.isAttrs grouped then
            builtins.mapAttrs (
              groupName: entries:
              if builtins.isAttrs entries then
                entries
              else
                builtins.throw ''
                  mkLib: the project `${projectName}` contributes the ${group} `${groupName}` of
                  `${argument}`, and it is ${describeDataDir entries}. Each ${group} of
                  `${argument}` is an attribute set of entries by name, such as
                  `${argument}.${groupName}.<name> = ${example};`.
                ''
            ) grouped
          else
            builtins.throw ''
              mkLib: the project `${projectName}` contributes `${argument}` as
              ${describeDataDir grouped}. A project's `${argument}` is an attribute set
              of entries keyed by ${group} and then name, such as
              `${argument}.<${group}>.<name> = ${example};`.
            '';

        # What consumed projects contribute to a registry keyed by a
        # group and then a name, `argument` of each contribution: the
        # modules by class, and the data directories by kind. Each entry
        # is under `<group>.<project>/<name>`.
        contributedByGroup =
          argument:
          builtins.foldl' (
            acc: projectName:
            let
              grouped = groupedContribution argument projectName;
            in
            acc
            // builtins.listToAttrs (
              builtins.map (group: {
                name = group;
                value = (acc.${group} or { }) // prefixNames projectName grouped.${group};
              }) (builtins.attrNames grouped)
            )
          ) { } (builtins.attrNames projects);

        # The project each contributed entry of such a registry came
        # from, keyed like the registry (`<group>.<project>/<name>`). A
        # module value is a function, a path or an attrset, and a data
        # directory is a path or, for a source directory, a store path
        # string with context, so neither can hold the origin as a field
        # the way an overlay entry holds `project`, and wrapping a module
        # would change the module the registry and the exports hand out
        # (its key, its definition locations, what `disabledModules`
        # names); the origin sits beside the registry instead.
        contributedProjectsByGroup =
          argument:
          builtins.foldl' (
            acc: projectName:
            let
              grouped = groupedContribution argument projectName;
            in
            acc
            // builtins.listToAttrs (
              builtins.map (group: {
                name = group;
                value =
                  (acc.${group} or { })
                  // builtins.mapAttrs (_: _: projectName) (prefixNames projectName grouped.${group});
              }) (builtins.attrNames grouped)
            )
          ) { } (builtins.attrNames projects);

        # A registry keyed by a group and then a name: the contributed
        # entries with the local registrations on top, a local name
        # winning a collision within its group.
        registeredByGroup =
          contributed: local:
          contributed
          // builtins.listToAttrs (
            builtins.map (group: {
              name = group;
              value = (contributed.${group} or { }) // local.${group};
            }) (builtins.attrNames local)
          );

        # Beside such a registry, per group and name, the project an
        # entry came from: null for a local registration (including a
        # registration that shadows a project's entry of the same name),
        # the project's name otherwise. An export selector keeps the
        # local entries with a filter on this.
        registeredProjectsByGroup =
          contributedProjects: local:
          contributedProjects
          // builtins.listToAttrs (
            builtins.map (group: {
              name = group;
              value = (contributedProjects.${group} or { }) // builtins.mapAttrs (_: _: null) local.${group};
            }) (builtins.attrNames local)
          );

        projectModules = contributedByGroup "modules";
        projectModuleProjects = contributedProjectsByGroup "modules";

        # Declared ecosystem sources: mkLib-time facts, captured in the
        # manifest for the layered resolution higher layers perform
        # (explicit argument, then these declarations, then the pinned
        # source with exactly the declared name). The declaration is a
        # selection from the tree's dependencies, so every source a
        # tree uses is one it pins; the manifest holds what it
        # selected, by ecosystem. Nothing here interprets them.
        defaultEcosystemSrc =
          if builtins.isFunction rawEcosystems then
            let
              selected = rawEcosystems dependencies;
            in
            if builtins.isAttrs selected then
              selected
            else
              builtins.throw ''
                mkLib expects `defaultEcosystemSrc` to return an attribute set of
                ecosystem sources keyed by their exact names, but it returned a
                ${builtins.typeOf selected}.
              ''
          else
            builtins.throw ''
              mkLib expects `defaultEcosystemSrc` to be a function of `dependencies`
              returning the source of each ecosystem by its exact name,
              `dependencies: { nixpkgs-lib = dependencies.nixpkgs; }`, but got a
              ${builtins.typeOf rawEcosystems}.
            '';

        # The name of the pinned source `defaultEcosystemSrc` selects
        # for each ecosystem, or null where it returns a value it built
        # in another way. An ecosystem whose entry is null is left out,
        # since that entry gives no source. Each name is read from the
        # selection applied to the dependencies tagged with their names
        # (source-names.nix), so recording the names forces no
        # dependency the selection does not read.
        defaultEcosystemSrcNames =
          let
            names = builtins.import ../resolve/source-names.nix;
            selected = rawEcosystems (names.tagged dependencies);
          in
          builtins.mapAttrs (_: names.nameOf) (
            builtins.removeAttrs selected (
              builtins.filter (name: selected.${name} == null) (builtins.attrNames selected)
            )
          );

        # `modules` and `configs` are functions of the bootstrap lib: the
        # selected entries are in it, the module registrations are not.
        modules =
          if builtins.isFunction rawModules then
            checkedByRegistryKey "modules" "modules" "class" (rawModules bootstrapLib)
          else
            builtins.throw ''
              mkLib expects ${registryArgument "modules"} to be a function taking the bootstrap
              library (`lib: { ... }`), usually
              `lib: lib.caisson-core.mkModules ./modules`, but got a
              ${builtins.typeOf rawModules}. Take the argument and ignore it
              (`_lib: { ... }`) if you do not need it.
            '';
        # A value given where a data directory registry holds a kind or
        # an entry, as the messages name it.
        describeDataDir =
          value:
          if builtins.isString value && builtins.hasContext value then
            "a string with store-path context"
          else if builtins.isString value then
            "a string without context (${builtins.toJSON value})"
          else if builtins.isPath value then
            "a path"
          else if builtins.isFunction value then
            "a function"
          else if builtins.isAttrs value then
            "an attribute set"
          else if builtins.isList value then
            "a list"
          else if builtins.isInt value then
            "an integer (${builtins.toJSON value})"
          else if builtins.isFloat value then
            "a float (${builtins.toJSON value})"
          else if builtins.isBool value then
            "a Boolean (${builtins.toJSON value})"
          else
            "null";

        # The data directory registrations of the argument `argument`,
        # checked to be a function of the bootstrap lib, which carries
        # the entry constructors as `caisson-core.mkEvalDataDir` and
        # `caisson-core.mkSourceDir`, that returns an attribute set of
        # kinds, each an attribute set. `constructor` is the entry
        # constructor of the registry, which the messages suggest. A
        # kind is checked when it is read.
        checkedDataDirsArgument =
          argument: constructor: raw: usual:
          if builtins.isFunction raw then
            let
              registered = raw bootstrapLib;
            in
            if builtins.isAttrs registered then
              builtins.mapAttrs (
                kind: entries:
                if builtins.isAttrs entries then
                  entries
                else
                  builtins.throw ''
                    mkLib expects each kind of ${registryArgument argument} to be an attribute set of
                    directories by name, but the kind `${kind}` is ${describeDataDir entries}.
                    Register each directory of the kind under its name, such as
                    `${kind}.<name> = lib.caisson-core.${constructor} ./dir;`.
                  ''
              ) registered
            else
              builtins.throw ''
                mkLib expects ${registryArgument argument} to return an attribute set of directories
                keyed by kind and then name (`{ <kind>.<name> = path; }`), but it
                returned a ${builtins.typeOf registered}.
              ''
          else
            builtins.throw ''
              mkLib expects ${registryArgument argument} to be a function that takes the bootstrap
              library and returns directories by kind and then name
              (`lib: { <kind>.<name> = path; }`), usually `${usual}`, but got a
              ${builtins.typeOf raw}. A directory registered by hand is made with
              the entry constructor the library carries, such as
              `lib: { <kind>.<name> = lib.caisson-core.${constructor} ./dir; }`.
            '';
        localEvalDataDirs =
          checkedDataDirsArgument "evalDataDirs" "mkEvalDataDir" rawEvalDataDirs
            "lib: lib.caisson-core.mkEvalDataDirs ./eval-data-dirs";
        localSourceDirs =
          checkedDataDirsArgument "sourceDirs" "mkSourceDir" rawSourceDirs
            "lib: lib.caisson-core.mkSourceDirs ./source-dirs";

        # A data directory registry with each entry checked when it is
        # read: a path, or a string with store-path context, which is
        # what the entry constructors return. A string without context
        # may name a store path that is not in the store, or a file
        # outside it, and anything else is no directory.
        checkedDataDirs =
          argument: constructor:
          builtins.mapAttrs (
            kind:
            builtins.mapAttrs (
              name: entry:
              if builtins.isPath entry || (builtins.isString entry && builtins.hasContext entry) then
                entry
              else
                builtins.throw ''
                  mkLib expects each entry of `${argument}` to be a path, or a string with
                  store-path context such as `lib.caisson-core.mkSourceDir` returns, but
                  `${kind}.${name}` is ${describeDataDir entry}. Make the entry
                  with the entry constructor of `${argument}`:
                  `${kind}.${name} = lib.caisson-core.${constructor} ./dir;`.
                ''
            )
          );

        # Returns the registrations that the `modules` or `configs`
        # function returned, after checking that they are an attribute
        # set keyed by registry key, each an attribute set. `argument`
        # names the argument in the messages, and `what` names its
        # entries. `group` names its registry keys, which are the class
        # of a module or the integration of a configuration. A registry
        # key is checked when it is read.
        checkedByRegistryKey =
          argument: what: group: registered:
          if builtins.isAttrs registered then
            builtins.mapAttrs (
              key: entries:
              if builtins.isAttrs entries then
                entries
              else
                builtins.throw ''
                  mkLib expects each ${group} of ${registryArgument argument} to be an attribute set of
                  ${what} by name, but the ${group} `${key}` is ${describeDataDir entries}.
                  Register each of its ${what} under its name, such as
                  `${key}.<name> = ./module.nix;`.
                ''
            ) registered
          else
            builtins.throw ''
              mkLib expects ${registryArgument argument} to return an attribute set of ${what}
              keyed by ${group} and then name (`{ <${group}>.<name> = ./module.nix; }`), but it
              returned a ${builtins.typeOf registered}.
            '';

        # Returns the registrations that the `libOverlays` or
        # `pkgOverlays` function returned, after checking that they are
        # an attribute set of entries by name. An entry is an attribute
        # set with `overlay`, which is how the composition recognizes
        # one. `what` names the kind of overlay, and `constructor` is
        # the entry constructor of the registry, which the messages
        # suggest. An entry is checked when it is read.
        checkedOverlays =
          argument: what: constructor: registered:
          if builtins.isAttrs registered then
            builtins.mapAttrs (
              entryName: entry:
              if builtins.isAttrs entry && entry ? overlay then
                entry
              else
                builtins.throw ''
                  mkLib expects each entry of ${registryArgument argument} to be a ${what} entry,
                  an `{ imports ? [ ], overlay }` attribute set such as
                  `lib.caisson-core.${constructor}` returns, but `${entryName}` is ${
                    if builtins.isAttrs entry then "an attribute set without `overlay`" else describeDataDir entry
                  }.
                  Make the entry with the entry constructor of ${registryArgument argument}:
                  `${entryName} = lib.caisson-core.${constructor} ./x;`.
                ''
            ) registered
          else
            builtins.throw ''
              mkLib expects ${registryArgument argument} to return an attribute set of ${what}
              entries keyed by name (`{ <name> = lib.caisson-core.${constructor} ./x; }`),
              but it returned a ${builtins.typeOf registered}.
            '';

        # The data directory registries: consumed projects' entries
        # under `<kind>.<project>/<name>`, then the local registrations,
        # with the project of each entry beside them, as the module
        # registry keeps them.
        registeredEvalDataDirs = checkedDataDirs "evalDataDirs" "mkEvalDataDir" (
          registeredByGroup (contributedByGroup "evalDataDirs") localEvalDataDirs
        );
        registeredEvalDataDirProjects = registeredProjectsByGroup (contributedProjectsByGroup "evalDataDirs") localEvalDataDirs;
        registeredSourceDirs = checkedDataDirs "sourceDirs" "mkSourceDir" (
          registeredByGroup (contributedByGroup "sourceDirs") localSourceDirs
        );
        registeredSourceDirProjects = registeredProjectsByGroup (contributedProjectsByGroup "sourceDirs") localSourceDirs;

        # The configurations of this tree, keyed by integration then
        # name (`configs/<integration>/<name>` on disk): the modules a top
        # evaluates and the child configurations a configuration evaluates,
        # referenced by name rather than by path. Local registrations
        # only; consumed projects contribute none.
        configs =
          if builtins.isFunction rawConfigs then
            checkedByRegistryKey "configs" "configurations" "integration" (rawConfigs bootstrapLib)
          else
            builtins.throw ''
              mkLib expects ${registryArgument "configs"} to be a function taking the bootstrap
              library (`lib: { ... }`), usually
              `lib: lib.caisson-core.mkModules ./configs`, but got a
              ${builtins.typeOf rawConfigs}. Take the argument and ignore it
              (`_lib: { ... }`) if you do not need it.
            '';
        # The lib overlay registrations, from the core lib, which
        # carries the entry constructor as `caisson-core.mkLibOverlay`.
        libOverlays =
          if builtins.isFunction rawLibOverlays then
            checkedOverlays "libOverlays" "lib overlay" "mkLibOverlay" (rawLibOverlays coreLib)
          else
            builtins.throw ''
              mkLib expects ${registryArgument "libOverlays"} to be a function taking the core
              library (`lib: { <name> = lib.caisson-core.mkLibOverlay ./x; }`),
              usually `lib: lib.caisson-core.mkLibOverlays ./lib-overlays`, but got a
              ${builtins.typeOf rawLibOverlays}. Take the argument and ignore it
              (`_lib: { ... }`) if you only register already-built overlays.
            '';

        # The package overlay registrations, from the bootstrap lib,
        # which carries the entry constructor as
        # `caisson-core.mkPkgOverlay`.
        localPkgOverlays =
          if builtins.isFunction rawPkgOverlays then
            checkedOverlays "pkgOverlays" "package overlay" "mkPkgOverlay" (rawPkgOverlays bootstrapLib)
          else
            builtins.throw ''
              mkLib expects ${registryArgument "pkgOverlays"} to be a function taking the bootstrap
              library (`lib: { <name> = lib.caisson-core.mkPkgOverlay ./x; }`),
              usually `lib: lib.caisson-core.mkPkgOverlays ./pkg-overlays`, but got a
              ${builtins.typeOf rawPkgOverlays}.
            '';

        # The package overlay registry: consumed projects' entries, then
        # the local registrations, a local name winning a collision,
        # linked as the lib overlay registry is. An entry's key is its
        # registry name. Every entry records where it came from in
        # `project`: null for a local registration, the project's name
        # for a contributed entry, so an export selector can keep the
        # local entries alone with a filter on that field.
        # `pkgOverlayProjects` holds the same by name, beside the
        # registry.
        registeredPkgOverlays = linkRegistry "package overlay" (
          projectPkgOverlays // localOverlays "package overlay" localPkgOverlays
        );
        registeredPkgOverlayProjects =
          contributedProjects "pkgOverlays" // builtins.mapAttrs (_: _: null) localPkgOverlays;

        # The same construction as the composition's
        # `caisson-core.mkLibOverlay`, bound before the fixpoint
        # exists: the registered overlay set is what the fixpoint is
        # built from, so it cannot be read back out of it.
        mkLibOverlayHere = mkLibOverlayFor {
          extraOverlayClosure = {
            closure-lib = finalLib;
            mkModule = finalLib.caisson-core.mkModule;
          };
        };

        # caisson-core's entries, bound to this composition.
        coreOverlays = coreEntries {
          inherit dependencies defaultEcosystemSrc;
        };

        # The registry: the forced entries of caisson-core,
        # then consumed projects' overlays, then the local
        # registrations, prefixed names beside short names; a later
        # registration wins a name collision, so a local registration
        # beats a project's registration and either beats a forced
        # entry. A registered overlay's compose key is its registry
        # name here, whatever
        # key it carried from the tree that built it (two projects may
        # each export a `default`), and an entry imported under a
        # registered name is read from the registry, so registering
        # under a name replaces the entry of that key wherever it is
        # composed.
        #
        # Every entry records where it came from in `project`: the
        # consumed project's name for a contributed entry, null for a
        # local registration, and `caisson-core` for the entries
        # caisson-core publishes into every composition, which this
        # composition did not register either. An export selector keeps
        # the local entries with a filter on `project == null`.
        # `libOverlayProjects` holds the same by name, beside the
        # registry.
        registeredLibOverlays = linkRegistry "lib overlay" (
          builtins.mapAttrs (name: entry: rekeyEntry (key: key) name entry) forcedLibOverlays
          // projectLibOverlays
          // localOverlays "lib overlay" libOverlays
        );
        registeredLibOverlayProjects =
          builtins.mapAttrs (_: _: "caisson-core") forcedLibOverlays
          // contributedProjects "libOverlays"
          // builtins.mapAttrs (_: _: null) libOverlays;

        # caisson-core's forced entries as the core stage composes them:
        # the entries it ships, whatever the registry holds under their
        # keys. The
        # registry is grafted onto the core lib and so cannot change it;
        # a same-key registration replaces a forced entry from the
        # bootstrap stage on.
        forcedLibOverlays = builtins.mapAttrs (
          name: overlay:
          overlay
          // {
            key = name;
            project = "caisson-core";
          }
        ) coreOverlays;

        # The selection: caisson-core's entries are always composed and
        # first, then the entries named `core`, then what
        # `libOverlayImports` selects, given the core lib. The registry
        # names `core` and `default` carry meaning, for this composition
        # and for every project it lists alike: the entry named `core` (`core`,
        # `<project>/core`) is composed whatever the selection, and the
        # entry named `default` (`default`, `<project>/default`) is the
        # default selection. Every other entry is composed when a
        # selection names it, or when a composed entry imports it.
        # The entries of the listed projects come before the entry the
        # composition registers, which therefore layers over them.
        # `compose` deduplicates by key, so an entry imported twice, or
        # a forced entry named again, composes once.
        coreNames = builtins.attrNames coreOverlays;
        meaningfulNames =
          name:
          builtins.filter (registered: registeredLibOverlays ? ${registered}) (
            namedKeys { inherit projects; } name
          );
        projectCoreNames = meaningfulNames "core";
        defaultNames = meaningfulNames "default";

        # How this composition selected its lib overlays, as its
        # manifest records it in `libOverlayImports`, in the shape a
        # configuration records its module selection in:
        #
        # - `act`: `default` when the composition took the default
        #   selection, `appended` when it gave `extraLibOverlayImports`
        #   alone, and `reset` when it gave `libOverlayImports`, which
        #   replaces the default;
        # - `core`: the entries named `core`, composed whatever the act;
        # - `default`: the entries named `default`, whatever the act;
        # - `selected`: the keys of the entries the selection and its
        #   addition name, before their imports.
        #
        # Each entry of `core` and `default` is `{ key; level; file; }`:
        # its registry key, the level that added it, null for a
        # registry entry as in the default of a module selection, and the
        # file it was built from, null where it was built from a value.
        libOverlaySelectionRecord =
          let
            entryOf = name: {
              key = name;
              level = null;
              file = registeredLibOverlays.${name}.origin or null;
            };
          in
          {
            act =
              if (resolvedArgs.libOverlayImports or null) != null then
                "reset"
              else if (resolvedArgs.extraLibOverlayImports or null) != null then
                "appended"
              else
                "default";
            core = builtins.map entryOf projectCoreNames;
            default = builtins.map entryOf defaultNames;
            selected = builtins.map (entry: if builtins.isString entry then entry else entry.key or null) (
              libOverlayImports ++ extraLibOverlayImports
            );
          };
        libOverlayImports =
          if builtins.isFunction rawLibOverlayImports then
            rawLibOverlayImports coreLib
          else
            builtins.throw ''
              mkLib expects `libOverlayImports` to be a function taking the core
              lib and returning the entries to compose
              (`lib: [ lib.caisson-core.libManifest.libOverlays.<name> ]`), but
              got a ${builtins.typeOf rawLibOverlayImports}.
            '';
        # `extraLibOverlayImports` adds to that selection, the default
        # or the one `libOverlayImports` gives.
        extraLibOverlayImports =
          if builtins.isFunction rawExtraLibOverlayImports then
            rawExtraLibOverlayImports coreLib
          else
            builtins.throw ''
              mkLib expects `extraLibOverlayImports` to be a function taking the
              core lib and returning the entries to compose beside the selection
              (`lib: [ lib.caisson-core.libManifest.libOverlays.<name> ]`), but
              got a ${builtins.typeOf rawExtraLibOverlayImports}.
            '';
        # A selection returned by `libOverlayImports` or
        # `extraLibOverlayImports`: a list whose elements are entries,
        # or names of registered entries.
        selectionOf =
          what: selection:
          let
            refused = refusedElements (
              element: builtins.isString element || (builtins.isAttrs element && element ? overlay)
            ) selection;
          in
          if !(builtins.isList selection) then
            builtins.throw ''
              mkLib expects `${what}` to return a list of registered
              entries, but it returned a ${builtins.typeOf selection}.
            ''
          else if refused != null then
            builtins.throw ''
              mkLib expects `${what}` to return a list of registered
              entries, but it returned elements that are not entries: ${refused}.
            ''
          else
            selection;
        importedLibOverlays =
          builtins.map (name: registeredLibOverlays.${name}) (coreNames ++ projectCoreNames)
          ++ selectionOf "libOverlayImports" libOverlayImports
          ++ selectionOf "extraLibOverlayImports" extraLibOverlayImports;

        # The manifest's module dictionary, like its overlay
        # dictionary, is the registered union: consumed projects'
        # prefixed entries with the local registrations on top.
        registeredModules = registeredByGroup projectModules modules;

        # Beside the module dictionary, per class and name, the project
        # a registered module came from.
        registeredModuleProjects = registeredProjectsByGroup projectModuleProjects modules;

        # The lib is built in stages, each a new fixpoint over the
        # seed, and each carrying a manifest as `libManifest`, so
        # `lib.caisson-core.libManifest` is always the record of
        # the lib being read at the stage that lib is at. Each stage
        # exists because something is a function of it.
        #
        #   - The core lib: caisson-core's forced entries, with the lib
        #     overlay registry grafted onto its manifest. It is the lib
        #     `libOverlayImports` receives.
        #   - The bootstrap lib: the forced entries and the selection. It
        #     is the lib the `modules` and `configs` functions receive,
        #     so its manifest lacks what they register, and
        #     `pkgOverlays`, `evalDataDirs` and `sourceDirs` with them.
        #   - The registered lib: the same entries with those
        #     registrations grafted onto its manifest. It is the lib the
        #     `pkgSets` function receives: a package config is a module
        #     evaluation over the registered modules and package
        #     overlays, so it needs them, and its manifest lacks
        #     `pkgSets`, which is what a package config's parent must
        #     lack.
        #   - The full lib: the same lib with `pkgSets` grafted on. It
        #     is the lib mkLib returns.
        #
        # The core, bootstrap and registered manifests are childless:
        # they are records of a lib before the configurations
        # evaluated on that lib exist. The full
        # lib is the full lib of a root declaration, so it is not
        # childless and its chain is empty: no parent, no ancestors,
        # nothing consumed and no children; the package configs it
        # declares are inputs of what is built under it, recorded in
        # `pkgSets`. Every stage shares the declared facts. `dependencies`
        # are the pinned dependencies with each pin recorded against the root,
        # `root` is the tree's identity, and `name` is the declared
        # project name, absent when none is declared. The registries are
        # the registered dictionaries (project entries under
        # `<project>/<name>`, locals winning a name collision), so
        # export selections drawn
        # from the manifest see project-borne entries exactly like
        # hand-registered entries; `projects` keeps the raw per-project
        # capture. Checks belong to the export side (integrations), not
        # here.
        stageManifest = {
          _type = "caisson-manifest";
          type = "lib";
          inherit
            defaultEcosystemSrc
            defaultEcosystemSrcNames
            projects
            root
            systems
            ;
          dependencies = recordedDependencies;
          libOverlays = registeredLibOverlays;
          libOverlayProjects = registeredLibOverlayProjects;
          inputs = [ ];
          parent = null;
          ancestors = [ ];
          nearest = { };
          children = { };
        }
        // (if name == null then { } else { inherit name; });

        coreManifest = stageManifest // {
          childless = true;
          entries = builtins.map (key: {
            inherit key;
            opaque = false;
          }) coreNames;
          history = coreHistory;
        };

        bootstrapManifest = stageManifest // {
          childless = true;
          inherit entries;
          history = bootstrapHistory;
          libOverlayImports = libOverlaySelectionRecord;
        };

        registeredManifest = stageManifest // {
          childless = true;
          inherit configs entries;
          libOverlayImports = libOverlaySelectionRecord;
          history = registeredHistory;
          modules = registeredModules;
          moduleProjects = registeredModuleProjects;
          pkgOverlays = registeredPkgOverlays;
          pkgOverlayProjects = registeredPkgOverlayProjects;
          evalDataDirs = registeredEvalDataDirs;
          evalDataDirProjects = registeredEvalDataDirProjects;
          sourceDirs = registeredSourceDirs;
          sourceDirProjects = registeredSourceDirProjects;
        };

        # The package configs, declared in the lib phase so that every
        # evaluation under this lib can read their sets from the
        # manifest. The `pkgSets` function receives the registered lib,
        # and each config it declares is a configuration, as an
        # integration's `mkConfiguration` returns it, or a plain function
        # of `{ name, parent }`, finalized here with its attribute name in `pkgSets` (`stable` for
        # `pkgSets.stable`) and with the registered manifest as its
        # parent. That manifest lacks
        # `pkgSets`, so the full manifest lists them without containing
        # itself.
        pkgSets =
          let
            declared =
              if builtins.isFunction rawPkgSets then
                rawPkgSets registeredLib
              else
                builtins.throw ''
                  mkLib expects ${registryArgument "pkgSets"} to be a function taking the library
                  with the registrations (`lib: { <name> = <package config>; }`),
                  but got a ${builtins.typeOf rawPkgSets}.
                '';
          in
          if builtins.isAttrs declared then
            builtins.mapAttrs (
              name: child:
              let
                finalized = finalizeChild {
                  inherit name;
                  parent = registeredManifest;
                  what = "`pkgSets.${name}`";
                } child;
              in
              # A package config is a manifest that holds its sets by
              # system, not a configuration evaluated at a system.
              if isManifest finalized then
                finalized
              else
                builtins.throw "The package config `pkgSets.${name}` did not return a manifest."
            ) declared
          else
            builtins.throw ''
              mkLib expects ${registryArgument "pkgSets"} to return an attribute set of package
              configs keyed by config name, but it returned a
              ${builtins.typeOf declared}.
            '';

        fullManifest = registeredManifest // {
          childless = false;
          inherit history pkgSets;
        };

        # The constructors that make registry entries, as the core,
        # bootstrap and registered libs hold them. A registration closes
        # over the composition of its author, the lib whose manifest
        # holds the registry of that author, and for the registrations
        # made at those stages that is the full lib, not the lib the
        # registry function receives. So `mkModule` there, and every
        # class-bound `mkModule` made from it, closes over the full lib,
        # as the helpers handed to `libOverlays` and `pkgOverlays` do.
        registrationConstructors = {
          mkModule = mkModuleForComposition {
            inherit finalLib;
          };
          mkLibOverlay = mkLibOverlayHere;
          mkPkgOverlay = mkPkgOverlayFor {
            inherit finalLib;
          };
        };

        # A stage's manifest enters its lib through composition, as a
        # final overlay setting `libManifest`.
        manifestOverlay = manifest: extra: {
          imports = [ ];
          overlay = _final: prev: {
            caisson-core =
              (prev.caisson-core or { })
              // extra
              // {
                libManifest = manifest;
              };
          };
        };

        # The phase manifests a later phase fills in on a lib it hands
        # out: `pkgsManifest` on the lib inside a package set,
        # `evalManifest` on the lib a module evaluation is built with.
        # `libManifest` is the record of the stage itself and is not
        # among them.
        phaseManifests = [
          "pkgsManifest"
          "evalManifest"
        ];
        checkedManifests =
          given:
          if !builtins.isAttrs given then
            builtins.throw ''
              caisson-core.withManifests expects an attribute set of phase
              manifests (`{ pkgsManifest = <manifest>; }`), but got a ${builtins.typeOf given}.
            ''
          else
            let
              # Refused when the attribute set is merged, not when a
              # manifest is read: an unknown name such as `libManifest`
              # is shadowed by the stage's binding and would never
              # be read.
              unknown = builtins.filter (attr: !(builtins.elem attr phaseManifests)) (
                builtins.attrNames given
              );
            in
            if unknown != [ ] then
              builtins.throw ''
                caisson-core.withManifests fills in ${builtins.concatStringsSep " and " phaseManifests},
                but was given `${builtins.head unknown}`.
              ''
            else
              builtins.mapAttrs (
                attr: value:
                if value == null || (builtins.isAttrs value && (value._type or null) == "caisson-manifest") then
                  value
                else
                  builtins.throw ''
                    caisson-core.withManifests expects `${attr}` to be a manifest
                    (an attribute set with `_type = "caisson-manifest"`) or null.
                  ''
              ) given;

        # A stage of the lib, composed from its overlays with its
        # manifest and the given phase manifests filled in. The stage
        # carries `caisson-core.withManifests`, which rebuilds it from
        # the same declaration with more phase manifests filled in: a
        # new fixpoint, so everything that reads a phase manifest
        # through the fixpoint sees it, and not an attribute merge over
        # a built lib.
        #
        # `compose` applies the keyed entries first, in the order its walk
        # finds, and then the keyless entries, in list order. The
        # manifest overlay has no key and is the last entry of the list,
        # so it is always the last overlay applied, and the walk of the
        # other overlays is the same with any manifest overlay. A stage
        # therefore takes its other overlays `composed`, walked once, and
        # each build applies them again with its manifest overlay last,
        # through `appendKeyless`. A module evaluation rebuilds the lib it
        # runs on, so without this the walk would be repeated for every
        # evaluation. The stages that compose the same overlays share one
        # walk.
        #
        # The lib a module evaluation runs on is rebuilt with
        # `caisson-core.withEvaluation`, which fills in `evalManifest`
        # and binds `finalizeChild` and `deferChild` to
        # `crossChildLevels`, what the evaluation gives the
        # configurations it finalizes through
        # `unsafeCrossChildReferences` (`crossChildLevelsBeneath`). The
        # binding is held in the closures of those two functions, and
        # no attribute of the lib holds it. `withManifests` keeps it.
        stage =
          {
            composed,
            manifest,
            extra,
          }:
          let
            buildWith =
              crossChildLevels: filled:
              composed.appendKeyless [
                (manifestOverlay manifest (
                  extra
                  // filled
                  // {
                    withManifests = more: (buildWith crossChildLevels (filled // checkedManifests more)).lib;
                    withEvaluation =
                      { evalManifest, crossChildLevels }:
                      (buildWith crossChildLevels (filled // checkedManifests { inherit evalManifest; })).lib;
                    finalizeChild = finalizeChildWith crossChildLevels;
                    deferChild = deferChildWith crossChildLevels;
                  }
                ))
              ];
          in
          buildWith noCrossChildLevels;

        coreComposition = stage {
          composed = composeRegistered { } (builtins.map (name: forcedLibOverlays.${name}) coreNames);
          manifest = coreManifest;
          extra = registrationConstructors;
        } { };
        coreLib = coreComposition.lib;

        # The lib overlays this mkLib call composes, put in the order
        # `compose` applies them: caisson-core's entries, then the ones
        # `libOverlayImports` and `extraLibOverlayImports` pick, each
        # import looked up by name in the registered lib overlays. mkLib
        # builds three libraries from these same overlays: the one the
        # `modules`, `configs` and `pkgOverlays` functions receive, the
        # one `pkgSets` receives, and the finished lib. The three differ
        # only in the manifest overlay applied last, so they share this
        # ordering, computed once.
        selectionComposition = composeRegistered {
          registry = registeredLibOverlays;
        } importedLibOverlays;

        bootstrapComposition = stage {
          composed = selectionComposition;
          manifest = bootstrapManifest;
          extra = registrationConstructors;
        } { };
        bootstrapLib = bootstrapComposition.lib;

        registeredComposition = stage {
          composed = selectionComposition;
          manifest = registeredManifest;
          extra = registrationConstructors;
        } { };
        registeredLib = registeredComposition.lib;

        composition = stage {
          composed = selectionComposition;
          manifest = fullManifest;
          extra = { };
        } { };
        finalLib = composition.lib;

        # The manifest's `entries`: the selection's keys in composition
        # order, caisson-core's forced entries first. A key that names
        # no registry entry (a keyless import's synthesized key, or a
        # key an overlay built elsewhere carried in) is an ad hoc
        # entry and marked opaque, as is each keyless entry, which the
        # composition applies after the keyed entries. The walk is over
        # the selection alone: the registrations and the manifest
        # compose after it as caisson-core's recording, not as
        # entries.
        selectionMeta = selectionComposition.meta;
        entries =
          builtins.map (key: {
            inherit key;
            opaque = !(registeredLibOverlays ? ${key});
          }) selectionMeta.order
          ++ builtins.genList (i: {
            key = "keyless/${builtins.toString i}";
            opaque = true;
          }) selectionMeta.tailLength;

        # The manifest's `history`: the events recorded on the way to
        # the lib, in stage order, the history of each stage beginning
        # with the history of the stage before it. The core stage
        # records its forced entries, one `layer` event each, then the
        # lib overlay registrations grafted onto it. The bootstrap stage
        # adds a `layer` event for each entry it composes that the core
        # stage did not: the selection, and a registration replacing a
        # forced entry under its key, which comes after the entry it
        # replaces, so `definers` names it the winner. The registered
        # stage adds the `modules`, `configs`, `pkgOverlays`,
        # `evalDataDirs` and `sourceDirs` registrations, and the full
        # stage the `pkgSets` registrations.
        #
        # Each event names its manifest (the empty name path: this is
        # the root lib), its type and operation, its key, its index
        # within its operation and its origin, the project that
        # registered it (this project's name for a local entry) and the
        # file it was built from where that is known. A layer event also
        # carries the sides of its overlay call,
        # `final: prev: result`, as the stage that recorded it composed
        # them: `result`, the attrset its overlay returned (the names
        # the layer defines, where it binds them and the values they
        # had after it), and `prev`, the accumulation it received,
        # which tells a name it defines from a name it carries over;
        # `definers` reads both lazily.
        originOf = entry: {
          project = if (entry.project or null) == null then name else entry.project;
          file = entry.origin or null;
        };
        libOverlayRegistrations = builtins.map (n: {
          key = "libOverlays.${n}";
          origin = originOf registeredLibOverlays.${n};
        }) (builtins.attrNames registeredLibOverlays);
        registeredRegistrations =
          groupedRegistrations "modules" registeredModules registeredModuleProjects
          ++ builtins.concatMap (
            class:
            builtins.map (n: {
              key = "configs.${class}.${n}";
              origin = {
                project = name;
                file = null;
              };
            }) (builtins.attrNames configs.${class})
          ) (builtins.attrNames configs)
          ++ builtins.map (n: {
            key = "pkgOverlays.${n}";
            origin = originOf registeredPkgOverlays.${n};
          }) (builtins.attrNames registeredPkgOverlays)
          ++ groupedRegistrations "evalDataDirs" registeredEvalDataDirs registeredEvalDataDirProjects
          ++ groupedRegistrations "sourceDirs" registeredSourceDirs registeredSourceDirProjects;
        # The registrations of a registry keyed by group (a class or a
        # kind) and then name, each with the project that registered it
        # and no file.
        groupedRegistrations =
          registry: entries: entryProjects:
          builtins.concatMap (
            group:
            builtins.map (n: {
              key = "${registry}.${group}.${n}";
              origin = {
                project =
                  let
                    project = entryProjects.${group}.${n} or null;
                  in
                  if project == null then name else project;
                file = null;
              };
            }) (builtins.attrNames entries.${group})
          ) (builtins.attrNames entries);
        pkgSetRegistrations = builtins.map (n: {
          key = "pkgSets.${n}";
          origin = {
            project = name;
            file = null;
          };
        }) (builtins.attrNames pkgSets);
        registryEvents =
          offset: registrations:
          builtins.genList (
            i:
            let
              registration = builtins.elemAt registrations i;
            in
            {
              manifest = [ ];
              type = "lib";
              operation = "registry";
              index = offset + i;
              inherit (registration) key origin;
            }
          ) (builtins.length registrations);
        layerEvents =
          offset: layers:
          builtins.genList (
            i:
            let
              recorded = builtins.elemAt layers i;
            in
            {
              manifest = [ ];
              type = "lib";
              operation = "layer";
              index = offset + i;
              inherit (recorded) key;
              origin =
                if recorded.registered != null then
                  originOf recorded.registered
                else
                  {
                    project = null;
                    file = null;
                  };
              inherit (recorded.layer) result prev;
            }
          ) (builtins.length layers);

        # The forced entries' layers, as the core stage composed them.
        coreLayers = builtins.genList (
          i:
          let
            layer = builtins.elemAt coreComposition.layers i;
          in
          {
            inherit layer;
            inherit (layer.entry) key;
            registered = forcedLibOverlays.${layer.entry.key};
          }
        ) (builtins.length coreNames);

        # The bootstrap stage's layers, less the forced entries it
        # composes unchanged, which the core stage already recorded.
        keyedLength = builtins.length selectionMeta.order;
        selectionLength = keyedLength + selectionMeta.tailLength;
        unchangedForced =
          key: forcedLibOverlays ? ${key} && (registeredLibOverlays.${key}.project or null) == "caisson-core";
        bootstrapLayers = builtins.filter (recorded: !(unchangedForced recorded.key)) (
          builtins.genList (
            i:
            let
              layer = builtins.elemAt bootstrapComposition.layers i;
              key =
                if (layer.entry.key or null) != null then layer.entry.key else "keyless/${builtins.toString (i - keyedLength)}";
            in
            {
              inherit layer key;
              registered = registeredLibOverlays.${key} or null;
            }
          ) selectionLength
        );

        coreHistory = layerEvents 0 coreLayers ++ registryEvents 0 libOverlayRegistrations;
        bootstrapHistory = coreHistory ++ layerEvents (builtins.length coreLayers) bootstrapLayers;
        registeredHistory =
          bootstrapHistory ++ registryEvents (builtins.length libOverlayRegistrations) registeredRegistrations;
        history =
          registeredHistory
          ++ registryEvents (
            builtins.length libOverlayRegistrations + builtins.length registeredRegistrations
          ) pkgSetRegistrations;

      in
      # Surface argument-shape errors as soon as the result is used,
      # rather than wherever the offending argument happens to be
      # forced first. `||` forces the throw-carrying binding only when
      # the argument is malformed.
      builtins.foldl' (acc: check: builtins.seq check acc) finalLib [
        dependencies
        (rawUpgrades == null || builtins.deepSeq upgrades true)
        (rawRoot == null || (builtins.isAttrs rawRoot && rawRoot ? outPath) || root)
        (rawConventions == null || builtins.isAttrs conventionArgs)
        (builtins.isFunction rawModules || modules)
        (builtins.isFunction rawConfigs || configs)
        (builtins.isFunction rawLibOverlays || libOverlays)
        (builtins.isFunction rawLibOverlayImports || libOverlayImports)
        (builtins.isFunction rawExtraLibOverlayImports || extraLibOverlayImports)
        (builtins.isFunction rawPkgOverlays || localPkgOverlays)
        (builtins.isFunction rawPkgSets || pkgSets)
        (builtins.isFunction rawEvalDataDirs || localEvalDataDirs)
        (builtins.isFunction rawSourceDirs || localSourceDirs)
        (builtins.isFunction rawEcosystems || defaultEcosystemSrc)
        (builtins.isFunction rawProjects || projects)
        (rawSystems == null || builtins.isList rawSystems || systems)
        (rawName == null || builtins.isString rawName || name)
      ]
    );

in
{
  overlay = final: prev: {
    caisson-core = (prev.caisson-core or { }) // {
      inherit
        coreEntries
        deferChild
        definers
        ecosystemSrc
        elide
        finalizeChild
        importApply
        isArg
        isDeferred
        isDeferredConfiguration
        isManifest
        isNoEvaluations
        manifestOf
        mkArg
        mkDeferredConfiguration
        mkExtendedLib
        mkLib
        namedKeys
        namePathOf
        pkgOverlaysFor
        projectOfFile
        ;
      mkConfiguration = mkConfigurationFor final;
      finalizeTop = finalizeTopFor final;
      mkPkgOverlay = mkPkgOverlayFor {
        finalLib = final;
      };
      mkModule = mkModuleForComposition {
        finalLib = final;
      };
      mkLibOverlay = mkLibOverlayFor {
        # Lazily bound, so overlay files that do not use them do not
        # force the composed fixpoint through these.
        extraOverlayClosure = {
          closure-lib = final;
          mkModule = final.caisson-core.mkModule;
        };
      };
      # The phase manifests, one per evaluation phase: the lib (filled
      # in by mkLib), the package set (filled in on the lib inside a
      # package set) and the module evaluation (filled in on the lib an
      # evaluation is built with). All are present on every
      # composed library and null until filled in.
      libManifest = (prev.caisson-core or { }).libManifest or null;
      pkgsManifest = (prev.caisson-core or { }).pkgsManifest or null;
      evalManifest = (prev.caisson-core or { }).evalManifest or null;
    };
  };
}
