# SPDX-License-Identifier: MIT
#
# Hermetic tests: pure evaluation, no dependencies.  Run with
#
#   nix eval -f tests summary
#
# from the repository root.  `summary` throws (listing the failing
# case names) unless every case passes.

let

  core = import ../lib;
  inherit (core) compose resolve;

  entry = key: imports: overlay: { inherit key imports overlay; };

  base = entry "test.base" [ ] (
    _final: prev: {
      foo = "orig";
      applications = (prev.applications or 0) + 1;
    }
  );

  throws = expr: !(builtins.tryEval (builtins.deepSeq expr true)).success;

  # Every registered lib overlay that is not an entry of caisson-core,
  # for a test whose subject is not the selection: the default
  # selection holds the entries named `default` alone.
  everyRegisteredLibOverlay =
    lib:
    builtins.filter (entry: entry.project != "caisson-core") (
      builtins.attrValues lib.caisson-core.libManifest.libOverlays
    );
  mkLibAll = args: core.mkLib ({ libOverlayImports = everyRegisteredLibOverlay; } // args);

  # A root built by hand for the tree at `path`, as a reader outside
  # caisson-core gives one.
  rootAt = path: {
    outPath = path;
    inherit path;
    dirty = false;
  };

  # A project as each kind of pin reader hands it over, with the `pin`
  # a reader adds. Both export the lib overlay `default` and the module
  # `service` through a manifest.
  #
  # `projectFlake` is a flake input: its outputs, with the manifest in
  # `lib`. `projectTree` is a source tree a pin tool fetched, whose
  # default.nix returns a top configuration carrying the same manifest under
  # `caisson.manifest`.
  projectTree = {
    outPath = ./fixtures/project-tree;
    pin.system = "npins";
  };
  projectFlake = {
    outPath = ./fixtures/project-tree;
    lib.caisson-core = {
      libManifest = null;
      pkgsManifest = null;
      evalManifest = (import ./fixtures/project-tree).caisson.manifest;
    };
    pin.system = "flake";
  };

  # A stub integration's constructor, over the lib it is called
  # through: its evaluator applies `module` to the lib the evaluation
  # runs on, and it finalizes the configurations the module returns
  # under `children`, by integration and then name, against the
  # childless manifest.
  stubIntegration = stubIntegrationWith { };

  # The same constructor for an integration that evaluates a
  # configuration at a system.
  perSystemStubIntegration = stubIntegrationWith { perSystem = true; };

  stubIntegrationWith =
    declaration: type: lib: module:
    lib.caisson-core.mkConfiguration (
      declaration
      // {
        inherit type;
        evaluate = stubEvaluate module;
      }
    );

  stubEvaluate =
    module:
    { lib, manifest }:
    let
      config = module lib;
    in
    {
      value = {
        inherit config;
        seenLib = lib;
      };
      outputs.marker = config.marker or null;
      argsNeeded = config.argsNeeded or { };
      discoverArgs = config.discoverArgs or ({ system }: null);
      children = builtins.mapAttrs (
        integration:
        builtins.mapAttrs (
          name: child:
          (
            if lib.caisson-core.isDeferredConfiguration child then
              lib.caisson-core.deferChild
            else
              lib.caisson-core.finalizeChild
          )
            {
              inherit name;
              parent = manifest.childlessManifest;
              what = "`children.${integration}.${name}`";
            }
            child
        )
      ) (config.children or { });
      forChildren = config.forChildren or { };
      forNearestChildren = config.forNearestChildren or { };
      forDirectChildren = config.forDirectChildren or { };
      events = config.events or [ ];
      record = config.record or { };
    };

  # The registry names of caisson-core's entries, present in every
  # mkLib composition.
  coreNames = [
    "caisson-core/attrsets"
    "caisson-core/compose"
    "caisson-core/functions"
    "caisson-core/lifecycle"
    "caisson-core/lists"
    "caisson-core/readers"
    "caisson-core/resolve"
    "caisson-core/strings"
  ];

  # Apply a list of overlays to an empty stand-in package set,
  # as a package set would: a fixpoint folded in order.
  applyPkgOverlays =
    overlays:
    let
      fixed =
        f:
        let
          x = f x;
        in
        x;
    in
    fixed (
      builtins.foldl' (
        f: overlay: final:
        let
          prev = f final;
        in
        prev // overlay final prev
      ) (_final: { }) overlays
    );

  # A tree registering package overlays from a directory, and a tree
  # consuming it as a project beside a local entry that imports the
  # project's default entry through the consumer's registry.
  pkgOverlayProducer = core.mkLib {
    dependencies = { };
    pkgOverlays = lib: lib.caisson-core.mkPkgOverlays ./fixtures/pkg-overlays-dir;
  };
  pkgOverlayConsumer = core.mkLib {
    dependencies = { };
    projects = _dependencies: {
      producer.pkgOverlays = pkgOverlayProducer.caisson-core.libManifest.pkgOverlays;
    };
    pkgOverlays = lib: {
      local = lib.caisson-core.mkPkgOverlay (
        { closure-lib, ... }:
        {
          imports = [ closure-lib.caisson-core.libManifest.pkgOverlays."producer/default" ];
          overlay = _final: prev: { local = prev.base + "+local"; };
        }
      );
    };
  };

  # One behavior for both kinds of overlay. A library and a package
  # set are the same construct: keyed overlays over an empty set, a
  # registry merged across projects, a selection. The cases below are
  # written once and run for each kind, so a rule that holds for one
  # and not the other fails here. A kind says which argument of mkLib
  # registers its entries, which constructor makes one, where the
  # registry is read, and how the fixpoint of every registered entry
  # is built.
  overlayKinds = {
    Lib = {
      argument = "libOverlays";
      mk = lib: lib.caisson-core.mkLibOverlay;
      registryOf = composed: composed.caisson-core.libManifest.libOverlays;
      # mkLib composes the library from the selection, here every
      # registered entry.
      builtFrom = composed: composed;
      mkLib = mkLibAll;
    };
    Pkg = {
      argument = "pkgOverlays";
      mk = lib: lib.caisson-core.mkPkgOverlay;
      registryOf = composed: composed.caisson-core.libManifest.pkgOverlays;
      # Nothing in caisson-core ties a package set: fold every
      # registered entry, as an integration would.
      mkLib = core.mkLib;
      builtFrom =
        composed:
        applyPkgOverlays (
          composed.caisson-core.pkgOverlaysFor (
            builtins.attrValues composed.caisson-core.libManifest.pkgOverlays
          )
        );
    };
  };

  overlayBehavior =
    kind:
    let
      # An overlay that counts how often it is applied, under `name`.
      counting = name: _final: prev: {
        ${name} = (prev.${name} or 0) + 1;
      };

      # The entries a tree registered itself, as it exports them.
      localOf =
        composed:
        let
          registry = kind.registryOf composed;
        in
        builtins.removeAttrs registry (
          builtins.filter (name: (registry.${name}.project or null) != null) (builtins.attrNames registry)
        );

      # `base` counts its applications, and `top` imports it as
      # `importOf mk` says.
      producerWith =
        importOf:
        kind.mkLib {
          dependencies = { };
          ${kind.argument} =
            lib:
            let
              mk = kind.mk lib;
            in
            {
              base = mk ({ ... }: { overlay = counting "baseRuns"; });
              top = mk (
                { ... }:
                {
                  imports = [ (importOf mk) ];
                  overlay = _final: prev: { topSaw = prev.baseRuns or 0; };
                }
              );
            };
        };
      byName = producerWith (_mk: "base");
      # A second entry built by hand and given the key of the first:
      # how an overlay imports a neighbour without naming it.
      byValue = producerWith (mk: mk ({ ... }: { overlay = counting "baseRuns"; }) // { key = "base"; });

      consumerOf =
        producer: extra:
        kind.mkLib {
          dependencies = { };
          projects = _dependencies: { producer.${kind.argument} = localOf producer; };
          ${kind.argument} = lib: extra (kind.mk lib);
        };

      once = composed: (kind.builtFrom composed).baseRuns == 1 && (kind.builtFrom composed).topSaw == 1;
    in
    {
      # An import may be a name, looked up in the registry of the tree
      # that registers the importer.
      ImportByNameMeetsTheRegisteredEntry = once byName;

      # Consumed as a project, the entries and their imports take the
      # name of the project, so the import still meets the entry the
      # consumer registers and the entry is applied once.
      ImportByNameIsAppliedOnceInAConsumer =
        let
          consumer = consumerOf byName (_mk: { });
        in
        once consumer
        && builtins.attrNames (localOf consumer) == [ ]
        && (kind.registryOf consumer) ? "producer/base"
        && (kind.registryOf consumer) ? "producer/top";

      # The same holds for an import carried as a value under the key
      # of a registered entry.
      ImportByValueIsAppliedOnceInAConsumer = once byValue && once (consumerOf byValue (_mk: { }));

      # A tree imports an entry of a project by its name there.
      ImportOfAProjectEntryByItsQualifiedName =
        let
          consumer = consumerOf byName (mk: {
            local = mk (
              { ... }:
              {
                imports = [ "producer/base" ];
                overlay = _final: prev: { localSaw = prev.baseRuns or 0; };
              }
            );
          });
        in
        once consumer && (kind.builtFrom consumer).localSaw == 1;

      # A name nothing registers is refused, where the entry is built.
      ImportOfAnUnregisteredNameIsRefused = throws (
        (kind.builtFrom (
          kind.mkLib {
            dependencies = { };
            ${kind.argument} =
              lib:
              let
                mk = kind.mk lib;
              in
              {
                top = mk (
                  { ... }:
                  {
                    imports = [ "missing" ];
                    overlay = _final: _prev: { ran = true; };
                  }
                );
              };
          }
        )).ran
      );

      # Registering under the name of an entry replaces it for
      # everything that imports it.
      RegistrationReplacesAnImportedEntry =
        let
          consumer = consumerOf byName (mk: {
            "producer/base" = mk ({ ... }: { overlay = _final: _prev: { baseRuns = "replaced"; }; });
          });
        in
        (kind.builtFrom consumer).baseRuns == "replaced" && (kind.builtFrom consumer).topSaw == "replaced";

      # Two different files under one key that nothing registers are
      # refused: one key names one entry.
      DifferentEntriesUnderOneKeyAreRefused = throws (
        builtins.attrNames (
          kind.builtFrom (
            kind.mkLib {
              dependencies = { };
              ${kind.argument} =
                lib:
                let
                  mk = kind.mk lib;
                  importing =
                    file:
                    mk (
                      { ... }:
                      {
                        imports = [ (mk file // { key = "shared"; }) ];
                        overlay = _final: _prev: { };
                      }
                    );
                in
                {
                  a = importing ./fixtures/history-overlays/base;
                  b = importing ./fixtures/history-overlays/top;
                };
            }
          )
        )
      );

      # A key reached twice with nothing to tell the entries apart
      # takes the position of the first and the value of the last.
      AKeyReachedTwiceTakesTheFirstPositionAndTheLastValue =
        let
          composed = kind.mkLib {
            dependencies = { };
            ${kind.argument} =
              lib:
              let
                mk = kind.mk lib;
                importing =
                  value: record:
                  mk (
                    { ... }:
                    {
                      imports = [
                        (mk ({ ... }: { overlay = _final: _prev: { shared = value; }; }) // { key = "shared"; })
                      ];
                      overlay = _final: prev: { ${record} = prev.shared; };
                    }
                  );
              in
              {
                a = importing "first" "aSaw";
                b = importing "last" "bSaw";
              };
          };
          built = kind.builtFrom composed;
        in
        built.shared == "last" && built.aSaw == "last" && built.bSaw == "last";
    };

  overlayBehaviorResults = builtins.listToAttrs (
    builtins.concatMap (
      kindName:
      let
        cases = overlayBehavior overlayKinds.${kindName};
      in
      builtins.map (case: {
        name = "overlays${kindName}${case}";
        value = cases.${case};
      }) (builtins.attrNames cases)
    ) (builtins.attrNames overlayKinds)
  );

  results = overlayBehaviorResults // {

    unionOfContributions =
      let
        a = entry "test.a" [ ] (_final: _prev: { x = 1; });
        b = entry "test.b" [ ] (_final: _prev: { y = 2; });
        r = compose {
          entries = [
            a
            b
          ];
        };
      in
      r.lib.x == 1 && r.lib.y == 2;

    finalSeesFixpointRegardlessOfOrder =
      let
        a = entry "test.a" [ ] (_final: _prev: { x = 1; });
        b = entry "test.b" [ ] (final: _prev: { y = final.x + 1; });
        r = compose {
          entries = [
            b
            a
          ];
        };
      in
      r.lib.y == 2;

    dedupDiamondAppliesOnce =
      let
        a = entry "test.a" [ base ] (_final: _prev: { x = 1; });
        b = entry "test.b" [ base ] (_final: _prev: { y = 2; });
        r = compose {
          entries = [
            a
            b
          ];
        };
      in
      r.lib.applications == 1;

    lastWinsValueFirstWinsPosition =
      let
        v1 = entry "test.k" [ ] (_final: _prev: { v = 1; });
        other = entry "test.other" [ ] (_final: _prev: { o = true; });
        v2 = entry "test.k" [ ] (_final: _prev: { v = 2; });
        r = compose {
          entries = [
            v1
            other
            v2
          ];
        };
      in
      r.lib.v == 2
      &&
        r.meta.order == [
          "test.k"
          "test.other"
        ];

    polyfillSeesTargetAndWins =
      let
        polyfill = entry "test.polyfill" [ base ] (
          _final: prev: { foo = "patched-${prev.foo or "missing"}"; }
        );
        r = compose { entries = [ polyfill ]; };
      in
      r.lib.foo == "patched-orig";

    replacementInheritsPosition =
      let
        k1 = entry "test.k" [ ] (
          _final: prev: {
            sawN = prev ? n;
            v = 1;
          }
        );
        n = entry "test.n" [ ] (_final: _prev: { n = true; });
        k2 = entry "test.k" [ n ] (
          _final: prev: {
            sawN = prev ? n;
            v = 2;
          }
        );
        r = compose {
          entries = [
            k1
            k2
          ];
        };
      in
      r.lib.v == 2
      && r.lib.n
      && !r.lib.sawN
      &&
        r.meta.order == [
          "test.k"
          "test.n"
        ];

    cycleTerminatesDeterministically =
      let
        a = entry "test.ca" [ b ] (_final: _prev: { ca = true; });
        b = entry "test.cb" [ a ] (_final: _prev: { cb = true; });
        r = compose { entries = [ a ]; };
      in
      r.lib.ca
      && r.lib.cb
      &&
        r.meta.order == [
          "test.cb"
          "test.ca"
        ];

    # Two entries at each of 24 levels, each importing both entries of
    # the level below: 2^24 paths reach the bottom level. The walk
    # visits each entry once, so this evaluates at once, in the order
    # of first occurrence.
    sharedImportsAreWalkedOnce =
      let
        depth = 24;
        level =
          i:
          let
            below = if i == 0 then [ ] else level (i - 1);
          in
          builtins.map (name: entry "test.${name}${toString i}" below (_final: _prev: { })) [
            "a"
            "b"
          ];
        r = compose { entries = level depth; };
      in
      r.meta.order == builtins.concatMap (i: [
        "test.a${toString i}"
        "test.b${toString i}"
      ]) (builtins.genList (i: i) (depth + 1));

    # The same graph registered through mkLib, where each import is a
    # name that the registry links to the entry, and each entry is
    # rebuilt around its overlay on every path that reaches it.
    sharedImportsOfRegisteredEntriesAreWalkedOnce =
      let
        depth = 24;
        names = i: [
          "a${toString i}"
          "b${toString i}"
        ];
        composed = mkLibAll {
          dependencies = { };
          libOverlays =
            lib:
            builtins.listToAttrs (
              builtins.concatMap (
                i:
                builtins.map (name: {
                  inherit name;
                  value = lib.caisson-core.mkLibOverlay (
                    { ... }:
                    {
                      imports = if i == 0 then [ ] else names (i - 1);
                      overlay = _final: prev: {
                        applications = (prev.applications or 0) + 1;
                      };
                    }
                  );
                }) (names i)
              ) (builtins.genList (i: i) (depth + 1))
            );
        };
      in
      composed.applications == 2 * (depth + 1);

    # An entry reached again after a key beneath it took another entry
    # is walked again, so the entry beneath it supplies the value as
    # the last occurrence of its key.
    entryReachedAgainAfterAReplacementIsWalkedAgain =
      let
        x1 = entry "test.x" [ ] (_final: _prev: { x = 1; });
        x2 = entry "test.x" [ ] (_final: _prev: { x = 2; });
        a = entry "test.a" [ x1 ] (_final: _prev: { });
        r = compose {
          entries = [
            a
            x2
            a
          ];
        };
      in
      r.lib.x == 1
      &&
        r.meta.order == [
          "test.x"
          "test.a"
        ];

    # An entry whose first walk skipped an import because that key was
    # on the path is walked again where it is reached off that path,
    # and the import it skipped supplies the value then.
    entryReachedOffACycleIsWalkedAgain =
      let
        p2 = entry "test.p" [ ] (_final: _prev: { p = "second"; });
        q = entry "test.q" [ p2 ] (_final: _prev: { });
        p = entry "test.p" [
          q
          p2
        ] (_final: _prev: { p = "first"; });
        r = entry "test.r" [ q ] (_final: _prev: { });
        composed = compose {
          entries = [
            p
            r
          ];
        };
      in
      composed.lib.p == "second"
      &&
        composed.meta.order == [
          "test.q"
          "test.p"
          "test.r"
        ];

    # The graph of sharedImportsAreWalkedOnce, 16 levels deep, with the
    # two entries of the bottom level importing each other. Each entry
    # is still walked once, so this evaluates at once. The bottom pair is placed in
    # post-order: `test.a0`, reached first, after `test.b0`.
    cycleBelowSharedImportsIsWalkedOnce =
      let
        depth = 16;
        levels = builtins.genList (i: {
          a = mk i "a";
          b = mk i "b";
        }) (depth + 1);
        mk =
          i: name:
          entry "test.${name}${toString i}" (
            if i > 0 then
              [
                (builtins.elemAt levels (i - 1)).a
                (builtins.elemAt levels (i - 1)).b
              ]
            else
              [ (builtins.elemAt levels 0).${if name == "a" then "b" else "a"} ]
          ) (_final: _prev: { });
        r = compose {
          entries = [
            (builtins.elemAt levels depth).a
            (builtins.elemAt levels depth).b
          ];
        };
      in
      r.meta.order == [
        "test.b0"
        "test.a0"
      ]
      ++ builtins.concatMap (i: [
        "test.a${toString i}"
        "test.b${toString i}"
      ]) (builtins.genList (i: i + 1) depth);

    # The same graph with every bottom entry importing the first entry
    # walked, so that every entry is in one cycle.
    cycleThroughSharedImportsIsWalkedOnce =
      let
        depth = 16;
        levels = builtins.genList (i: {
          a = mk i "a";
          b = mk i "b";
        }) (depth + 1);
        mk =
          i: name:
          entry "test.${name}${toString i}" (
            if i > 0 then
              [
                (builtins.elemAt levels (i - 1)).a
                (builtins.elemAt levels (i - 1)).b
              ]
            else
              [ (builtins.elemAt levels depth).a ]
          ) (_final: _prev: { });
        r = compose { entries = [ (builtins.elemAt levels depth).a ]; };
      in
      r.meta.order == builtins.concatMap (i: [
        "test.a${toString i}"
        "test.b${toString i}"
      ]) (builtins.genList (i: i) depth)
      ++ [ "test.a${toString depth}" ];

    # Keys are placed in the post-order of the walk: each entry after
    # its imports, in the order it lists them, and a shared import at
    # its first occurrence.
    orderWithoutACycleIsThePostOrder =
      let
        d = entry "test.d" [ ] (_final: _prev: { });
        e = entry "test.e" [ ] (_final: _prev: { });
        b = entry "test.b" [ d ] (_final: _prev: { });
        c = entry "test.c" [
          e
          d
        ] (_final: _prev: { });
        a = entry "test.a" [
          b
          c
        ] (_final: _prev: { });
        f = entry "test.f" [ c ] (_final: _prev: { });
        r = compose {
          entries = [
            a
            f
          ];
        };
      in
      r.meta.order == [
        "test.d"
        "test.b"
        "test.e"
        "test.c"
        "test.a"
        "test.f"
      ];

    # The members of a cycle are placed in the same post-order: an
    # import whose key is on the path places nothing, so the member
    # reached first is placed after the members it reaches.
    orderWithACycleIsThePostOrder =
      let
        d = entry "test.d" [ ] (_final: _prev: { });
        a = entry "test.a" [
          b
          c
        ] (_final: _prev: { });
        b = entry "test.b" [
          c
          a
        ] (_final: _prev: { });
        c = entry "test.c" [
          b
          d
        ] (_final: _prev: { });
        e = entry "test.e" [ c ] (_final: _prev: { });
        r = compose {
          entries = [
            e
            a
          ];
        };
      in
      r.meta.order == [
        "test.a"
        "test.b"
        "test.d"
        "test.c"
        "test.e"
      ];

    keylessAppliesAfterKeyedWorld =
      let
        keyed = entry "test.keyed" [ ] (_final: _prev: { fromKeyed = true; });
        anon = {
          key = null;
          imports = [ ];
          overlay = _final: prev: { anonSawKeyed = prev ? fromKeyed; };
        };
        r = compose {
          entries = [
            anon
            keyed
          ];
        };
      in
      r.lib.anonSawKeyed && r.meta.tailLength == 1;

    keylessStacksOnRepetition =
      let
        anon = {
          key = null;
          imports = [ ];
          overlay = _final: prev: { count = (prev.count or 0) + 1; };
        };
        r = compose {
          entries = [
            anon
            anon
          ];
        };
      in
      r.lib.count == 2 && r.meta.tailLength == 2;

    keylessMayImportKeyedForReachability =
      let
        anon = {
          key = null;
          imports = [ base ];
          overlay = _final: prev: { foo = "anon-${prev.foo}"; };
        };
        r = compose { entries = [ anon ]; };
      in
      r.lib.foo == "anon-orig";

    keylessCannotBeImported =
      let
        anon = {
          key = null;
          imports = [ ];
          overlay = _final: _prev: { };
        };
        importer = entry "test.importer" [ anon ] (_final: _prev: { });
      in
      throws (compose { entries = [ importer ]; }).meta.order;

    entryValidationThrows = throws (compose { entries = [ { key = "test.k"; } ]; }).meta.order;

    # `appendKeyless` is the composition of the entries with the
    # keyless entries given after them: the lib, the layers and the
    # meta that composing both lists gives. An appended entry with a
    # key, or with imports, is refused.
    appendKeylessComposesAfterTheEntries =
      let
        keyed = entry "test.keyed" [ ] (_final: _prev: { fromKeyed = true; });
        anon = {
          key = null;
          imports = [ ];
          overlay = _final: prev: { count = (prev.count or 0) + 1; };
        };
        last = {
          imports = [ ];
          overlay = final: prev: {
            sawAll = prev.fromKeyed && prev.count == 1;
            sawFinal = final.count;
          };
        };
        appended =
          (compose {
            entries = [
              anon
              keyed
            ];
          }).appendKeyless
            [ last ];
        together = compose {
          entries = [
            anon
            keyed
            last
          ];
        };
      in
      appended.lib.sawAll
      && appended.lib.sawFinal == 1
      && appended.meta.order == together.meta.order
      && appended.meta.tailLength == together.meta.tailLength
      && builtins.length appended.layers == builtins.length together.layers
      && throws ((compose { entries = [ anon ]; }).appendKeyless [ keyed ])
      && throws (
        (compose { entries = [ anon ]; }).appendKeyless [
          {
            imports = [ keyed ];
            overlay = _final: _prev: { };
          }
        ]
      );

    resolveExplicitWins =
      resolve {
        name = "probe-lib";
        explicit = "E";
        defaults.probe-lib = "D";
        dependencies.probe-lib = "S";
      } == "E";

    resolveDefaultBeatsSource =
      resolve {
        name = "probe-lib";
        defaults.probe-lib = "D";
        dependencies.probe-lib = "S";
      } == "D";

    resolveSourceByExactName =
      resolve {
        name = "probe-lib";
        dependencies = {
          probe-lib = "S";
          probe = "wrong";
        };
      } == "S";

    resolveMissIsNull = resolve { name = "probe-lib"; } == null;

    # A null explicit argument and a null default give no source, and
    # the next layer is used.
    resolveNullDefaultFallsThrough =
      resolve {
        name = "probe-lib";
        explicit = null;
        defaults.probe-lib = null;
        dependencies.probe-lib = "S";
      } == "S"
      &&
        resolve {
          name = "probe-lib";
          defaults.probe-lib = null;
        } == null;

    # The composition's `ecosystemSrc` gives the pinned source for an
    # ecosystem whose `defaultEcosystemSrc` entry is null, and the
    # manifest records no default name for it.
    lifecycleNullDefaultEcosystemSrcFallsThrough =
      let
        composed = core.mkLib {
          dependencies.probe.outPath = "/probe-pinned";
          defaultEcosystemSrc = _dependencies: { probe = null; };
        };
      in
      composed.caisson-core.ecosystemSrc "probe" == {
        outPath = "/probe-pinned";
      }
      && composed.caisson-core.libManifest.defaultEcosystemSrcNames == { };

    # `lists`, `attrsets`, `strings` and `functions`: what a builder
    # written on caisson-core uses in place of a library from outside.
    listsUniqueKeepsFirstOccurrences =
      core.lists.unique [
        "b"
        "a"
        "b"
        "c"
        "a"
      ] == [
        "b"
        "a"
        "c"
      ]
      && core.lists.unique [ ] == [ ];

    listsZipListsWithStopsAtTheShorterList =
      core.lists.zipListsWith (a: b: "${a}${b}")
        [
          "a"
          "b"
          "c"
        ]
        [
          "1"
          "2"
        ] == [
        "a1"
        "b2"
      ]
      && core.lists.zipListsWith (a: _b: a) [ ] [ 1 ] == [ ];

    listsInitAndLastSplitAList =
      let
        list = [
          1
          2
          3
        ];
      in
      core.lists.init list == [
        1
        2
      ]
      && core.lists.last list == 3
      && core.lists.init [ 1 ] == [ ]
      && throws (core.lists.init [ ])
      && throws (core.lists.last [ ]);

    attrsetsGenAttrsNamesEachValue =
      core.attrsets.genAttrs [
        "a"
        "b"
      ] (name: "${name}!") == {
        a = "a!";
        b = "b!";
      }
      && core.attrsets.genAttrs [ ] (name: name) == { };

    # The predicate takes the name and the value, and a value it does
    # not look at is not forced.
    attrsetsFilterAttrsKeepsWhatThePredicateHolds =
      core.attrsets.filterAttrs (_name: value: value != { }) {
        kept = {
          x = 1;
        };
        dropped = { };
      } == {
        kept = {
          x = 1;
        };
      }
      &&
        builtins.attrNames (
          core.attrsets.filterAttrs (name: _value: name != "dropped") {
            kept = throw "forced";
            dropped = throw "forced";
          }
        ) == [ "kept" ];

    # Characters that mean something in a regular expression are taken
    # literally.
    stringsHasInfixFindsALiteralSubstring =
      core.strings.hasInfix "/" "a/b"
      && !(core.strings.hasInfix "/" "ab")
      && core.strings.hasInfix "." "a.b"
      && !(core.strings.hasInfix "." "ab")
      && core.strings.hasInfix "a+b" "xa+by"
      && !(core.strings.hasInfix "a+b" "aab")
      && core.strings.hasInfix "[x]" "a[x]b"
      && core.strings.hasInfix "^" "a^b"
      && core.strings.hasInfix "\\" "a\\b"
      && core.strings.hasInfix "" "anything";

    # A function wrapped by `setFunctionArgs` is called as the function
    # it wraps, states the arguments it was given, and can be wrapped
    # again; a functor that states none reports those of the function
    # it calls.
    functionsFunctionArgsReadsPlainAndWrappedFunctions =
      let
        plain =
          {
            a,
            b ? 1,
          }:
          a + b;
        wrapped = core.functions.setFunctionArgs (args: plain args) {
          a = false;
          c = true;
        };
        rewrapped = core.functions.setFunctionArgs wrapped { z = true; };
        functor = {
          __functor = _self: plain;
        };
      in
      core.functions.functionArgs plain == {
        a = false;
        b = true;
      }
      &&
        core.functions.functionArgs wrapped == {
          a = false;
          c = true;
        }
      && wrapped { a = 1; } == 2
      && core.functions.functionArgs rewrapped == { z = true; }
      && rewrapped { a = 2; } == 3
      &&
        core.functions.functionArgs functor == {
          a = false;
          b = true;
        };

    listsComposedIntoMkLib =
      (core.mkLib { dependencies = { }; }).caisson-core.lists.unique [
        1
        1
      ] == [ 1 ];

    # Lifecycle: mkLib and the registration machinery.

    # mkLib's signature is its pattern, read back as data: `dependencies` is
    # required, `root` and the rest are optional, and `inputs` and the
    # old `ecosystems` are not arguments, so Nix refuses them at the
    # call site (an error `tryEval` cannot catch, which is why the
    # pattern is what is tested). A `dependencies` of the wrong type is
    # caisson-core's refusal.
    lifecycleMkLibSignature =
      builtins.functionArgs core.mkLib == {
        dependencies = false;
        root = true;
        conventions = true;
        name = true;
        systems = true;
        defaultEcosystemSrc = true;
        upgrades = true;
        projects = true;
        modules = true;
        configs = true;
        libOverlays = true;
        libOverlayImports = true;
        extraLibOverlayImports = true;
        pkgOverlays = true;
        evalDataDirs = true;
        sourceDirs = true;
        pkgSets = true;
        packages = true;
      }
      && throws (core.mkLib { dependencies = [ ]; });

    lifecycleMkLibRootShape =
      (core.mkLib { dependencies = { }; }).caisson-core.libManifest.root == null
      &&
        throws
          (core.mkLib {
            dependencies = { };
            root = { };
          }).caisson-core.libManifest
      &&
        throws
          (core.mkLib {
            dependencies = { };
            root = "x";
          }).caisson-core.libManifest;

    # A registered overlay's keyless imports still apply before it,
    # and before the overlay that imports the importer.
    lifecycleKeylessImportsApplyBeforeTheirImporter =
      let
        deeper = {
          imports = [ ];
          overlay = _final: _prev: { deeper = "d"; };
        };
        deep = {
          imports = [ deeper ];
          overlay = _final: prev: { deep = prev.deeper + "e"; };
        };
        composed = mkLibAll {
          dependencies = { };
          libOverlays = lib: {
            main = lib.caisson-core.mkLibOverlay (
              { ... }:
              {
                imports = [ deep ];
                overlay = _final: prev: {
                  sawDeep = prev.deep;
                  sawDeeper = prev.deeper;
                };
              }
            );
          };
        };
      in
      composed.sawDeep == "de" && composed.sawDeeper == "d";

    # Nothing is composed over: a composition with no source declared
    # is a bare library: caisson-core ships no entry that needs one.
    lifecycleBareCompositionNeedsNoSource =
      let
        composed = core.mkLib { dependencies = { }; };
      in
      builtins.isAttrs composed.caisson-core.libManifest && !(composed ? extend);

    lifecycleComposesOverlays =
      let
        composed = mkLibAll {
          dependencies = { };
          libOverlays = lib: {
            a-base = lib.caisson-core.mkLibOverlay ({ ... }: { overlay = _final: _prev: { marker = 1; }; });
            b = lib.caisson-core.mkLibOverlay (
              { ... }:
              {
                overlay = _final: prev: { x = prev.marker + 1; };
              }
            );
          };
        };
      in
      composed.marker == 1 && composed.x == 2;

    # An entry that loads a library from a source (the fixture
    # `lib-from-source`, which reads the source of the ecosystem
    # `probe-lib` from `prev`): composed where an overlay imports it,
    # from the declared source, as that source fixes it: a later
    # overlay's definition is seen by readers of the composed lib and
    # not by the upstream function that reads the name internally.
    lifecycleSourceLibraryEntryComposesFromTheDeclaredSource =
      let
        composed = mkLibAll {
          dependencies.lib-stub = ./fixtures/lib-stub;
          defaultEcosystemSrc = dependencies: { probe-lib = dependencies.lib-stub; };
          libOverlays = lib: {
            probe = lib.caisson-core.mkLibOverlay (
              { mkLibOverlay, ... }:
              {
                imports = [ (mkLibOverlay ./fixtures/lib-from-source // { key = "lib-from-source"; }) ];
                overlay = final: _prev: {
                  viaUpstream = final.stubIncrement 1;
                  stubIncrement = n: n + 100;
                };
              }
            );
          };
        };
      in
      composed.viaUpstream == 101 && composed.stubReadsSelf == 11 && composed ? extend;

    # The registration and the layer of such an entry record the file
    # it was built from and the project that registered it.
    lifecycleSourceLibraryEntryRecordsItsFile =
      let
        composed = mkLibAll {
          dependencies.lib-stub = ./fixtures/lib-stub;
          name = "probe-project";
          defaultEcosystemSrc = dependencies: { probe-lib = dependencies.lib-stub; };
          libOverlays = lib: {
            lib-from-source = lib.caisson-core.mkLibOverlay ./fixtures/lib-from-source;
          };
        };
        history = composed.caisson-core.libManifest.history;
        eventOf =
          operation: key:
          builtins.head (builtins.filter (e: e.operation == operation && e.key == key) history);
        origin = {
          project = "probe-project";
          file = builtins.toString ./fixtures/lib-from-source;
        };
      in
      (eventOf "registry" "libOverlays.lib-from-source").origin == origin
      && (eventOf "layer" "lib-from-source").origin == origin
      && composed.stubIncrement 1 == 2;

    lifecycleSourceLibraryEntryFailsOnlyWhereComposed =
      let
        withImporter =
          importer:
          mkLibAll {
            dependencies = { };
            libOverlays = lib: {
              probe = lib.caisson-core.mkLibOverlay (
                { mkLibOverlay, ... }:
                {
                  imports =
                    if importer then
                      [ (mkLibOverlay ./fixtures/lib-from-source // { key = "lib-from-source"; }) ]
                    else
                      [ ];
                  overlay = _final: _prev: { composedHere = true; };
                }
              );
            };
          };
      in
      (withImporter false).composedHere && throws (withImporter true).composedHere;

    # An overlay built in another tree and composed here loads the
    # library from the source this tree supplies: the source of the
    # tree that built the overlay does not leak in.
    lifecycleSourceLibraryEntryReadsTheSourceOfTheComposingTree =
      let
        exported =
          lib:
          lib.caisson-core.mkLibOverlay (
            { mkLibOverlay, ... }:
            {
              imports = [ (mkLibOverlay ./fixtures/lib-from-source // { key = "lib-from-source"; }) ];
              overlay = final: _prev: { viaUpstream = final.stubIncrement 1; };
            }
          );
        otherTree = mkLibAll {
          dependencies.lib-stub = ./fixtures/lib-stub;
          defaultEcosystemSrc = dependencies: { probe-lib = dependencies.lib-stub; };
          libOverlays = lib: { exported = exported lib; };
        };
        here = mkLibAll {
          dependencies.other-lib-stub = ./fixtures/other-lib-stub;
          defaultEcosystemSrc = dependencies: { probe-lib = dependencies.other-lib-stub; };
          projects = _dependencies: {
            other.libOverlays = {
              inherit (otherTree.caisson-core.libManifest.libOverlays) exported;
            };
          };
        };
      in
      otherTree.viaUpstream == 2 && here.viaUpstream == 11;

    # Two projects each exporting an overlay registered as `default`
    # both compose here: the compose key is the registry name in this
    # tree, not the key the overlay carried from the tree that built it.
    lifecycleProjectOverlaysKeepTheirRegistryNames =
      let
        project =
          marker:
          (core.mkLib {
            dependencies = { };
            libOverlays = lib: {
              default = lib.caisson-core.mkLibOverlay (
                { ... }: { overlay = _final: _prev: { ${marker} = true; }; }
              );
            };
          }).caisson-core.libManifest.libOverlays;
        composed = core.mkLib {
          dependencies = { };
          projects = _dependencies: {
            a = {
              libOverlays = {
                inherit (project "fromA") default;
              };
            };
            b = {
              libOverlays = {
                inherit (project "fromB") default;
              };
            };
          };
        };
      in
      composed.fromA && composed.fromB;

    # `prev.caisson-core.ecosystemSrc` is the source the composition
    # being built supplies for an ecosystem: the default it declares,
    # else the source it pins under that name, else null. An overlay
    # may decide the names it adds from it, and an entry a project
    # contributes reads the source of the composition that composes
    # it, not the source of the project that registered it.
    lifecycleEcosystemSrcIsTheSourceOfTheComposingComposition =
      let
        reader = {
          imports = [ ];
          overlay =
            _final: prev:
            let
              supplied = prev.caisson-core.ecosystemSrc;
            in
            {
              ${"from-${supplied "probe"}"} = true;
              probeSources = builtins.map supplied [
                "probe"
                "pinned"
                "absent"
              ];
            };
        };
        project = mkLibAll {
          dependencies.project-probe = "project";
          defaultEcosystemSrc = dependencies: { probe = dependencies.project-probe; };
          libOverlays = _lib: { inherit reader; };
        };
        consumer = mkLibAll {
          dependencies.pinned = "consumer-pin";
          dependencies.probe = "shadowed";
          dependencies.consumer-probe = "consumer";
          defaultEcosystemSrc = dependencies: { probe = dependencies.consumer-probe; };
          projects = _dependencies: {
            dep.libOverlays = {
              inherit (project.caisson-core.libManifest.libOverlays) reader;
            };
          };
        };
      in
      project.from-project
      &&
        project.probeSources == [
          "project"
          null
          null
        ]
      && consumer.from-consumer
      && !(consumer ? from-project)
      &&
        consumer.probeSources == [
          "consumer"
          "consumer-pin"
          null
        ]
      && consumer.caisson-core.ecosystemSrc "probe" == "consumer";

    # Registering under the key an overlay imports replaces the
    # imported entry: one key names one entry, and the registration
    # is the one composed.
    lifecycleRegistrationReplacesAnImportedEntry =
      let
        composed = mkLibAll {
          dependencies = { };
          libOverlays = lib: {
            lib-from-source = lib.caisson-core.mkLibOverlay (
              { ... }: { overlay = _final: _prev: { stubIncrement = n: n * 3; }; }
            );
            probe = lib.caisson-core.mkLibOverlay (
              { mkLibOverlay, ... }:
              {
                imports = [ (mkLibOverlay ./fixtures/lib-from-source // { key = "lib-from-source"; }) ];
                overlay = final: _prev: { viaUpstream = final.stubIncrement 2; };
              }
            );
          };
        };
      in
      composed.viaUpstream == 6
      &&
        builtins.attrNames composed.caisson-core.libManifest.libOverlays == coreNames
        ++ [
          "lib-from-source"
          "probe"
        ];

    # A registered overlay reads the dependencies of its composition
    # through `closure-lib`, inside its `overlay` function.
    lifecycleOverlayReadsDependenciesThroughClosureLib =
      let
        composed = mkLibAll {
          dependencies = {
            probe = 42;
          };
          libOverlays = lib: {
            a = lib.caisson-core.mkLibOverlay (
              { closure-lib, ... }:
              {
                overlay = _final: _prev: {
                  seen = closure-lib.caisson-core.libManifest.dependencies.probe;
                };
              }
            );
          };
        };
      in
      composed.seen == 42;

    # The closure attribute set of a registered file holds the composed
    # lib and the registration helpers for its kind of file.
    lifecycleClosureAttributeNames =
      let
        composed = mkLibAll {
          dependencies = { };
          libOverlays = lib: {
            a = lib.caisson-core.mkLibOverlay (closure: {
              overlay = _final: _prev: { closureNames = builtins.attrNames closure; };
            });
          };
        };
        pkgOverlayNames =
          (composed.caisson-core.mkPkgOverlay (closure: {
            overlay = _final: _prev: { names = builtins.attrNames closure; };
          })).overlay
            null
            null;
        moduleNames =
          (composed.caisson-core.mkModule "nixos" (closure: {
            names = builtins.attrNames closure;
          })).names or null;
      in
      composed.closureNames == [
        "closure-lib"
        "mkLibOverlay"
        "mkModule"
      ]
      &&
        pkgOverlayNames.names == [
          "closure-lib"
          "mkPkgOverlay"
        ]
      &&
        moduleNames == [
          "closure-lib"
          "mkModule"
        ];

    lifecycleInjectsMachinery =
      let
        composed = core.mkLib {
          dependencies = { };
        };
      in
      builtins.isFunction composed.caisson-core.mkLib
      && builtins.isFunction composed.caisson-core.mkLibOverlay
      && builtins.isFunction (composed.caisson-core.mkModule "nixos")
      && builtins.isFunction composed.caisson-core.importApply
      && builtins.isFunction composed.caisson-core.compose
      && builtins.isFunction composed.caisson-core.resolve
      && !(composed.caisson-core ? partitionExtraInputs)
      && !(composed.caisson-core ? pins)
      && !(composed.caisson-core ? callFlake)
      && builtins.isFunction composed.caisson-core.mkModules
      && builtins.isFunction composed.caisson-core.mkLibOverlays
      && builtins.isFunction composed.caisson-core.mkPkgOverlay
      && builtins.isFunction composed.caisson-core.mkPkgOverlays
      && builtins.isFunction composed.caisson-core.defaultDirs
      && builtins.isFunction composed.caisson-core.pkgOverlaysFor
      && composed.caisson-core.libManifest.modules == { };

    # The registries are in the manifest of a library and nowhere else
    # in it, and no function lets a lib overlay add to them.
    lifecycleKeepsTheRegistriesInTheManifest =
      let
        composed = core.mkLib {
          dependencies = { };
        };
      in
      builtins.all (name: !(composed.caisson-core ? ${name})) [
        "modules"
        "configs"
        "classes"
        "libOverlays"
        "pkgOverlays"
        "contributeModules"
        "contributeClasses"
      ];

    lifecycleOverlayClosureCarriesLib =
      let
        composed = mkLibAll {
          dependencies = { };
          libOverlays = lib: {
            marker = lib.caisson-core.mkLibOverlay (
              { ... }: { overlay = _final: _prev: { marker = "composed"; }; }
            );
            probe = lib.caisson-core.mkLibOverlay (
              { closure-lib, ... }:
              {
                overlay = _final: _prev: { probe = closure-lib.marker; };
              }
            );
          };
        };
      in
      composed.probe == "composed";

    readersMkModulesReadsClassDirectories =
      let
        composed = core.mkLib {
          dependencies = { };
          modules = lib: lib.caisson-core.mkModules ./fixtures/modules-dir;
        };
        registry = composed.caisson-core.libManifest.modules;
        origin = m: (builtins.head m.imports).config.origin;
      in
      builtins.attrNames registry == [
        "flake"
        "generic"
        "structural"
      ]
      && origin registry.flake.default == "flake-default"
      && origin registry.generic.core == "generic-core"
      # A symlinked entry registers under the class it sits in.
      && origin registry.structural.core == "generic-core"
      && registry.structural.core.key == builtins.toString ./fixtures/modules-dir/structural/core;

    readersMkModulesRegistersConfigs =
      let
        composed = core.mkLib {
          dependencies = { };
          configs = lib: lib.caisson-core.mkModules ./fixtures/modules-dir;
        };
      in
      (builtins.head composed.caisson-core.libManifest.configs.flake.default.imports).config.origin
      == "flake-default";

    readersMkModulesRefusesAStrayFile =
      let
        composed = core.mkLib {
          dependencies = { };
        };
      in
      builtins.isAttrs (composed.caisson-core.mkModules ./fixtures/modules-dir)
      && throws (composed.caisson-core.mkModules ./fixtures/modules-dir-stray);

    # A file beside the class directories is listed as a class that
    # holds one entry under its name, and reading that entry throws.
    # Listing the classes and their entries reads none of them, so the
    # registry of a modules directory with a stray file at that level
    # evaluates where the stray entry is not read.
    readersMkModulesListsAStrayFileBesideTheClasses =
      let
        composed = core.mkLib {
          dependencies = { };
          modules = lib: lib.caisson-core.mkModules ./fixtures/modules-dir-stray-class;
        };
        registry = composed.caisson-core.libManifest.modules;
        listed = builtins.mapAttrs (_: builtins.attrNames) registry;
      in
      builtins.deepSeq listed listed == {
        flake = [ "default" ];
        "README.md" = [ "README.md" ];
      }
      && (builtins.head registry.flake.default.imports).config.origin == "flake-default"
      && throws registry."README.md"."README.md";

    readersMkModulesRefusesAnEntryWithoutDefault =
      let
        composed = core.mkLib {
          dependencies = { };
        };
      in
      throws (composed.caisson-core.mkModules ./fixtures/modules-dir-empty-entry);

    # A symlink is read as what it points to, at both levels of a
    # modules directory: a symlink to a directory is a class or an
    # entry, and a symlink to a file or to nothing is a stray entry.
    # Listing the classes and their entries reads none of the stray
    # entries, and reading each of them throws.
    readersMkModulesReadsASymlinkAsWhatItPointsTo =
      let
        composed = core.mkLib {
          dependencies = { };
          modules = lib: lib.caisson-core.mkModules ./fixtures/modules-dir-symlinks;
        };
        registry = composed.caisson-core.libManifest.modules;
        listed = builtins.mapAttrs (_: builtins.attrNames) registry;
        origin = m: (builtins.head m.imports).config.origin;
      in
      builtins.deepSeq listed listed == {
        dangling = [ "dangling" ];
        flake = [
          "dangling"
          "default"
          "linked"
          "notes.md"
        ];
        linked-class = [ "core" ];
        "notes.md" = [ "notes.md" ];
      }
      && origin registry.flake.default == "flake-default"
      && origin registry.flake.linked == "generic-core"
      && origin registry.linked-class.core == "generic-core"
      && throws registry.flake.dangling
      && throws registry.flake."notes.md"
      && throws registry.dangling.dangling
      && throws registry."notes.md"."notes.md";

    # A function whose first argument requires an attribute the closure
    # attrset does not hold is refused with a message, which a caller
    # can catch, for a module, a lib overlay and a package overlay. A
    # function that takes the closure attrset is applied to it.
    closureLayerRequiresOnlyTheClosureAttrset =
      let
        composed = core.mkLib {
          dependencies = { };
        };
        module = composed.caisson-core.mkModule "nixos" ./fixtures/module-without-closure;
        closed = composed.caisson-core.mkModule "nixos" (
          {
            closure-lib,
            optional ? null,
            ...
          }:
          {
            config.origin = "closed";
          }
        );
      in
      throws (builtins.head module.imports)
      && throws (composed.caisson-core.mkModule "nixos" ({ config, ... }: { }))
      && throws (composed.caisson-core.mkLibOverlay ({ final, ... }: { overlay = _: _: { }; }))
      && throws (composed.caisson-core.mkPkgOverlay ({ pkgs, ... }: { overlay = _: _: { }; }))
      && closed.config.origin == "closed"
      && (composed.caisson-core.mkPkgOverlay ({ closure-lib, ... }: { overlay = _: _: { }; })) ? overlay;

    readersMkLibOverlaysReadsEntries =
      let
        composed = mkLibAll {
          dependencies = { };
          libOverlays = lib: lib.caisson-core.mkLibOverlays ./fixtures/lib-overlays-dir;
        };
      in
      composed.fromDefault
      && composed.fromExtra
      &&
        builtins.attrNames composed.caisson-core.libManifest.libOverlays == coreNames
        ++ [
          "default"
          "extra"
        ];

    readersMkLibOverlaysRefusesAStrayFile = throws (
      core.mkLibOverlays ./fixtures/lib-overlays-dir-stray
    );

    # A symlink among the entries of an overlays directory is read as
    # what it points to: a symlink to a directory is an entry, and a
    # symlink to a file or to nothing is listed and throws when read.
    readersOverlayReadersReadASymlinkAsWhatItPointsTo =
      let
        libOverlays = core.mkLibOverlays ./fixtures/lib-overlays-dir-symlinks;
        pkgOverlays = core.mkPkgOverlays ./fixtures/lib-overlays-dir-symlinks;
        names = [
          "dangling"
          "default"
          "helper.nix"
          "linked"
        ];
        reads = registry: builtins.isAttrs registry.default && builtins.isAttrs registry.linked;
        refuses = registry: throws registry.dangling && throws registry."helper.nix";
      in
      builtins.attrNames libOverlays == names
      && builtins.attrNames pkgOverlays == names
      && reads libOverlays
      && reads pkgOverlays
      && refuses libOverlays
      && refuses pkgOverlays;

    # A directory to read that is a symlink to a file, or a symlink
    # that points to nothing, throws when it is listed.
    readersRefuseADirectoryThatIsNotADirectory =
      throws (core.mkModules ./fixtures/modules-dir-symlinks/notes.md)
      && throws (core.mkLibOverlays ./fixtures/modules-dir-symlinks/dangling)
      && throws (core.mkPkgOverlays ./fixtures/modules-dir-symlinks/flake/notes.md);

    # Package overlays: registered in mkLib beside libOverlays, keyed by
    # registry name, recorded in the manifest, applied by nothing here.
    pkgOverlaysRegisterFromAFunction =
      let
        composed = core.mkLib {
          dependencies = { };
          pkgOverlays = lib: {
            hello = lib.caisson-core.mkPkgOverlay ({ ... }: { overlay = _final: _prev: { hello = "hi"; }; });
          };
        };
        entry = composed.caisson-core.libManifest.pkgOverlays.hello;
      in
      entry.key == "hello"
      && entry.origin == null
      && entry.project == null
      && entry.imports == [ ]
      && (applyPkgOverlays (composed.caisson-core.pkgOverlaysFor [ entry ])).hello == "hi"
      && (core.mkLib { dependencies = { }; }).caisson-core.libManifest.pkgOverlays == { };

    pkgOverlaysRefuseNonFunction =
      !(builtins.tryEval (
        builtins.seq (core.mkLib {
          dependencies = { };
          pkgOverlays = { };
        }) true
      )).success;

    readersMkPkgOverlaysReadsEntries =
      let
        registry = pkgOverlayProducer.caisson-core.libManifest.pkgOverlays;
        applied = applyPkgOverlays (core.pkgOverlaysFor [ registry.default ]);
      in
      builtins.attrNames registry == [
        "default"
        "extra"
      ]
      && registry.default.origin == toString ./fixtures/pkg-overlays-dir/default
      && builtins.map (i: i.key) registry.default.imports == [ "extra" ]
      # The import is applied before its importer.
      && applied.base == "extra+base";

    readersMkPkgOverlaysRefusesAStrayFile = throws (
      core.mkPkgOverlays ./fixtures/lib-overlays-dir-stray
    );

    # A directory that does not exist registers nothing.
    readersMissingDirectoryRegistersNothing =
      core.mkModules ./fixtures/absent == { }
      && core.mkLibOverlays ./fixtures/absent == { }
      && core.mkPkgOverlays ./fixtures/absent == { }
      && core.mkEvalDataDirs ./fixtures/absent == { }
      && core.mkSourceDirs ./fixtures/absent == { };

    # `mkEvalDataDirs` reads `<dir>/<kind>/<name>`, and each entry is
    # the directory itself, a path value, whatever it holds: no
    # default.nix is needed, and nothing is copied to the store. A
    # symlink to a directory is an entry.
    readersMkEvalDataDirsReadsKindDirectories =
      let
        composed = core.mkLib {
          dependencies = { };
          evalDataDirs = lib: lib.caisson-core.mkEvalDataDirs ./fixtures/data-dirs;
        };
        registry = composed.caisson-core.libManifest.evalDataDirs;
      in
      builtins.mapAttrs (_: builtins.attrNames) registry == {
        flake-pins = [ "dev" ];
        ssh-keys = [
          "admins"
          "linked"
        ];
      }
      && builtins.isPath registry.flake-pins.dev
      && registry.flake-pins.dev == ./fixtures/data-dirs/flake-pins/dev
      && registry.ssh-keys.linked == ./fixtures/data-dirs/ssh-keys/linked
      && builtins.readFile (registry.ssh-keys.admins + "/key.pub") == "ssh-ed25519 AAAA admin\n"
      && (import (registry.ssh-keys.linked + "/flake.nix")) ? outputs;

    # `mkSourceDirs` reads the same layout, and each entry is the
    # directory as a path, which a derivation that interpolates it
    # copies alone.
    readersMkSourceDirsGivesEachEntryAsAPath =
      let
        registry = core.mkSourceDirs ./fixtures/data-dirs;
        admins = registry.ssh-keys.admins;
      in
      builtins.isPath admins
      && admins == ./fixtures/data-dirs/ssh-keys/admins
      && builtins.match "${builtins.storeDir}/[a-z0-9]{32}-admins" "${admins}" != null
      && builtins.readFile (admins + "/key.pub") == "ssh-ed25519 AAAA admin\n";

    # A source directory keeps its name in the registry, whatever bytes
    # it holds.
    readersMkSourceDirsKeepTheDirectoryName =
      let
        registry = core.mkSourceDirs ./fixtures/source-dir-names;
      in
      builtins.attrNames registry.crates == [
        ".-dotted"
        "has space&more"
      ]
      && registry.crates."has space&more" == ./fixtures/source-dir-names/crates + "/has space&more"
      && builtins.readFile (registry.crates."has space&more" + "/main.rs") == "fn main() {}\n";

    # The constructors take a path, and refuse anything else.
    readersDataDirConstructorsTakeAPath =
      core.mkEvalDataDir ./fixtures/data-dirs/flake-pins/dev == ./fixtures/data-dirs/flake-pins/dev
      && throws (core.mkEvalDataDir (toString ./fixtures/data-dirs/flake-pins/dev))
      && throws (core.mkSourceDir (toString ./fixtures/data-dirs/flake-pins/dev))
      && throws (core.mkSourceDir { });

    # A file beside the kind directories is listed as a kind that holds
    # one entry under its name, and a file beside the entries of a kind
    # is listed as an entry. Listing reads neither, and reading either
    # throws, as in a modules directory.
    readersDataDirsListAStrayEntry =
      let
        evalDataDirs = core.mkEvalDataDirs ./fixtures/data-dirs-stray;
        sourceDirs = core.mkSourceDirs ./fixtures/data-dirs-stray;
        listed = builtins.mapAttrs (_: builtins.attrNames);
      in
      listed evalDataDirs == {
        "README.md" = [ "README.md" ];
        ssh-keys = [
          "admins"
          "notes.md"
        ];
      }
      && listed sourceDirs == listed evalDataDirs
      && evalDataDirs.ssh-keys.admins == ./fixtures/data-dirs-stray/ssh-keys/admins
      && sourceDirs.ssh-keys.admins == ./fixtures/data-dirs-stray/ssh-keys/admins
      && throws evalDataDirs."README.md"."README.md"
      && throws evalDataDirs.ssh-keys."notes.md"
      && throws sourceDirs."README.md"."README.md"
      && throws sourceDirs.ssh-keys."notes.md";

    # A directory registry of mkLib takes a function of the bootstrap
    # lib that returns an attribute set.
    readersDataDirArgumentsAreFunctions =
      let
        refused =
          args:
          throws
            (core.mkLib (
              {
                dependencies = { };
              }
              // args
            )).caisson-core.libManifest;
      in
      refused { evalDataDirs = { }; }
      && refused { sourceDirs = { }; }
      && refused { evalDataDirs = _: [ ]; }
      && refused { sourceDirs = _: "x"; };

    # Each kind of a data directory registry is an attribute set, and
    # each entry a path or a string with store-path context, as the
    # entry constructors return them. A kind or an entry of another
    # shape is refused when it is read, and the other entries read.
    readersDataDirEntriesAreChecked =
      let
        manifestOf =
          registrations:
          (core.mkLib {
            dependencies = { };
            evalDataDirs = _: registrations;
            sourceDirs = _: registrations;
          }).caisson-core.libManifest;
        given = manifestOf {
          ssh-keys = {
            admins = core.mkEvalDataDir ./fixtures/data-dirs/ssh-keys/admins;
            copied = builtins.path { path = ./fixtures/data-dirs/ssh-keys/admins; };
            number = 3;
            plain = "/data/ssh-keys/admins";
          };
          oneLevel = ./fixtures/data-dirs/ssh-keys;
        };
        refusedIn =
          manifest:
          throws manifest.evalDataDirs.ssh-keys.number
          && throws manifest.evalDataDirs.ssh-keys.plain
          && throws manifest.evalDataDirs.oneLevel
          && manifest.evalDataDirs.ssh-keys.admins == ./fixtures/data-dirs/ssh-keys/admins
          && builtins.hasContext manifest.evalDataDirs.ssh-keys.copied;
      in
      refusedIn given
      && refusedIn {
        evalDataDirs = given.sourceDirs;
      }
      &&
        builtins.attrNames given.evalDataDirs.ssh-keys == [
          "admins"
          "copied"
          "number"
          "plain"
        ]
      # An entry a project contributes is checked as a local one is.
      &&
        throws
          (core.mkLib {
            dependencies = { };
            projects = _: { dep.sourceDirs.rust-crates.app = "app"; };
          }).caisson-core.libManifest.sourceDirs.rust-crates."dep/app";

    # A kind a project contributes is checked as a local one is, and so
    # is the registry it belongs to. A refused kind leaves the other
    # kinds of the registry readable.
    readersContributedDataDirKindsAreChecked =
      let
        manifestWith =
          project:
          (core.mkLib {
            dependencies = { };
            projects = _: { dep = project; };
          }).caisson-core.libManifest;
        oneLevel = manifestWith {
          evalDataDirs = {
            ssh-keys = ./fixtures/data-dirs/ssh-keys;
            flake-pins.dev = ./fixtures/data-dirs/flake-pins/dev;
          };
        };
      in
      throws oneLevel.evalDataDirs.ssh-keys
      && throws oneLevel.evalDataDirProjects.ssh-keys
      && oneLevel.evalDataDirs.flake-pins."dep/dev" == ./fixtures/data-dirs/flake-pins/dev
      && throws (manifestWith { sourceDirs.rust-crates = "app"; }).sourceDirs.rust-crates
      && throws (manifestWith { evalDataDirs = ./fixtures/data-dirs; }).evalDataDirs;

    # A consumed project's data directories join under
    # `<kind>.<project>/<name>`, beside the local registrations, which
    # win a collision, with the project of each entry beside the
    # registry, as the modules of a project join. A project contributes
    # them through the exports of its manifest, or as attributes of
    # its own.
    readersDataDirsFromProjects =
      let
        exporting = {
          caisson.manifest = {
            _type = "caisson-manifest";
            outputs.exports = {
              evalDataDirs.flake-pins.dev = ./fixtures/data-dirs/flake-pins/dev;
              sourceDirs.rust-crates.app = app;
            };
          };
        };
        app = core.mkSourceDir ./fixtures/data-dirs/ssh-keys/admins;
        plain = {
          evalDataDirs.ssh-keys.admins = ./fixtures/data-dirs/ssh-keys/admins;
        };
        composed = core.mkLib {
          dependencies = { };
          name = "here";
          projects = _: {
            inherit exporting plain;
          };
          evalDataDirs = _: {
            flake-pins.local = ./fixtures/data-dirs/ssh-keys/admins;
            ssh-keys."plain/admins" = ./fixtures/data-dirs/flake-pins/dev;
          };
        };
        manifest = composed.caisson-core.libManifest;
        registryKeys = builtins.filter (key: builtins.match "(evalDataDirs|sourceDirs)[.].*" key != null) (
          builtins.map (event: event.key) (
            builtins.filter (event: event.operation == "registry") manifest.history
          )
        );
      in
      manifest.evalDataDirs == {
        flake-pins = {
          "exporting/dev" = ./fixtures/data-dirs/flake-pins/dev;
          local = ./fixtures/data-dirs/ssh-keys/admins;
        };
        ssh-keys."plain/admins" = ./fixtures/data-dirs/flake-pins/dev;
      }
      &&
        manifest.evalDataDirProjects == {
          flake-pins = {
            "exporting/dev" = "exporting";
            local = null;
          };
          ssh-keys."plain/admins" = null;
        }
      &&
        manifest.sourceDirs == {
          rust-crates."exporting/app" = app;
        }
      &&
        manifest.sourceDirProjects == {
          rust-crates."exporting/app" = "exporting";
        }
      &&
        registryKeys == [
          "evalDataDirs.flake-pins.exporting/dev"
          "evalDataDirs.flake-pins.local"
          "evalDataDirs.ssh-keys.plain/admins"
          "sourceDirs.rust-crates.exporting/app"
        ];

    # `defaultDirs root` gives each mkLib argument that the layout ties
    # to a directory, and each gives the registrations the call site
    # written by hand gives: the same names, keys and files.
    readersDefaultDirsGivesTheHandForms =
      let
        dirs = core.defaultDirs ./fixtures/default-dirs;
        byDirs = core.mkLib {
          dependencies = { };
          root = rootAt ./fixtures/default-dirs;
          conventions = core.defaultDirs;
        };
        byHand = core.mkLib {
          dependencies = { };
          modules = lib: lib.caisson-core.mkModules ./fixtures/default-dirs/modules;
          configs = lib: lib.caisson-core.mkModules ./fixtures/default-dirs/configs;
          libOverlays = lib: lib.caisson-core.mkLibOverlays ./fixtures/default-dirs/lib-overlays;
          pkgOverlays = lib: lib.caisson-core.mkPkgOverlays ./fixtures/default-dirs/pkg-overlays;
          evalDataDirs = lib: lib.caisson-core.mkEvalDataDirs ./fixtures/default-dirs/eval-data-dirs;
          sourceDirs = lib: lib.caisson-core.mkSourceDirs ./fixtures/default-dirs/source-dirs;
          packages = lib: lib.caisson-core.mkPackages ./fixtures/default-dirs/packages;
        };
        modulesOf = builtins.mapAttrs (
          _class:
          builtins.mapAttrs (
            _name: module: {
              inherit (module) key;
              inherit ((builtins.head module.imports).config) origin;
            }
          )
        );
        overlaysOf = builtins.mapAttrs (
          _name: entry: {
            key = entry.key or null;
            origin = entry.origin or null;
          }
        );
        registries =
          composed:
          let
            manifest = composed.caisson-core.libManifest;
          in
          {
            modules = modulesOf manifest.modules;
            configs = modulesOf manifest.configs;
            libOverlays = overlaysOf manifest.libOverlays;
            pkgOverlays = overlaysOf manifest.pkgOverlays;
            inherit (manifest) evalDataDirs sourceDirs;
            packages = builtins.map (entry: {
              inherit (entry) attrPath project;
            }) manifest.packages;
          };
        registered = registries byDirs;
      in
      builtins.attrNames dirs == [
        "configs"
        "evalDataDirs"
        "libOverlays"
        "modules"
        "packages"
        "pkgOverlays"
        "sourceDirs"
      ]
      && registered == registries byHand
      && registered.modules.generic.core.origin == "default-dirs-module"
      && registered.configs.flake.default.origin == "default-dirs-config"
      && registered.libOverlays.default.origin == toString ./fixtures/default-dirs/lib-overlays/default
      && registered.pkgOverlays.default.origin == toString ./fixtures/default-dirs/pkg-overlays/default
      && registered.evalDataDirs.flake-pins.dev == ./fixtures/default-dirs/eval-data-dirs/flake-pins/dev
      &&
        registered.sourceDirs.rust-crates.app == ./fixtures/default-dirs/source-dirs/rust-crates/app
      &&
        registered.packages == [
          {
            attrPath = [ "hello" ];
            project = null;
          }
        ]
      && byDirs.fromDefaultDirs
      &&
        (applyPkgOverlays (core.pkgOverlaysFor [ byDirs.caisson-core.libManifest.pkgOverlays.default ]))
        .fromDefaultDirs == "pkg";

    # Every argument is there whatever the root holds; one whose
    # directory does not exist registers nothing.
    readersDefaultDirsWithMissingDirectories =
      let
        manifest =
          (core.mkLib {
            dependencies = { };
            root = rootAt ./fixtures/default-dirs-modules-only;
            conventions = core.defaultDirs;
          }).caisson-core.libManifest;
      in
      builtins.attrNames manifest.modules == [ "generic" ]
      && manifest.configs == { }
      && builtins.attrNames manifest.libOverlays == coreNames
      && manifest.pkgOverlays == { }
      && manifest.evalDataDirs == { }
      && manifest.sourceDirs == { };

    # A registry argument that the call gives wins over `conventions`.
    # It reads the root's path from the manifest of the library it is
    # handed and adds entries to what the directory holds; `conventions`
    # gives the arguments the call leaves out.
    readersDefaultDirsExtendThroughTheRootPath =
      let
        composed = mkLibAll {
          dependencies = { };
          root = rootAt ./fixtures/default-dirs;
          conventions = core.defaultDirs;
          modules =
            lib:
            lib.caisson-core.mkModules (lib.caisson-core.libManifest.root.path + "/modules")
            // {
              structural.extra = lib.caisson-core.mkModule "structural" ./fixtures/modules-dir/generic/core;
            };
          libOverlays =
            lib:
            lib.caisson-core.mkLibOverlays (lib.caisson-core.libManifest.root.path + "/lib-overlays")
            // {
              extra = lib.caisson-core.mkLibOverlay ./fixtures/lib-overlays-dir/extra;
            };
        };
        manifest = composed.caisson-core.libManifest;
      in
      builtins.attrNames manifest.modules == [
        "generic"
        "structural"
      ]
      && (builtins.head manifest.modules.structural.extra.imports).config.origin == "generic-core"
      && composed.fromDefaultDirs
      && composed.fromExtra;

    # `conventions` is called with the root's `path`, and each registry
    # argument the call leaves out or passes as null takes its field.
    lifecycleConventionsFillFromTheRootPath =
      let
        seen = path: {
          modules = lib: lib.caisson-core.mkModules (path + "/modules");
          libOverlays = lib: lib.caisson-core.mkLibOverlays (path + "/lib-overlays");
        };
        composed = mkLibAll {
          dependencies = { };
          root = rootAt ./fixtures/default-dirs;
          conventions = seen;
          configs = null;
        };
        manifest = composed.caisson-core.libManifest;
      in
      (builtins.head manifest.modules.generic.core.imports).config.origin == "default-dirs-module"
      && composed.fromDefaultDirs
      && manifest.configs == { }
      && manifest.root.path == ./fixtures/default-dirs;

    # `mkPackages` reads a packages directory into one entry per
    # directory, in the order of the names, with the name parsed as an
    # attribute path, a quoted segment keeping its dot,
    # and leaves out a file beside them. `mkShardedPackages` reads the
    # directories one level down. A directory that does not exist
    # holds no packages. The entries of a library without a project
    # name have a null project.
    packagesReadersReadTheLayout =
      let
        flatDir = ./fixtures/packages/flat;
        shardedDir = ./fixtures/packages/sharded;
        flat = core.mkPackages flatDir;
        sharded = core.mkShardedPackages shardedDir;
      in
      builtins.map (entry: entry.attrPath) flat == [
        [
          "kdePackages"
          "qtTopside"
        ]
        [
          "nodePackages"
          "foo.js"
        ]
        [ "topside" ]
      ]
      && builtins.all (entry: entry.project == null && entry._type == "caisson-package") flat
      && builtins.map (entry: entry.attrPath) sharded == [
        [ "hello" ]
        [
          "kdePackages"
          "qtTopside"
        ]
        [ "topside" ]
      ]
      && core.mkPackages ./fixtures/packages/absent == [ ]
      && core.mkShardedPackages ./fixtures/packages/absent == [ ];

    # `mkRawPackages` makes one entry per attribute of a set of package
    # functions, in the order of the keys, each key parsed as an
    # attribute path. The entries of `mkPackages` are the ones
    # `mkRawPackages` makes of the functions `mkPackage` makes of the
    # files: the same fields, and functions that take the same
    # arguments and return the same value. A value that is not a
    # function is refused where its package is forced.
    packagesRawEntriesMatchTheReaders =
      let
        flatDir = ./fixtures/packages/flat;
        fromDir = core.mkPackages flatDir;
        raw = core.mkRawPackages {
          topside = core.mkPackage (flatDir + "/topside/package.nix");
          "kdePackages.qtTopside" = core.mkPackage (flatDir + "/kdePackages.qtTopside/package.nix");
          "nodePackages.\"foo.js\"" = core.mkPackage (flatDir + ''/nodePackages."foo.js"/package.nix'');
        };
        fieldsOf = builtins.map (entry: builtins.removeAttrs entry [ "package" ]);
        callsOf = builtins.map (entry: {
          args = builtins.functionArgs entry.package;
          value = entry.package { hello = "the hello package"; };
        });
        bad = core.mkRawPackages {
          fine = { hello }: hello;
          broken = ./fixtures/packages/flat/topside/package.nix;
        };
      in
      fieldsOf raw == fieldsOf fromDir
      && callsOf raw == callsOf fromDir
      && builtins.map (entry: entry.attrPath) bad == [
        [ "broken" ]
        [ "fine" ]
      ]
      && throws (builtins.head bad).package
      && !(throws (builtins.elemAt bad 1).package);

    # An attribute path as a directory name writes it: a quoted segment
    # keeps its dot, and a backslash in quotes escapes the byte after
    # it. An unquoted segment takes any byte but a dot or a double
    # quote. An empty segment, a quote left open, or text after a
    # closing quote is refused.
    packagesAttrPathsParseNixSyntax =
      let
        attrPathOf = (import ../lib-overlays/readers/packages.nix).attrPathOf "the name of a package";
      in
      attrPathOf ''a."b\"c".d'' == [
        "a"
        "b\"c"
        "d"
      ]
      && attrPathOf "1password" == [ "1password" ]
      &&
        attrPathOf "x.gtk+" == [
          "x"
          "gtk+"
        ]
      && throws (attrPathOf "a..b")
      && throws (attrPathOf ''a."b'')
      && throws (attrPathOf ''"a"b'')
      && throws (attrPathOf ".a")
      && throws (attrPathOf "a.")
      &&
        attrPathOf ''"".a'' == [
          ""
          "a"
        ];

    # mkLib records the entries its `packages` registry returns in the
    # manifest of every stage, each with the project's name, and a call
    # without `packages` records none.
    lifecyclePackagesInTheManifest =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe";
          packages = lib: lib.caisson-core.mkPackages ./fixtures/packages/flat;
          # The function of a registry argument takes the entries from
          # the lib it receives.
          pkgOverlays = lib: {
            probe = lib.caisson-core.mkPkgOverlay (_: {
              overlay = _: _: {
                seen = builtins.length lib.caisson-core.libManifest.packages;
              };
            });
          };
        };
        manifest = composed.caisson-core.libManifest;
      in
      builtins.map (entry: entry.attrPath) manifest.packages == [
        [
          "kdePackages"
          "qtTopside"
        ]
        [
          "nodePackages"
          "foo.js"
        ]
        [ "topside" ]
      ]
      && builtins.all (entry: entry.project == "probe") manifest.packages
      && (manifest.pkgOverlays.probe.overlay { } { }).seen == 3
      && (core.mkLib { dependencies = { }; }).caisson-core.libManifest.packages == [ ]
      # The entries of `mkRawPackages` record the project too.
      &&
        builtins.map (entry: [
          entry.attrPath
          entry.project
        ])
          (core.mkLib {
            dependencies = { };
            name = "probe";
            packages =
              lib:
              lib.caisson-core.mkRawPackages {
                "tools.greet" = { hello }: hello;
              };
          }).caisson-core.libManifest.packages == [
          [
            [
              "tools"
              "greet"
            ]
            "probe"
          ]
        ];

    # A lib overlay that replaces a constructor in `caisson-core`
    # changes the entries the readers make with it: `mkPackage` the
    # package entries of `mkPackages` and `mkShardedPackages`,
    # `mkModule` the modules of `mkModules`, and `mkPkgOverlay` the
    # package overlays of `mkPkgOverlays`.
    lifecycleReadersCallTheReplacedConstructors =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe";
          libOverlays = lib: {
            default = lib.caisson-core.mkLibOverlay (_: {
              overlay = _final: prev: {
                caisson-core = prev.caisson-core // {
                  mkPackage = file: _args: { replacedPackage = file; };
                  mkModule = class: _file: { replacedModule = class; };
                  mkPkgOverlay = _file: {
                    imports = [ ];
                    overlay = _: _: { replacedPkgOverlay = true; };
                  };
                };
              };
            });
          };
          packages =
            lib:
            lib.caisson-core.mkPackages ./fixtures/packages/flat
            ++ lib.caisson-core.mkShardedPackages ./fixtures/packages/sharded;
          modules = lib: lib.caisson-core.mkModules ./fixtures/modules-dir;
          pkgOverlays = lib: lib.caisson-core.mkPkgOverlays ./fixtures/pkg-overlays-dir;
        };
        manifest = composed.caisson-core.libManifest;
      in
      builtins.all (
        entry:
        builtins.match ".*/package\\.nix" (toString (entry.package { }).replacedPackage) != null
      ) manifest.packages
      && builtins.length manifest.packages == 6
      && manifest.modules.generic.core == { replacedModule = "generic"; }
      && (manifest.pkgOverlays.default.overlay { } { }).replacedPkgOverlay
      && (manifest.pkgOverlays.extra.overlay { } { }).replacedPkgOverlay;

    # A package file takes the closure as its first argument list and
    # returns the function `callPackage` calls. `closure-lib` is the
    # library of the project, bound when the file is imported, so it is no
    # argument of that function, and `mkPackage` in the closure makes a
    # sub-package. A file without the closure layer is refused.
    lifecyclePackagesTakeTheClosure =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe";
          packages = lib: lib.caisson-core.mkPackages ./fixtures/packages-closure;
        };
        entries = composed.caisson-core.libManifest.packages;
        greet = (builtins.elemAt entries 1).package;
        bare = (builtins.elemAt entries 0).package;
        called = greet { };
      in
      builtins.functionArgs greet == { greeting = true; }
      && called.greeting == "hello"
      && called.entries == 2
      && builtins.functionArgs called.sub == { name = false; }
      && called.sub { name = "sub"; } == "sub"
      && throws bare;

    # `packages` that is not a function returning package entries is
    # refused, naming the argument.
    lifecyclePackagesRefused =
      let
        manifestOf =
          packages:
          (core.mkLib {
            dependencies = { };
            inherit packages;
          }).caisson-core.libManifest;
      in
      throws (manifestOf [ ]).packages
      && throws (manifestOf { a = ./fixtures/packages/package.nix; }).packages
      && throws (manifestOf (_lib: { })).packages
      && throws (builtins.deepSeq (manifestOf (_lib: [ { a = 1; } ])).packages true)
      && !(throws (manifestOf (lib: lib.caisson-core.mkPackages ./fixtures/packages/flat)).packages);

    # `conventions` fills `packages` where the call leaves it out, the
    # call wins where it gives it, and a `conventions` without the
    # field gives no packages.
    lifecyclePackagesFromConventions =
      let
        withPackages = _path: {
          packages = lib: lib.caisson-core.mkShardedPackages ./fixtures/packages/sharded;
        };
        without = path: { modules = lib: lib.caisson-core.mkModules (path + "/modules"); };
        attrPathsOf =
          args:
          builtins.map (entry: entry.attrPath)
            (core.mkLib (
              {
                dependencies = { };
                root = rootAt ./fixtures/packages;
              }
              // args
            )).caisson-core.libManifest.packages;
      in
      attrPathsOf { conventions = withPackages; } == [
        [ "hello" ]
        [
          "kdePackages"
          "qtTopside"
        ]
        [ "topside" ]
      ]
      &&
        attrPathsOf {
          conventions = withPackages;
          packages = lib: lib.caisson-core.mkPackages ./fixtures/packages/flat;
        } == attrPathsOf { packages = lib: lib.caisson-core.mkPackages ./fixtures/packages/flat; }
      && attrPathsOf { conventions = without; } == [ ];

    # A `conventions` written for another version of mkLib: a field it
    # does not give is no registration, and a field that names no
    # registry argument is ignored.
    lifecycleConventionsSkew =
      let
        older = path: {
          modules = lib: lib.caisson-core.mkModules (path + "/modules");
        };
        newer = path: {
          modules = lib: lib.caisson-core.mkModules (path + "/modules");
          aRegistryOfALaterVersion = throw "an unknown field was read";
        };
        manifestOf =
          conventions:
          (core.mkLib {
            dependencies = { };
            root = rootAt ./fixtures/default-dirs;
            inherit conventions;
          }).caisson-core.libManifest;
        registries = manifest: {
          modules = builtins.attrNames manifest.modules;
          inherit (manifest)
            configs
            pkgOverlays
            evalDataDirs
            sourceDirs
            pkgSets
            ;
          libOverlays = builtins.attrNames manifest.libOverlays;
        };
      in
      registries (manifestOf older) == {
        modules = [ "generic" ];
        configs = { };
        pkgOverlays = { };
        evalDataDirs = { };
        sourceDirs = { };
        pkgSets = { };
        libOverlays = coreNames;
      }
      && registries (manifestOf newer) == registries (manifestOf older);

    # `conventions` is refused without a root that names a path, when
    # it is not a function, and when it returns something other than an
    # attribute set.
    lifecycleConventionsRefused =
      let
        composedWith = args: core.mkLib ({ dependencies = { }; } // args);
      in
      throws (composedWith { conventions = core.defaultDirs; })
      && throws (composedWith {
        root = {
          outPath = ./fixtures/default-dirs;
          path = null;
        };
        conventions = core.defaultDirs;
      })
      && throws (composedWith {
        root = {
          outPath = ./fixtures/default-dirs;
        };
        conventions = core.defaultDirs;
      })
      && throws (composedWith {
        root = rootAt ./fixtures/default-dirs;
        conventions = core.defaultDirs ./fixtures/default-dirs;
      })
      && throws (composedWith {
        root = rootAt ./fixtures/default-dirs;
        conventions = _path: [ ];
      });

    # A consumed project's entries join under `<project>/<name>`, their
    # imports of siblings rekeyed with them, and each records the project.
    pkgOverlaysFromProjects =
      let
        registry = pkgOverlayConsumer.caisson-core.libManifest.pkgOverlays;
      in
      builtins.attrNames registry == [
        "local"
        "producer/default"
        "producer/extra"
      ]
      && builtins.map (i: i.key) registry."producer/default".imports == [ "producer/extra" ]
      && registry."producer/default".project == "producer"
      && (builtins.head registry."producer/default".imports).project == "producer"
      && registry.local.project == null;

    # The local view an export selector keeps: entries whose `project`
    # is null.
    pkgOverlaysLocalView =
      let
        registry = pkgOverlayConsumer.caisson-core.libManifest.pkgOverlays;
      in
      builtins.filter (name: registry.${name}.project == null) (builtins.attrNames registry) == [
        "local"
      ];

    # Imports first, each key once: the sibling a selected entry imports
    # is applied once even when it is selected as well.
    pkgOverlaysForOrdersImportsFirstAndDeduplicates =
      let
        registry = pkgOverlayConsumer.caisson-core.libManifest.pkgOverlays;
        overlays = core.pkgOverlaysFor [
          registry."producer/default"
          registry."producer/extra"
          registry.local
        ];
        applied = applyPkgOverlays overlays;
      in
      builtins.length overlays == 3
      && applied.base == "extra+base"
      && applied.local == "extra+base+local";

    # One key reached through two imports, with one origin, is one entry.
    pkgOverlaysForDeduplicatesAcrossImporters =
      let
        shared = {
          key = "shared";
          origin = "/shared";
          overlay = _final: prev: { count = (prev.count or 0) + 1; };
        };
        a = {
          key = "a";
          imports = [ shared ];
          overlay = _final: _prev: { };
        };
        b = {
          key = "b";
          imports = [ (shared // { imports = [ ]; }) ];
          overlay = _final: _prev: { };
        };
      in
      (applyPkgOverlays (
        core.pkgOverlaysFor [
          a
          b
        ]
      )).count == 1;

    # Two different entries under one key are refused.
    pkgOverlaysForRefusesTwoEntriesUnderOneKey =
      let
        shared = origin: {
          key = "shared";
          inherit origin;
          overlay = _final: _prev: { };
        };
      in
      throws (
        core.pkgOverlaysFor [
          {
            key = "a";
            imports = [ (shared "/one") ];
            overlay = _final: _prev: { };
          }
          {
            key = "b";
            imports = [ (shared "/two") ];
            overlay = _final: _prev: { };
          }
        ]
      )
      && throws (core.pkgOverlaysFor [ { overlay = _final: _prev: { }; } ]);

    # Two entries with different origins under one key are refused when
    # the walk meets the second entry through an import cycle, while the
    # first entry is on its path.
    composeRefusesTwoEntriesUnderOneKeyThroughACycle =
      let
        overlay = _final: _prev: { };
        second = {
          key = "a";
          origin = "/two";
          inherit overlay;
        };
        between = {
          key = "b";
          imports = [ second ];
          inherit overlay;
        };
        first = {
          key = "a";
          origin = "/one";
          imports = [ between ];
          inherit overlay;
        };
        # A cycle back to the same entry is not a clash.
        loop = {
          key = "a";
          origin = "/one";
          imports = [ (between // { imports = [ loop ]; }) ];
          inherit overlay;
        };
      in
      throws (compose { entries = [ first ]; }).lib && !throws (compose { entries = [ loop ]; }).lib;

    # An entry with no origin replaces an earlier entry with an origin
    # under the same key, and a later entry with an origin replaces it.
    composeEntryWithoutOriginReplacesAndIsReplaced =
      let
        withOrigin = {
          key = "k";
          origin = "/a.nix";
          overlay = _final: _prev: { v = "a"; };
        };
        withoutOrigin = {
          key = "k";
          overlay = _final: _prev: { v = "b"; };
        };
      in
      (compose {
        entries = [
          withOrigin
          withoutOrigin
        ];
      }).lib.v == "b"
      &&
        (compose {
          entries = [
            withoutOrigin
            withOrigin
          ];
        }).lib.v == "a";

    lifecycleLocalModulesRegister =
      let
        composed = core.mkLib {
          dependencies = { };
          modules = composedLib: {
            nixos.local = composedLib.caisson-core.mkModule "nixos" ({ ... }: { config.origin = "local"; });
          };
        };
      in
      composed.caisson-core.libManifest.modules.nixos.local.config.origin == "local";

    lifecycleConfigsRegister =
      let
        composed = core.mkLib {
          dependencies = { };
          configs = composedLib: {
            structural.top = composedLib.caisson-core.mkModule "structural" (
              { ... }: { config.origin = "top"; }
            );
          };
        };
      in
      composed.caisson-core.libManifest.configs.structural.top.config.origin == "top"
      && (core.mkLib { dependencies = { }; }).caisson-core.libManifest.configs == { };

    lifecycleConfigsRefusesNonFunction =
      !(builtins.tryEval (
        builtins.seq (core.mkLib {
          dependencies = { };
          configs = { };
        }) true
      )).success;

    lifecycleManifestCapturesMkLibFacts =
      let
        theDependencies = {
          probe = {
            outPath = ./fixtures/pins-plain-dir;
            pin.system = "flake";
          };
        };
        theRoot = {
          outPath = ./fixtures;
          dirty = false;
        };
        composed = core.mkLib {
          dependencies = theDependencies;
          root = theRoot;
          modules = composedLib: {
            nixos.local = composedLib.caisson-core.mkModule "nixos" ({ ... }: { config.origin = "local"; });
          };
          libOverlays = lib: {
            a = lib.caisson-core.mkLibOverlay ({ ... }: { overlay = _final: _prev: { }; });
          };
        };
        manifest = composed.caisson-core.libManifest;
      in
      builtins.attrNames manifest == [
        "_type"
        "ancestors"
        "childless"
        "children"
        "configs"
        "defaultEcosystemSrc"
        "defaultEcosystemSrcNames"
        "dependencies"
        "entries"
        "evalDataDirProjects"
        "evalDataDirs"
        "history"
        "inputs"
        "libOverlayImports"
        "libOverlayProjects"
        "libOverlays"
        "moduleProjects"
        "modules"
        "namespaces"
        "nearest"
        "packages"
        "parent"
        "pkgOverlayProjects"
        "pkgOverlays"
        "pkgSets"
        "projects"
        "root"
        "sourceDirProjects"
        "sourceDirs"
        "systems"
        "type"
      ]
      && manifest.type == "lib"
      && manifest.pkgSets == { }
      && manifest.childless == false
      && manifest.inputs == [ ]
      && manifest.parent == null
      && manifest.ancestors == [ ]
      && manifest.nearest == { }
      && manifest.children == { }
      && manifest.pkgOverlays == { }
      && manifest.packages == [ ]
      &&
        manifest.dependencies == {
          probe = theDependencies.probe // {
            upgrade = {
              updater = "native";
              args = { };
              position = null;
            };
          };
        }
      && manifest.root == theRoot
      && manifest.defaultEcosystemSrc == { }
      && manifest.systems == null
      && builtins.attrNames manifest.libOverlays == [ "a" ] ++ coreNames
      && builtins.attrNames manifest.modules == [ "nixos" ]
      && manifest.modules.nixos.local.config.origin == "local";

    # The phase manifests are present on every composed library;
    # mkLib fills in the lib manifest and leaves the others null.
    lifecyclePhaseManifestsArePresentAndNullUntilFilledIn =
      let
        composed = core.mkLib {
          dependencies = { };
        };
      in
      builtins.isAttrs composed.caisson-core.libManifest
      && composed.caisson-core.pkgsManifest == null
      && composed.caisson-core.evalManifest == null;

    # manifestOf finds the manifest in each shape a file may return,
    # and null where the value carries none.
    lifecycleManifestOfFindsTheManifest =
      let
        inherit (core) manifestOf;
        composed = core.mkLib {
          dependencies = { };
          name = "probe";
        };
        libManifest = composed.caisson-core.libManifest;
        # A lib with a later phase manifest filled in, as a package set's or an
        # evaluation's lib carries it.
        withPhase =
          attr: tag:
          composed
          // {
            caisson-core = composed.caisson-core // {
              ${attr} = {
                _type = "caisson-manifest";
                inherit tag;
              };
            };
          };
      in
      libManifest._type == "caisson-manifest"
      && manifestOf libManifest == libManifest
      && manifestOf composed == libManifest
      && manifestOf { lib = composed; } == libManifest
      && manifestOf { caisson.manifest = libManifest; } == libManifest
      && manifestOf { config.caisson.manifest = libManifest; } == libManifest
      && (manifestOf (withPhase "pkgsManifest" "pkgs")).tag == "pkgs"
      && (manifestOf { lib = withPhase "pkgsManifest" "pkgs"; }).tag == "pkgs"
      && (manifestOf (withPhase "evalManifest" "eval")).tag == "eval"
      && manifestOf { } == null
      && manifestOf { caisson.manifest = { }; } == null
      && manifestOf { config = 1; } == null
      && manifestOf "a string" == null;

    lifecycleSystemsAreDeclaredOnMkLib =
      let
        composed = core.mkLib {
          dependencies = { };
          systems = [
            "x86_64-linux"
            "aarch64-linux"
          ];
        };
      in
      composed.caisson-core.libManifest.systems == [
        "x86_64-linux"
        "aarch64-linux"
      ];

    lifecycleSystemsMustBeAListOfStrings =
      throws (
        core.mkLib {
          dependencies = { };
          systems = "x86_64-linux";
        }
      )
      && throws (
        core.mkLib {
          dependencies = { };
          systems = [ 1 ];
        }
      );

    # The project's name is declared on mkLib and recorded as
    # `name` in the root lib manifest.
    lifecycleNameIsDeclaredOnMkLib =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "my-project";
        };
      in
      composed.caisson-core.libManifest.name == "my-project";

    lifecycleNameIsAbsentWhenUndeclared =
      let
        composed = core.mkLib {
          dependencies = { };
        };
      in
      !(composed.caisson-core.libManifest ? name);

    # Each lib manifest records `namespaces`: the names in
    # `lib.caisson-core`, and, for the namespace of the composition and
    # of each listed project, the names in each of its attributes that
    # is an attribute set, null for the others. A project named in
    # neither, or whose namespace the lib does not hold, is left out.
    lifecycleLibManifestRecordsNamespaces =
      let
        producer = core.mkLib {
          dependencies = { };
          name = "producer";
          libOverlays = lib: {
            default = lib.caisson-core.mkLibOverlay (
              { ... }:
              {
                overlay = _final: _prev: {
                  producer.tools = {
                    b = 2;
                    a = 1;
                  };
                };
              }
            );
          };
        };
        composed = core.mkLib {
          dependencies = { };
          name = "my-project";
          projects = _dependencies: {
            producer.libOverlays = producer.caisson-core.libManifest.libOverlays;
            absent.libOverlays = { };
          };
          libOverlays = lib: {
            default = lib.caisson-core.mkLibOverlay (
              { ... }:
              {
                overlay = _final: _prev: {
                  my-project = {
                    greet = x: x;
                    broken = builtins.throw "not forced";
                  };
                };
              }
            );
          };
        };
        namespaces = composed.caisson-core.libManifest.namespaces;
      in
      builtins.attrNames namespaces == [
        "caisson-core"
        "my-project"
        "producer"
      ]
      && namespaces.my-project == {
        greet = null;
        broken = null;
      }
      && namespaces.producer == {
        tools = [
          "a"
          "b"
        ];
      }
      && builtins.elem "mkLib" namespaces.caisson-core
      && builtins.elem "libManifest" namespaces.caisson-core;

    # `entries` lists the selection's keys in composition order:
    # caisson-core's forced entries first, then the selected entries
    # with each entry's imports before it. A key that names no registry
    # entry is opaque.
    lifecycleManifestEntriesFollowCompositionOrder =
      let
        adHoc = {
          key = "ad-hoc";
          imports = [ ];
          overlay = _final: _prev: { };
        };
        composed = core.mkLib {
          dependencies = { };
          libOverlays = lib: {
            base = lib.caisson-core.mkLibOverlay ({ ... }: { overlay = _final: _prev: { }; });
            top = lib.caisson-core.mkLibOverlay (
              { ... }:
              {
                imports = [ adHoc ];
                overlay = _final: _prev: { };
              }
            );
          };
          libOverlayImports = lib: [
            lib.caisson-core.libManifest.libOverlays.top
            lib.caisson-core.libManifest.libOverlays.base
          ];
        };
        entries = composed.caisson-core.libManifest.entries;
      in
      builtins.map (e: e.key) entries == coreNames
      ++ [
        "ad-hoc"
        "top"
        "base"
      ]
      &&
        builtins.map (e: e.opaque) entries == builtins.map (_: false) coreNames
        ++ [
          true
          false
          false
        ];

    # `history` records the forced entries as layers and the lib overlay
    # registrations grafted onto them (the core stage), then one layer
    # per selected entry in composition order (the bootstrap stage),
    # then the module registrations (the full stage), each indexed
    # within its operation and carrying its origin.
    lifecycleHistoryRecordsRegistrationsAndLayers =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
          libOverlays = lib: {
            base = lib.caisson-core.mkLibOverlay ./fixtures/history-overlays/base;
            top = lib.caisson-core.mkLibOverlay ./fixtures/history-overlays/top;
          };
          libOverlayImports = lib: [
            lib.caisson-core.libManifest.libOverlays.base
            lib.caisson-core.libManifest.libOverlays.top
          ];
          modules = composedLib: {
            nixos.local = composedLib.caisson-core.mkModule "nixos" ({ ... }: { });
          };
        };
        manifest = composed.caisson-core.libManifest;
        history = manifest.history;
        ofOperation = operation: builtins.filter (e: e.operation == operation) history;
        layer =
          key:
          builtins.head (builtins.filter (e: e.operation == "layer" && e.key == key) (ofOperation "layer"));
      in
      builtins.map (e: "${e.operation}:${e.key}") history == builtins.map (k: "layer:${k}") coreNames
      ++ builtins.map (n: "registry:libOverlays.${n}") (builtins.attrNames manifest.libOverlays)
      ++ [
        "layer:base"
        "layer:top"
        "registry:modules.nixos.local"
      ]
      && builtins.all (e: e.manifest == [ ] && e.type == "lib") history
      &&
        builtins.map (e: e.index) (ofOperation "layer")
        == builtins.genList (i: i) (builtins.length (ofOperation "layer"))
      &&
        builtins.map (e: e.index) (ofOperation "registry")
        == builtins.genList (i: i) (builtins.length (ofOperation "registry"))
      &&
        (layer "base").origin == {
          project = "probe-project";
          file = toString ./fixtures/history-overlays/base;
        }
      && (layer "caisson-core/lifecycle").origin.project == "caisson-core";

    # The lib overlay registry in the manifest of the core stage, where
    # a selection reads it, is the registry of the returned lib, forced
    # and consumed entries included.
    lifecycleCoreStageManifestHoldsTheLibOverlayRegistry =
      let
        composed = core.mkLib {
          dependencies = { };
          libOverlays = lib: {
            base = lib.caisson-core.mkLibOverlay ./fixtures/history-overlays/base;
          };
          libOverlayImports = lib: [
            lib.caisson-core.libManifest.libOverlays.base
            {
              imports = [ ];
              overlay = _final: _prev: { coreSeen = lib; };
            }
          ];
        };
        names = set: builtins.attrNames set;
        registry = composed.caisson-core.libManifest.libOverlays;
      in
      names composed.coreSeen.caisson-core.libManifest.libOverlays == names registry
      && registry ? "caisson-core/lifecycle"
      && registry.base.key == "base";

    # The package overlay registry in the manifest holds the project
    # entries beside the local entries.
    lifecycleManifestHoldsThePkgOverlayRegistry =
      let
        registry = pkgOverlayConsumer.caisson-core.libManifest.pkgOverlays;
      in
      registry ? local && registry ? "producer/default" && registry.local.key == "local";

    # The lib is built in stages, each carrying a manifest.
    # The core lib, which `libOverlayImports` receives, holds the forced
    # entries and the registry; the bootstrap lib, which `modules` and
    # `configs` receive, adds the selection and lacks what they
    # register; the full lib adds the registrations. An ad hoc entry in
    # the selection hands the core lib out, and a config hands out the
    # bootstrap lib.
    lifecycleStagesEachCarryTheirManifest =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
          libOverlays = lib: {
            base = lib.caisson-core.mkLibOverlay ./fixtures/history-overlays/base;
          };
          libOverlayImports = lib: [
            lib.caisson-core.libManifest.libOverlays.base
            {
              imports = [ ];
              overlay = _final: _prev: { coreSeen = lib; };
            }
          ];
          modules = lib: {
            nixos.local = lib.caisson-core.mkModule "nixos" ({ ... }: { });
          };
          configs = lib: { nixos.probe.bootstrapSeen = lib; };
        };
        coreLib = composed.coreSeen;
        bootstrapLib = composed.caisson-core.libManifest.configs.nixos.probe.bootstrapSeen;
        coreManifest = coreLib.caisson-core.libManifest;
        bootstrapManifest = bootstrapLib.caisson-core.libManifest;
        fullManifest = composed.caisson-core.libManifest;
        registrationFields = [
          "modules"
          "configs"
          "pkgOverlays"
          "pkgSets"
          "moduleProjects"
          "pkgOverlayProjects"
          "evalDataDirs"
          "evalDataDirProjects"
          "sourceDirs"
          "sourceDirProjects"
        ];
        lacks = manifest: builtins.all (field: !(manifest ? ${field})) registrationFields;
      in
      coreManifest.childless
      && builtins.map (e: e.key) coreManifest.entries == coreNames
      && coreManifest.libOverlays ? base
      && lacks coreManifest
      && !(coreLib ? probe)
      && coreLib.caisson-core ? mkLib
      && bootstrapManifest.childless
      && bootstrapManifest.entries == fullManifest.entries
      && lacks bootstrapManifest
      && bootstrapLib.probe.greeting == "from base"
      && !fullManifest.childless
      && fullManifest.modules.nixos ? local
      && composed.caisson-core.libManifest.modules.nixos ? local
      && builtins.all (m: m.name == "probe-project" && m.dependencies == { }) [
        coreManifest
        bootstrapManifest
        fullManifest
      ];

    # A module registered through the lib `modules` receives, the
    # bootstrap lib, closes over the full lib, its author's
    # composition: through `closure-lib` it reaches the registry it was
    # registered into, siblings included.
    lifecycleRegistrationsCloseOverTheFullLib =
      let
        composed = core.mkLib {
          dependencies = { };
          modules = lib: {
            generic.probe = lib.caisson-core.mkModule "generic" ./fixtures/closure-probe;
            generic.sibling = lib.caisson-core.mkModule "generic" ./fixtures/closure-probe;
          };
        };
        closed = module: builtins.head module.imports;
        probe = closed composed.caisson-core.libManifest.modules.generic.probe;
        sibling = closed composed.caisson-core.libManifest.modules.generic.sibling;
      in
      probe.closureModules.generic ? sibling
      && sibling.closureModules.generic ? probe
      && !probe.closureManifest.childless;

    # `pkgSets` is applied to the registered lib, the bootstrap lib with
    # `modules`, `configs` and `pkgOverlays` grafted on, since a package
    # config selects from those registries. Each entry, a function of
    # `{ name, parent }`, is called with its attribute name in `pkgSets`
    # and with the registered manifest as its parent, then recorded in the full
    # manifest with a registry event per config in the full stage. The
    # registered manifest is childless and lacks `pkgSets`, so the full
    # manifest lists the configs without containing itself.
    lifecyclePkgSetsAreFinalizedUnderTheRegisteredManifest =
      let
        # A stub integration's constructor: the manifest its function
        # returns records its name and parent, and the lib the
        # constructor was called through.
        stubConfiguration =
          lib:
          { name, parent }:
          {
            _type = "caisson-manifest";
            type = "stub";
            inherit name parent;
            calledThrough = lib.caisson-core.libManifest;
            registryThrough = lib.caisson-core.libManifest.modules;
          };
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
          modules = lib: {
            generic.local = lib.caisson-core.mkModule "generic" ({ ... }: { });
          };
          pkgOverlays = lib: {
            tool = lib.caisson-core.mkPkgOverlay ({ ... }: { overlay = _final: _prev: { }; });
          };
          pkgSets = lib: {
            default = stubConfiguration lib;
            stable = stubConfiguration lib;
          };
        };
        manifest = composed.caisson-core.libManifest;
        default = manifest.pkgSets.default;
        tail = builtins.genList (
          i: builtins.elemAt manifest.history (builtins.length manifest.history - 2 + i)
        ) 2;
        identity = e: "${e.operation}:${e.key}:${toString e.index}";
        registeredHistory = builtins.map identity default.parent.history;
      in
      builtins.attrNames manifest.pkgSets == [
        "default"
        "stable"
      ]
      && default.name == "default"
      && manifest.pkgSets.stable.name == "stable"
      && default.parent.childless
      && !(default.parent ? pkgSets)
      && default.parent.entries == manifest.entries
      && default.parent.modules.generic ? local
      && default.parent.pkgOverlays ? tool
      && default.calledThrough.childless
      && default.registryThrough.generic ? local
      &&
        registeredHistory == builtins.genList (i: identity (builtins.elemAt manifest.history i)) (
          builtins.length registeredHistory
        )
      && builtins.length manifest.history == builtins.length registeredHistory + 2
      &&
        builtins.map (e: "${e.operation}:${e.key}:${e.origin.project}") tail == [
          "registry:pkgSets.default:probe-project"
          "registry:pkgSets.stable:probe-project"
        ];

    # An entry must be a function whose pattern names exactly `name`
    # and `parent`: an attrset, a function of anything else and a
    # function with a third argument are refused where they are
    # declared, and a function returning something other than a
    # manifest is refused when called.
    lifecyclePkgSetsEntriesMustBeConfigurations =
      let
        pkgSetsOf =
          declared:
          (core.mkLib {
            dependencies = { };
            pkgSets = _lib: declared;
          }).caisson-core.libManifest.pkgSets;
        manifest = {
          _type = "caisson-manifest";
          type = "stub";
        };
        accepted = pkgSetsOf { default = { name, parent }: manifest // { inherit name; }; };
      in
      accepted.default.name == "default"
      && throws (pkgSetsOf { default = { }; }).default
      && throws (pkgSetsOf { default = _: manifest; }).default
      && throws (pkgSetsOf { default = { name, ... }: manifest; }).default
      &&
        throws
          (pkgSetsOf {
            default =
              {
                name,
                parent,
                extra,
              }:
              manifest;
          }).default
      && throws (pkgSetsOf { default = { name, parent }: { }; }).default;

    # `withManifests` rebuilds a stage from its declaration with phase
    # manifests filled in: the same entries and `libManifest`, a new
    # fixpoint, so an overlay reading `pkgsManifest` through `final`
    # sees it, and `manifestOf` finds it as the last manifest filled in.
    # Further calls keep what is already filled in.
    lifecycleWithManifestsRebuildsTheStage =
      let
        pkgsRecord = {
          _type = "caisson-manifest";
          type = "pkgs";
          name = "x86_64-linux";
        };
        evalRecord = {
          _type = "caisson-manifest";
          type = "probe";
        };
        composed = mkLibAll {
          dependencies = { };
          libOverlays = lib: {
            reader = lib.caisson-core.mkLibOverlay (
              { ... }:
              {
                overlay = final: _prev: { readPkgsManifest = final.caisson-core.pkgsManifest; };
              }
            );
          };
          configs = lib: { generic.probe.bootstrapSeen = lib; };
        };
        bootstrapLib = composed.caisson-core.libManifest.configs.generic.probe.bootstrapSeen;
        rebuilt = bootstrapLib.caisson-core.withManifests { pkgsManifest = pkgsRecord; };
        twice = rebuilt.caisson-core.withManifests { evalManifest = evalRecord; };
        fullRebuilt = composed.caisson-core.withManifests { pkgsManifest = pkgsRecord; };
      in
      bootstrapLib.caisson-core.pkgsManifest == null
      && bootstrapLib.readPkgsManifest == null
      && rebuilt.caisson-core.pkgsManifest == pkgsRecord
      && rebuilt.readPkgsManifest == pkgsRecord
      && rebuilt.caisson-core.libManifest.childless
      && rebuilt.caisson-core.libManifest.entries == bootstrapLib.caisson-core.libManifest.entries
      && core.manifestOf rebuilt == pkgsRecord
      && twice.caisson-core.pkgsManifest == pkgsRecord
      && twice.caisson-core.evalManifest == evalRecord
      && fullRebuilt.caisson-core.libManifest.pkgSets == { };

    lifecycleWithManifestsFillsInOnlyPhaseManifests =
      let
        composed = core.mkLib { dependencies = { }; };
        fill = given: (composed.caisson-core.withManifests given).caisson-core;
      in
      throws (fill { libManifest = null; }).libManifest
      && throws (fill { pkgsManifest = { }; }).pkgsManifest
      && throws (fill [ ]).pkgsManifest
      && (fill { pkgsManifest = null; }).pkgsManifest == null;

    # `mkConfiguration` builds a module evaluation's manifest from the
    # `evaluate` of an integration. The stub integration here evaluates
    # a function of the lib, and finalizes the configurations it
    # returns under `children` against the childless manifest, as the
    # children option of an integration does.
    #
    # The top configuration takes the name the composition declares, and its parent
    # is the manifest of the lib. Each view runs on a lib whose
    # `evalManifest` is that view's manifest, and whose `libManifest`
    # and registries are those the composition built.
    lifecycleEvaluationHasAChildlessAndAFullView =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
          systems = [ "x86_64-linux" ];
          modules = lib: {
            generic.local = lib.caisson-core.mkModule "generic" ({ ... }: { });
          };
        };
        top = composed.caisson-core.finalizeTop (
          stubIntegration "stub" composed (lib: {
            marker = lib.caisson-core.evalManifest.childless;
          })
        );
        seen = top.value.seenLib.caisson-core;
      in
      top._type == "caisson-manifest"
      && top.type == "stub"
      && top.name == "probe-project"
      && !top.childless
      && top.outputs.marker == false
      && top.children == { }
      && top.parent.type == "lib"
      && !top.parent.childless
      && builtins.length top.ancestors == 1
      && top.nearest == { }
      && top.systems == [ "x86_64-linux" ]
      && top.modules.generic ? local
      && top.childlessManifest.childless
      && top.childlessManifest.outputs.marker == true
      && top.childlessManifest.name == "probe-project"
      && !(top.childlessManifest ? childlessManifest)
      && builtins.length top.childlessManifest.inputs == 1
      && builtins.length top.inputs == 2
      && seen.evalManifest.type == "stub"
      && !seen.evalManifest.childless
      && seen.libManifest.name == "probe-project"
      && seen.libManifest.modules.generic ? local
      && (core.manifestOf top.value.seenLib).type == "stub"
      && composed.caisson-core.evalManifest == null;

    # A configuration evaluated on a library holds the data directory
    # registries of the library in its manifest, with the project of
    # each entry, as it holds the module registry, so an export
    # selector of the configuration reads them there.
    lifecycleConfigurationsInheritTheDataDirRegistries =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
          evalDataDirs = lib: lib.caisson-core.mkEvalDataDirs ./fixtures/data-dirs;
          sourceDirs = _: { rust-crates.app = app; };
        };
        app = core.mkSourceDir ./fixtures/data-dirs/ssh-keys/admins;
        top = composed.caisson-core.finalizeTop (stubIntegration "stub" composed (_lib: { }));
      in
      top.evalDataDirs.flake-pins.dev == ./fixtures/data-dirs/flake-pins/dev
      && top.evalDataDirProjects.flake-pins.dev == null
      && top.sourceDirs == { rust-crates.app = app; }
      && top.sourceDirProjects == { rust-crates.app = null; }
      && top.childlessManifest.evalDataDirs.ssh-keys.admins == ./fixtures/data-dirs/ssh-keys/admins;

    # A child is finalized against the childless view of its parent:
    # its `parent` and its `nearest.<integration>` are that manifest,
    # the chain grows by one manifest per level, and the nearest
    # ancestor of an integration is replaced by a nearer ancestor of
    # the same integration and kept beneath an ancestor of another.
    lifecycleChildrenAreFinalizedAgainstTheChildlessView =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
        };
        top = composed.caisson-core.finalizeTop (
          stubIntegration "outer" composed (lib: {
            marker = "top:${if lib.caisson-core.evalManifest.childless then "childless" else "full"}";
            children.outer.middle = stubIntegration "outer" lib (lib: {
              marker = "middle";
              children.inner.leaf = stubIntegration "inner" lib (lib: {
                marker = lib.caisson-core.evalManifest.nearest.outer.outputs.marker;
              });
            });
            children.inner.sibling = stubIntegration "inner" lib (_lib: {
              marker = "sibling";
            });
          })
        );
        middle = top.children.outer.middle;
        leaf = middle.children.inner.leaf;
        sibling = top.children.inner.sibling;
      in
      builtins.attrNames top.children == [
        "inner"
        "outer"
      ]
      && top.outputs.marker == "top:full"
      && middle.name == "middle"
      && middle.type == "outer"
      && middle.parent.childless
      && middle.parent.outputs.marker == "top:childless"
      && middle.parent.children == { }
      && middle.nearest.outer.outputs.marker == "top:childless"
      && builtins.length middle.ancestors == 2
      && sibling.name == "sibling"
      && sibling.nearest.outer.childless
      && !(sibling.nearest ? inner)
      && leaf.name == "leaf"
      && leaf.parent.childless
      && leaf.parent.name == "middle"
      && leaf.outputs.marker == "middle"
      && leaf.nearest.outer.name == "middle"
      &&
        builtins.map (ancestor: ancestor.type) leaf.ancestors == [
          "lib"
          "outer"
          "outer"
        ]
      && leaf.value.seenLib.caisson-core.evalManifest.name == "leaf"
      && leaf.value.seenLib.caisson-core.libManifest.name == "probe-project"
      && builtins.length top.inputs == 4
      && builtins.length middle.inputs == 3;

    # The childless evaluation runs only when something reads it. An
    # evaluator that fails in the childless view is harmless to a
    # configuration with no children, and to a configuration whose
    # children read nothing of the value of their parent; a child that
    # reads that value forces it.
    lifecycleChildlessViewIsEvaluatedOnDemand =
      let
        composed = core.mkLib { dependencies = { }; };
        failing =
          lib: module:
          stubIntegration "stub" lib (
            lib:
            if lib.caisson-core.evalManifest.childless then throw "childless view evaluated" else module lib
          );
        alone = composed.caisson-core.finalizeTop (
          failing composed (_lib: {
            marker = "alone";
          })
        );
        parent = composed.caisson-core.finalizeTop (
          failing composed (lib: {
            marker = "parent";
            children.stub.quiet = stubIntegration "stub" lib (_lib: {
              marker = "quiet";
            });
            children.stub.reader = stubIntegration "stub" lib (lib: {
              marker = lib.caisson-core.evalManifest.parent.outputs.marker;
            });
          })
        );
      in
      alone.outputs.marker == "alone"
      && !(alone ? name)
      && parent.outputs.marker == "parent"
      && parent.children.stub.quiet.outputs.marker == "quiet"
      && parent.children.stub.quiet.parent.childless
      && throws parent.children.stub.reader.outputs.marker;

    # An integration that evaluates a configuration at a system
    # declares `perSystem`. A declared configuration is then an
    # evaluation for every system in force where it is declared, and
    # finalizing it gives those evaluations by system: as many as
    # there are systems, also for a single system. Each evaluation
    # carries its attribute name in the parent and its system. The
    # parent of each evaluation is the system, and the system is a
    # child of the configuration that declares the per-system
    # configuration. The system above an evaluation holds every system
    # the configuration is evaluated for. The evaluation holds its
    # system, which is the default for the configurations nested in
    # the evaluation.
    lifecyclePerSystemConfigurationIsAnEvaluationPerSystem =
      let
        composedWith =
          systems:
          core.mkLib {
            dependencies = { };
            name = "probe-project";
            inherit systems;
          };
        evaluationsOn =
          composed:
          composed.caisson-core.finalizeTop (
            perSystemStubIntegration "machine" composed (lib: {
              marker = "at ${lib.caisson-core.evalManifest.system}";
            })
          );
        both = [
          "x86_64-linux"
          "aarch64-linux"
        ];
        several = evaluationsOn (composedWith both);
        single = evaluationsOn (composedWith [ "x86_64-linux" ]);
        x86 = several.x86_64-linux;
      in
      builtins.attrNames several == [
        "aarch64-linux"
        "x86_64-linux"
      ]
      && x86._type == "caisson-manifest"
      && x86.type == "machine"
      && x86.name == "probe-project"
      && x86.system == "x86_64-linux"
      && x86.systems == [ "x86_64-linux" ]
      && x86.parent.systems == both
      && x86.parent.type == "system"
      && x86.parent.name == "x86_64-linux"
      && x86.parent.childless
      && x86.parent.children == { }
      && x86.parent.parent.type == "lib"
      &&
        builtins.map (ancestor: ancestor.type) x86.ancestors == [
          "lib"
          "system"
        ]
      && x86.outputs.marker == "at x86_64-linux"
      && several.aarch64-linux.outputs.marker == "at aarch64-linux"
      && x86.value.seenLib.caisson-core.evalManifest.system == "x86_64-linux"
      && x86.childlessManifest.childless
      && x86.childlessManifest.system == "x86_64-linux"
      && builtins.attrNames single == [ "x86_64-linux" ]
      && single.x86_64-linux.outputs.marker == "at x86_64-linux";

    # An evaluation records the fields its integration names in
    # `recordFromEvaluation` from the `record` its evaluation returns,
    # in the childless view and in the full view, each from what that
    # view's evaluation returned. The integration may not name a field
    # mkConfiguration writes.
    lifecycleAnEvaluationRecordsTheFieldsItsIntegrationNames =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
        };
        recording =
          fields: module:
          composed.caisson-core.finalizeTop (
            stubIntegrationWith { recordFromEvaluation = fields; } "recording" composed module
          );
        top = recording [ "selection" ] (lib: {
          record.selection = if lib.caisson-core.evalManifest.childless then "childless" else "full";
        });
      in
      top.selection == "full"
      && top.childlessManifest.selection == "childless"
      && throws (recording [ "history" ] (_lib: { })).name;

    # Every configuration has a history. The history of its childless
    # manifest begins with the history of its parent and continues with
    # the events its evaluation records, each naming the manifest by
    # its name path, its type and its index within its operation. The
    # history of the full manifest is the history of the childless
    # manifest, then what each configuration beneath adds after the
    # history it began with. A top configuration has the empty name path, and the
    # system above a configuration evaluated per system is a segment of
    # the path.
    lifecycleEveryConfigurationHasAHistory =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
          systems = [ "x86_64-linux" ];
        };
        declaration = key: {
          operation = "declaration";
          inherit key;
          origin = {
            project = "probe-project";
            file = "${key}.nix";
          };
        };
        top = composed.caisson-core.finalizeTop (
          stubIntegration "structural" composed (lib: {
            events = [ (declaration "top") ];
            children.machine.laptop = perSystemStubIntegration "machine" lib (lib: {
              events = [
                (declaration "laptop-a")
                (declaration "laptop-b")
              ];
              children.home.alice = stubIntegration "home" lib (_lib: {
                events = [ (declaration "alice") ];
              });
            });
          })
        );
        laptop = top.children.system.x86_64-linux.children.machine.laptop;
        alice = laptop.children.home.alice;
        identity = event: {
          inherit (event)
            manifest
            type
            operation
            index
            key
            ;
        };
        identities = builtins.map identity;
        libHistory = identities composed.caisson-core.libManifest.history;
        laptopPath = [
          {
            type = "system";
            name = "x86_64-linux";
          }
          {
            type = "machine";
            name = "laptop";
          }
        ];
        alicePath = laptopPath ++ [
          {
            type = "home";
            name = "alice";
          }
        ];
        topEvents = [
          {
            manifest = [ ];
            type = "structural";
            operation = "declaration";
            index = 0;
            key = "top";
          }
        ];
        laptopEvents = [
          {
            manifest = laptopPath;
            type = "machine";
            operation = "declaration";
            index = 0;
            key = "laptop-a";
          }
          {
            manifest = laptopPath;
            type = "machine";
            operation = "declaration";
            index = 1;
            key = "laptop-b";
          }
        ];
        aliceEvents = [
          {
            manifest = alicePath;
            type = "home";
            operation = "declaration";
            index = 0;
            key = "alice";
          }
        ];
      in
      identities top.childlessManifest.history == libHistory ++ topEvents
      && identities laptop.childlessManifest.history == libHistory ++ topEvents ++ laptopEvents
      && identities alice.history == libHistory ++ topEvents ++ laptopEvents ++ aliceEvents
      && identities laptop.history == libHistory ++ topEvents ++ laptopEvents ++ aliceEvents
      && identities top.history == libHistory ++ topEvents ++ laptopEvents ++ aliceEvents
      &&
        (builtins.elemAt alice.history (builtins.length alice.history - 1)).origin == {
          project = "probe-project";
          file = "alice.nix";
        };

    # Where a configuration that is evaluated per system is declared
    # inside another, it is evaluated for the system of its parent by
    # default. A parent that returns a list (`forChildren.systems`)
    # has such children evaluated for those systems instead, systems
    # the composition does not declare included. A configuration
    # evaluated once narrows what its children are evaluated for the
    # same way, and a listed system that is not in force where it is
    # declared is refused. The manifest records the list checked, and
    # its outputs and children fail with the refusal whether or not a
    # configuration nested in it is evaluated per system.
    lifecycleSystemsInForceBeneathAConfiguration =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
          systems = [
            "x86_64-linux"
            "aarch64-linux"
            "riscv64-linux"
          ];
        };
        machine =
          lib: module:
          perSystemStubIntegration "machine" lib (
            lib:
            {
              marker = lib.caisson-core.evalManifest.system;
            }
            // module lib
          );
        top = composed.caisson-core.finalizeTop (
          stubIntegration "holder" composed (lib: {
            children.machine.plain = machine lib (lib: {
              children.machine.home = machine lib (_lib: { });
            });
            children.machine.serving = machine lib (lib: {
              forChildren.systems = [ "aarch64-linux" ];
              children.machine.image = machine lib (_lib: { });
            });
            children.machine.outside = machine lib (lib: {
              forChildren.systems = [ "powerpc64le-linux" ];
              children.machine.image = machine lib (_lib: { });
            });
            children.stub.narrowing = stubIntegration "stub" lib (lib: {
              forChildren.systems = [
                "x86_64-linux"
                "riscv64-linux"
              ];
              children.machine.inner = machine lib (_lib: { });
              children.stub.quiet = stubIntegration "stub" lib (_lib: { });
            });
            children.stub.widening = stubIntegration "stub" lib (lib: {
              forChildren.systems = [ "powerpc64le-linux" ];
              children.machine.inner = machine lib (_lib: { });
            });
            children.stub.wideningOnce = stubIntegration "stub" lib (lib: {
              forChildren.systems = [ "powerpc64le-linux" ];
              children.stub.quiet = stubIntegration "stub" lib (_lib: { });
            });
            children.stub.wideningChildless = stubIntegration "stub" lib (_lib: {
              forChildren.systems = [ "powerpc64le-linux" ];
            });
          })
        );
        x86 = top.children.system.x86_64-linux.children.machine;
        narrowing = top.children.stub.narrowing;
        refused =
          manifest:
          throws manifest.forChildren.systems
          && throws (builtins.attrNames manifest.outputs)
          && throws (builtins.attrNames manifest.children);
      in
      builtins.attrNames top.children.system == [
        "aarch64-linux"
        "riscv64-linux"
        "x86_64-linux"
      ]
      && builtins.attrNames x86.plain.children.system == [ "x86_64-linux" ]
      && x86.plain.children.system.x86_64-linux.children.machine.home.outputs.marker == "x86_64-linux"
      && builtins.attrNames x86.serving.children.system == [ "aarch64-linux" ]
      &&
        x86.serving.children.system.aarch64-linux.children.machine.image.outputs.marker == "aarch64-linux"
      && x86.serving.systems == [ "x86_64-linux" ]
      && builtins.attrNames x86.outside.children.system == [ "powerpc64le-linux" ]
      &&
        x86.outside.children.system.powerpc64le-linux.children.machine.image.outputs.marker
        == "powerpc64le-linux"
      && throws (builtins.attrNames top.children.stub.widening.children.system)
      && refused top.children.stub.widening
      && refused top.children.stub.wideningOnce
      && refused top.children.stub.wideningChildless
      &&
        narrowing.forChildren.systems == [
          "x86_64-linux"
          "riscv64-linux"
        ]
      &&
        builtins.attrNames narrowing.children.system == [
          "riscv64-linux"
          "x86_64-linux"
        ]
      &&
        narrowing.systems == [
          "x86_64-linux"
          "aarch64-linux"
          "riscv64-linux"
        ]
      &&
        narrowing.children.stub.quiet.systems == [
          "x86_64-linux"
          "riscv64-linux"
        ];

    # A configuration evaluated once can state the system it is
    # evaluated for. Its manifest holds that system as `system`, and the
    # per-system configurations nested in it are evaluated for that
    # system only, unless it returns another list from the systems in
    # force where it is declared. A configuration that states no system
    # has none. A system outside the systems in force where it is
    # declared is refused, and so is a system stated by a per-system
    # configuration.
    lifecycleConfigurationEvaluatedOnceStatesItsSystem =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
          systems = [
            "x86_64-linux"
            "aarch64-linux"
          ];
        };
        machine =
          lib: module:
          perSystemStubIntegration "machine" lib (
            lib:
            {
              marker = lib.caisson-core.evalManifest.system;
            }
            // module lib
          );
        atSystem =
          system: lib: module:
          stubIntegrationWith { inherit system; } "stub" lib module;
        top = composed.caisson-core.finalizeTop (
          stubIntegration "holder" composed (lib: {
            children.stub.pinned = atSystem "aarch64-linux" lib (lib: {
              marker = lib.caisson-core.evalManifest.system;
              children.machine.node = machine lib (_lib: { });
            });
            children.stub.widening = atSystem "aarch64-linux" lib (lib: {
              forChildren.systems = [ "x86_64-linux" ];
              children.machine.node = machine lib (_lib: { });
            });
            children.stub.plain = stubIntegration "stub" lib (lib: {
              children.machine.node = machine lib (_lib: { });
            });
          })
        );
        holding =
          children:
          composed.caisson-core.finalizeTop (
            stubIntegration "holder" composed (lib: {
              children = children lib;
            })
          );
        outside = holding (lib: {
          stub.outside = atSystem "riscv64-linux" lib (_lib: { });
        });
        stating = holding (lib: {
          machine.stating = stubIntegrationWith {
            perSystem = true;
            system = "x86_64-linux";
          } "machine" lib (_lib: { });
        });
        pinned = top.children.stub.pinned;
        plain = top.children.stub.plain;
      in
      pinned.system == "aarch64-linux"
      && pinned.systems == [ "aarch64-linux" ]
      && pinned.outputs.marker == "aarch64-linux"
      && builtins.attrNames pinned.children.system == [ "aarch64-linux" ]
      && pinned.children.system.aarch64-linux.children.machine.node.outputs.marker == "aarch64-linux"
      && builtins.attrNames top.children.stub.widening.children.system == [ "x86_64-linux" ]
      && !(plain ? system)
      &&
        builtins.attrNames plain.children.system == [
          "aarch64-linux"
          "x86_64-linux"
        ]
      && throws outside.children
      && throws stating.children;

    # A configuration for x86_64-linux that declares a configuration
    # for a Raspberry Pi states aarch64-linux for its children. The Pi
    # is evaluated for aarch64-linux alone, and the configuration that
    # declares it for x86_64-linux alone. This holds in a composition
    # that declares x86_64-linux, and in one that declares both
    # systems with the declaring configuration in a group narrowed to
    # x86_64-linux or in a group that states x86_64-linux as its
    # system. A group that states its system still narrows, and a
    # system outside the systems in force where it is declared is
    # refused.
    lifecyclePerSystemParentGivesItsChildrenAnotherSystem =
      let
        machine =
          lib: module:
          perSystemStubIntegration "machine" lib (
            lib:
            {
              marker = lib.caisson-core.evalManifest.system;
            }
            // module lib
          );
        laptop =
          lib:
          machine lib (lib: {
            forChildren.systems = [ "aarch64-linux" ];
            children.machine.pi = machine lib (_lib: { });
          });
        evaluationsIn = configuration: builtins.attrNames (configuration.children.system or { });
        piOf =
          laptopEvaluations:
          laptopEvaluations.x86_64-linux.children.machine.laptop.children.system.aarch64-linux.children.machine.pi;
        laptopsOf =
          holder: builtins.mapAttrs (_: system: system.children.machine.laptop) holder.children.system;
        x86Only =
          let
            composed = core.mkLib {
              dependencies = { };
              systems = [ "x86_64-linux" ];
            };
          in
          composed.caisson-core.finalizeTop (
            stubIntegration "holder" composed (lib: {
              children.machine.laptop = laptop lib;
            })
          );
        narrowed =
          let
            composed = core.mkLib {
              dependencies = { };
              systems = [
                "x86_64-linux"
                "aarch64-linux"
              ];
            };
          in
          composed.caisson-core.finalizeTop (
            stubIntegration "holder" composed (lib: {
              children.stub.x86 = stubIntegration "stub" lib (lib: {
                forChildren.systems = [ "x86_64-linux" ];
                children.machine.laptop = laptop lib;
              });
              children.stub.stated = stubIntegrationWith { system = "x86_64-linux"; } "stub" lib (lib: {
                children.machine.laptop = laptop lib;
              });
              children.stub.widening = stubIntegrationWith { system = "x86_64-linux"; } "stub" lib (lib: {
                forChildren.systems = [ "riscv64-linux" ];
                children.machine.laptop = laptop lib;
              });
            })
          );
        holds =
          holder:
          let
            laptops = laptopsOf holder;
            pi = piOf holder.children.system;
          in
          evaluationsIn holder == [ "x86_64-linux" ]
          && laptops.x86_64-linux.outputs.marker == "x86_64-linux"
          && evaluationsIn laptops.x86_64-linux == [ "aarch64-linux" ]
          && pi.outputs.marker == "aarch64-linux"
          && evaluationsIn pi == [ ];
      in
      holds x86Only
      && holds narrowed.children.stub.x86
      && holds narrowed.children.stub.stated
      && throws (builtins.attrNames narrowed.children.stub.widening.children.system);

    # A configuration inherits `defaultEcosystemSrc` and the names of
    # the dependencies it selects, so a configuration nested at any
    # depth, an evaluation per system included, names the dependency a
    # default ecosystem source came from as the lib does.
    lifecycleDefaultEcosystemSrcNamesAreInForceBeneath =
      let
        composed = core.mkLib {
          dependencies = {
            first.outPath = "/probe-first";
          };
          systems = [ "x86_64-linux" ];
          defaultEcosystemSrc = dependencies: {
            picked = dependencies.first;
          };
        };
        top = composed.caisson-core.finalizeTop (
          stubIntegration "holder" composed (lib: {
            children.stub.inner = stubIntegration "stub" lib (lib: {
              children.machine.box = perSystemStubIntegration "machine" lib (lib: {
                marker = lib.caisson-core.evalManifest.defaultEcosystemSrcNames;
              });
            });
          })
        );
        inner = top.children.stub.inner;
      in
      top.defaultEcosystemSrcNames == {
        picked = "first";
      }
      && inner.defaultEcosystemSrcNames == { picked = "first"; }
      && inner.children.system.x86_64-linux.children.machine.box.outputs.marker == { picked = "first"; };

    # No system in force is no evaluation: a configuration declared in
    # a composition that declares no systems, or an empty list,
    # finalizes to no evaluations, and nothing is refused.
    lifecyclePerSystemConfigurationWithNoSystemHasNoEvaluation =
      let
        evaluationsOn =
          composed:
          composed.caisson-core.finalizeTop (
            perSystemStubIntegration "machine" composed (_lib: throw "evaluated with no system")
          );
      in
      evaluationsOn (core.mkLib { dependencies = { }; }) == { }
      &&
        evaluationsOn (
          core.mkLib {
            dependencies = { };
            systems = [ ];
          }
        ) == { };

    # Called with no system in force, a per-system configuration
    # evaluates nothing and returns no evaluations that hold its
    # integration as `type`, for a reader of what a plain function of
    # `{ name, parent }` returns. `finalizeChild` gives `{ }` for it,
    # for the configuration and for a plain function that returns
    # what the configuration returns, and the parent holds no child.
    lifecyclePerSystemConfigurationWithNoSystemHoldsItsIntegration =
      let
        composed = core.mkLib { dependencies = { }; };
        configuration = perSystemStubIntegration "machine" composed (_lib: throw "evaluated with no system");
        returned = configuration {
          name = "box";
          parent = composed.caisson-core.libManifest;
        };
        finalize =
          child:
          composed.caisson-core.finalizeChild {
            name = "box";
            parent = composed.caisson-core.libManifest;
          } child;
        top = composed.caisson-core.finalizeTop (
          stubIntegration "stub" composed (_lib: {
            children.machine = {
              direct = configuration;
              plain = { name, parent }: configuration { inherit name parent; };
            };
          })
        );
      in
      composed.caisson-core.isNoEvaluations returned
      && returned == {
        _type = "caisson-no-evaluations";
        type = "machine";
      }
      && finalize configuration == { }
      && finalize ({ name, parent }: configuration { inherit name parent; }) == { }
      && top.children == { }
      && top.outputs.marker == null;

    # A configuration holds its integration as `type`, read without
    # finalizing it, for a per-system configuration and a
    # configuration evaluated once alike.
    lifecycleConfigurationHoldsItsIntegration =
      let
        composed = core.mkLib { dependencies = { }; };
        configuration =
          perSystem:
          composed.caisson-core.mkConfiguration {
            type = "machine";
            inherit perSystem;
            evaluate = _: throw "evaluated";
          };
      in
      (configuration true).type == "machine" && (configuration false).type == "machine";

    # The parent that declares configurations holds, in its full
    # manifest, each system under `children.system` with the
    # evaluations declared at it, by integration and then name, beside
    # the configurations evaluated once for every system. An
    # evaluation sees the system above it without what is declared
    # under it. A configuration declared beneath an evaluation has a
    # system above it in turn, so a system appears on a path as often
    # as a per-system configuration does. Here `alpha` states both
    # systems for its children, so its `image` is evaluated for each
    # system.
    lifecycleParentHoldsEvaluationsUnderTheirSystem =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
          systems = [
            "x86_64-linux"
            "aarch64-linux"
          ];
        };
        machine =
          lib: marker: rest:
          perSystemStubIntegration "machine" lib (
            lib:
            {
              marker = "${marker} at ${lib.caisson-core.evalManifest.system}";
            }
            // rest lib
          );
        top = composed.caisson-core.finalizeTop (
          stubIntegration "holder" composed (lib: {
            marker = "holder";
            children.machine.alpha = machine lib "alpha" (lib: {
              forChildren.systems = [
                "x86_64-linux"
                "aarch64-linux"
              ];
              children.machine.image = machine lib "image on ${lib.caisson-core.evalManifest.system}" (_lib: { });
            });
            children.machine.beta = machine lib "beta" (_lib: { });
            children.stub.plain = stubIntegration "stub" lib (_lib: {
              marker = "plain";
            });
          })
        );
        x86 = top.children.system.x86_64-linux;
        alpha = x86.children.machine.alpha;
        image = alpha.children.system.aarch64-linux.children.machine.image;
      in
      builtins.attrNames top.children == [
        "stub"
        "system"
      ]
      &&
        builtins.attrNames top.children.system == [
          "aarch64-linux"
          "x86_64-linux"
        ]
      && top.children.stub.plain.outputs.marker == "plain"
      && x86.type == "system"
      && x86.name == "x86_64-linux"
      && !x86.childless
      && x86.parent.childless
      && x86.parent.type == "holder"
      && builtins.attrNames x86.children == [ "machine" ]
      &&
        builtins.attrNames x86.children.machine == [
          "alpha"
          "beta"
        ]
      && alpha.name == "alpha"
      && alpha.outputs.marker == "alpha at x86_64-linux"
      && alpha.parent.type == "system"
      && alpha.parent.children == { }
      && alpha.nearest.holder.childless
      && x86.children.machine.beta.outputs.marker == "beta at x86_64-linux"
      &&
        builtins.attrNames alpha.children.system == [
          "aarch64-linux"
          "x86_64-linux"
        ]
      && image.outputs.marker == "image on x86_64-linux at aarch64-linux"
      && image.nearest.machine.system == "x86_64-linux"
      &&
        builtins.map (ancestor: "${ancestor.type}:${ancestor.name}") image.ancestors == [
          "lib:probe-project"
          "holder:probe-project"
          "system:x86_64-linux"
          "machine:alpha"
          "system:aarch64-linux"
        ];

    # The selection of a package set that a configuration records is
    # in force for its descendants, through levels that record none and
    # through a system, until a descendant records another. It is
    # absent above and beside the configuration that records it.
    lifecycleARecordedPkgSetSelectionIsInForceBeneath =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
          systems = [ "x86_64-linux" ];
        };
        selecting =
          selection: lib: module:
          lib.caisson-core.mkConfiguration {
            type = "stub";
            record = if selection == null then { } else { defaultPkgs = selection; };
            evaluate = stubEvaluate module;
          };
        top = composed.caisson-core.finalizeTop (
          selecting null composed (lib: {
            children.stub.assigned = selecting "stable" lib (lib: {
              children.stub.between = selecting null lib (lib: {
                children.stub.deep = selecting null lib (_lib: { });
                children.stub.other = selecting "edge" lib (lib: {
                  children.stub.below = selecting null lib (_lib: { });
                });
              });
              children.machine.host = perSystemStubIntegration "machine" lib (_lib: { });
            });
            children.stub.beside = selecting null lib (_lib: { });
          })
        );
        assigned = top.children.stub.assigned;
        between = assigned.children.stub.between;
        selectionOf = manifest: manifest.defaultPkgs or null;
      in
      selectionOf top == null
      && selectionOf top.children.stub.beside == null
      && selectionOf assigned == "stable"
      && selectionOf between == "stable"
      && selectionOf between.children.stub.deep == "stable"
      && selectionOf assigned.children.system.x86_64-linux.children.machine.host == "stable"
      && selectionOf between.children.stub.other == "edge"
      && selectionOf between.children.stub.other.children.stub.below == "edge";

    # An evaluation gives a selection for the configurations beneath
    # it (`forChildren.defaultPkgs`): it is in force beneath, at any
    # depth and through a system, until a configuration beneath records
    # another, and the evaluation itself keeps the selection in force
    # at it.
    lifecycleAPkgSetSelectionIsGivenForWhatIsBeneath =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
          systems = [ "x86_64-linux" ];
        };
        selecting =
          selection: lib: module:
          lib.caisson-core.mkConfiguration {
            type = "stub";
            record = if selection == null then { } else { defaultPkgs = selection; };
            evaluate = stubEvaluate module;
          };
        top = composed.caisson-core.finalizeTop (
          selecting null composed (lib: {
            children.stub.giving = selecting "stable" lib (lib: {
              forChildren.defaultPkgs = "edge";
              children.stub.inner = selecting null lib (lib: {
                children.stub.deep = selecting null lib (_lib: { });
              });
              children.stub.recording = selecting "other" lib (_lib: { });
              children.machine.host = perSystemStubIntegration "machine" lib (_lib: { });
            });
            children.stub.beside = selecting null lib (_lib: { });
          })
        );
        giving = top.children.stub.giving;
        selectionOf = manifest: manifest.defaultPkgs or null;
      in
      selectionOf top == null
      && selectionOf top.children.stub.beside == null
      && selectionOf giving == "stable"
      && selectionOf giving.children.stub.inner == "edge"
      && selectionOf giving.children.stub.inner.children.stub.deep == "edge"
      && selectionOf giving.children.system.x86_64-linux.children.machine.host == "edge"
      && selectionOf giving.children.stub.recording == "other";

    # What an evaluation adds to the default selection of a class
    # (`forChildren.extraDefaultModuleImports`) is in the default of
    # that class for the descendants of the evaluation, at any depth and
    # through a system. It reaches nothing at the evaluation itself or
    # beside it. What a level beneath adds comes after what the levels
    # above added. Each entry carries the file the level gave and the
    # name path of the level. The module registry is the same at every
    # level.
    lifecycleDefaultAdditionsReachWhatIsBeneath =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
          systems = [ "x86_64-linux" ];
        };
        registry = manifest: manifest.value.seenLib.caisson-core.libManifest.modules.stub or { };
        selected =
          manifest:
          builtins.concatMap (entry: entry.select manifest.value.seenLib) (
            manifest.defaultModuleImports.stub or [ ]
          );
        entriesOf =
          manifest:
          builtins.map (entry: { inherit (entry) file level; }) (manifest.defaultModuleImports.stub or [ ]);
        addition = file: value: {
          select = _lib: [ value ];
          inherit file;
        };
        top = composed.caisson-core.finalizeTop (
          stubIntegration "holder" composed (lib: {
            forChildren.extraDefaultModuleImports.stub = [ (addition "holder.nix" "from the holder") ];
            children.stub.inner = stubIntegration "stub" lib (lib: {
              forChildren.extraDefaultModuleImports.stub = [ (addition "inner.nix" "from inner") ];
              children.stub.deep = stubIntegration "stub" lib (_lib: { });
            });
            children.machine.host = perSystemStubIntegration "machine" lib (_lib: { });
          })
        );
        beside = composed.caisson-core.finalizeTop (stubIntegration "stub" composed (_lib: { }));
        inner = top.children.stub.inner;
        deep = inner.children.stub.deep;
        host = top.children.system.x86_64-linux.children.machine.host;
      in
      selected top == [ ]
      && selected beside == [ ]
      && selected inner == [ "from the holder" ]
      && selected host == [ "from the holder" ]
      &&
        selected deep == [
          "from the holder"
          "from inner"
        ]
      &&
        entriesOf deep == [
          {
            file = "holder.nix";
            level = [ ];
          }
          {
            file = "inner.nix";
            level = [
              {
                type = "stub";
                name = "inner";
              }
            ];
          }
        ]
      && registry top == { }
      && registry inner == { }
      && registry deep == { };

    # What an evaluation adds for the nearest children of a class
    # (`forNearestChildren.extraDefaultModuleImports`) passes through
    # configurations of other classes and through a system, and it is
    # in the default of the nearest configurations of that class beneath
    # the evaluation, after the additions for all children. The
    # configurations beneath those do not inherit it. The additions
    # that reach a configuration are in tree order. A configuration of
    # the class gives its additions to its nearest descendants of the
    # class. Each entry carries its file, its level and
    # `nearest = true`.
    lifecycleNearestAdditionsConnectOnce =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
          systems = [ "x86_64-linux" ];
        };
        classed = class: stubIntegrationWith { inherit class; };
        perSystemClassed =
          class:
          stubIntegrationWith {
            inherit class;
            perSystem = true;
          };
        selected =
          manifest:
          builtins.concatMap (entry: entry.select manifest.value.seenLib) (
            manifest.defaultModuleImports.stub or [ ]
          );
        entriesOf =
          manifest:
          builtins.map (entry: {
            inherit (entry) file level;
            nearest = entry.nearest or false;
          }) (manifest.defaultModuleImports.stub or [ ]);
        addition = file: value: {
          select = _lib: [ value ];
          inherit file;
        };
        top = composed.caisson-core.finalizeTop (
          classed "holder" "holder" composed (lib: {
            forChildren.extraDefaultModuleImports.stub = [ (addition "all.nix" "for all") ];
            forNearestChildren.extraDefaultModuleImports.stub = [ (addition "holder.nix" "from the holder") ];
            children.group.layout = classed "group" "group" lib (lib: {
              forNearestChildren.extraDefaultModuleImports.stub = [ (addition "group.nix" "from the group") ];
              children.stub.near = classed "stub" "stub" lib (lib: {
                forNearestChildren.extraDefaultModuleImports.stub = [ (addition "near.nix" "from near") ];
                children.stub.nested = classed "stub" "stub" lib (lib: {
                  children.stub.nestedDeeper = classed "stub" "stub" lib (_lib: { });
                });
              });
            });
            children.machine.host = perSystemClassed "stub" "machine" lib (_lib: { });
          })
        );
        near = top.children.group.layout.children.stub.near;
        nested = near.children.stub.nested;
        nestedDeeper = nested.children.stub.nestedDeeper;
        host = top.children.system.x86_64-linux.children.machine.host;
      in
      selected top == [ ]
      && selected top.children.group.layout == [ "for all" ]
      &&
        selected near == [
          "for all"
          "from the holder"
          "from the group"
        ]
      &&
        selected host == [
          "for all"
          "from the holder"
        ]
      &&
        selected nested == [
          "for all"
          "from near"
        ]
      && selected nestedDeeper == [ "for all" ]
      && near.class == "stub"
      &&
        entriesOf near == [
          {
            file = "all.nix";
            level = [ ];
            nearest = false;
          }
          {
            file = "holder.nix";
            level = [ ];
            nearest = true;
          }
          {
            file = "group.nix";
            level = [
              {
                type = "group";
                name = "layout";
              }
            ];
            nearest = true;
          }
        ];

    # A deferred child is held under its integration as an entry: its
    # name, type, class and `finalize`, nothing evaluated. The parent's
    # full manifest, its history and its inputs evaluate without it.
    # `finalize` with args returns its manifest, finalized against the
    # parent's childless view, so it inherits what a child inherits and
    # the nearest additions for its class connect at it. The manifest
    # carries the args it takes and where their values came from, and
    # an arg the caller did not give fails when it is read.
    lifecycleDeferredChildren =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
        };
        addition = file: value: {
          select = _lib: [ value ];
          inherit file;
        };
        selected =
          manifest:
          builtins.concatMap (entry: entry.select manifest.value.seenLib) (
            manifest.defaultModuleImports.stub or [ ]
          );
        deferred =
          lib:
          lib.caisson-core.mkDeferredConfiguration {
            type = "deployed";
            class = "stub";
            record.published = "as web";
            configuration =
              {
                name,
                parent,
                args,
              }:
              stubIntegrationWith { class = "stub"; } "deployed" lib (_lib: {
                marker = args.db.address;
                key = args.db.key;
                argsNeeded = {
                  db.address = lib.caisson-core.mkArg { };
                  db.key = lib.caisson-core.mkArg { cacheable = true; };
                };
              }) { inherit name parent; };
          };
        top = composed.caisson-core.finalizeTop (
          stubIntegrationWith { class = "holder"; } "holder" composed (lib: {
            forChildren.extraDefaultModuleImports.stub = [ (addition "all.nix" "for all") ];
            forNearestChildren.extraDefaultModuleImports.stub = [ (addition "near.nix" "nearest") ];
            children.deployed.web = deferred lib;
            children.stub.plain = stubIntegrationWith { class = "stub"; } "stub" lib (_lib: { });
          })
        );
        entry = top.children.deployed.web;
        finalized = entry.finalize {
          args.db = {
            address = "10.0.0.5";
            key = "k";
          };
          argsSource = path: "given ${builtins.concatStringsSep "." path}";
        };
        # Without `db.key`, the evaluation reads the args it was given
        # and fails where it reads the one it was not.
        partial = entry.finalize {
          args.db.address = "10.0.0.6";
          argsSource = _: "given";
        };
      in
      core.isDeferred entry
      && entry.type == "deployed"
      && entry.class == "stub"
      && entry.published == "as web"
      &&
        builtins.attrNames top.children == [
          "deployed"
          "stub"
        ]
      && builtins.length top.inputs == 3
      && builtins.isList top.history
      && finalized.outputs.marker == "10.0.0.5"
      && finalized.parent.childless
      &&
        selected finalized == [
          "for all"
          "nearest"
        ]
      && finalized.argsNeeded.db.key.cacheable
      &&
        finalized.argsSource [
          "db"
          "key"
        ] == "given db.key"
      && finalized.discoverArgs { system = "x86_64-linux"; } == null
      && partial.outputs.marker == "10.0.0.6"
      && throws partial.value.config.key
      && throws (top.children.stub.plain.parent.children.deployed or (throw "absent"))
      && throws (
        core.mkDeferredConfiguration {
          type = "bad";
          configuration = { name, parent }: null;
        }
      );

    # The args a deferred configuration takes may depend on the args
    # above them: here `more` holds `second` only when `first` is 1.
    # The evaluation reads `argsNeeded` from the manifest it returns,
    # so filling `more` waits until `more` is read. A given arg that
    # `argsNeeded` does not declare is passed on. `discoverArgs` is read
    # from the manifest as well, for the system of the tool.
    lifecycleArgsFillFromTheManifest =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
        };
        entry =
          composed.caisson-core.deferChild
            {
              name = "member";
              parent = composed.caisson-core.libManifest;
            }
            (
              composed.caisson-core.mkDeferredConfiguration {
                type = "stub";
                configuration =
                  {
                    name,
                    parent,
                    args,
                  }:
                  stubIntegration "stub" composed (_lib: {
                    marker = args.more.second or "none";
                    extra = args.extra or null;
                    argsNeeded = {
                      first = composed.caisson-core.mkArg { };
                      more = if args.first == 1 then { second = composed.caisson-core.mkArg { }; } else { };
                    };
                    discoverArgs = { system }: "${name} under ${parent.type} for ${system}";
                  }) { inherit name parent; };
              }
            );
        finalize =
          args:
          entry.finalize {
            inherit args;
            argsSource = _: "given";
          };
        given = finalize {
          first = 1;
          more.second = "two";
          extra = "kept";
        };
      in
      given.outputs.marker == "two"
      && given.value.config.extra == "kept"
      && (finalize { first = 2; }).outputs.marker == "none"
      && throws (finalize { first = 1; }).outputs.marker
      # A value that is not an attribute set, given where `argsNeeded`
      # declares args beneath it, fails with an error that names its
      # path, which `builtins.tryEval` catches. The error of `//` on a
      # string would abort the whole suite instead.
      &&
        throws
          (finalize {
            first = 1;
            more = "two";
          }).outputs.marker
      && throws (finalize "all").outputs.marker
      && given.discoverArgs { system = "x86_64-linux"; } == "member under lib for x86_64-linux";

    # A leaf of `argsNeeded` that `mkArg` did not make, such as a
    # description given as a string, fails where the arg there is
    # forced, even when the arg is given. The args beside it are
    # passed on.
    lifecycleArgsRefuseALeafThatIsNotAnArg =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
        };
        entry =
          composed.caisson-core.deferChild
            {
              name = "member";
              parent = composed.caisson-core.libManifest;
            }
            (
              composed.caisson-core.mkDeferredConfiguration {
                type = "stub";
                configuration =
                  {
                    name,
                    parent,
                    args,
                  }:
                  stubIntegration "stub" composed (_lib: {
                    token = args.token;
                    other = args.other;
                    argsNeeded = {
                      token = "the API token";
                      other = composed.caisson-core.mkArg { };
                    };
                  }) { inherit name parent; };
              }
            );
        given = entry.finalize {
          args = {
            token = "given";
            other = "kept";
          };
          argsSource = _: "given";
        };
      in
      throws given.value.config.token && given.value.config.other == "kept";

    # What a level gives its direct children (`forDirectChildren`)
    # reaches its direct children of the class, a child
    # evaluated per system included, after the inherited defaults and
    # the nearest additions, and marked `direct = true`. It does not
    # pass through a configuration of another class, and the
    # configurations beneath a direct child do not inherit it.
    lifecycleDirectAdditionsReachDirectChildrenOnly =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
          systems = [ "x86_64-linux" ];
        };
        classed = class: stubIntegrationWith { inherit class; };
        addition = file: value: {
          select = _lib: [ value ];
          inherit file;
        };
        selected =
          manifest:
          builtins.concatMap (entry: entry.select manifest.value.seenLib) (
            manifest.defaultModuleImports.stub or [ ]
          );
        top = composed.caisson-core.finalizeTop (
          classed "holder" "holder" composed (lib: {
            forChildren.extraDefaultModuleImports.stub = [ (addition "all.nix" "for all") ];
            forNearestChildren.extraDefaultModuleImports.stub = [ (addition "near.nix" "nearest") ];
            forDirectChildren.extraDefaultModuleImports.stub = [ (addition "direct.nix" "direct") ];
            children.stub.child = classed "stub" "stub" lib (lib: {
              children.stub.grandchild = classed "stub" "stub" lib (_lib: { });
            });
            children.group.layout = classed "group" "group" lib (lib: {
              children.stub.inside = classed "stub" "stub" lib (_lib: { });
            });
            children.machine.host = stubIntegrationWith {
              class = "stub";
              perSystem = true;
            } "machine" lib (_lib: { });
          })
        );
        child = top.children.stub.child;
      in
      selected child == [
        "for all"
        "nearest"
        "direct"
      ]
      && (builtins.elemAt child.defaultModuleImports.stub 2).direct
      && selected child.children.stub.grandchild == [ "for all" ]
      &&
        selected top.children.group.layout.children.stub.inside == [
          "for all"
          "nearest"
        ]
      &&
        selected top.children.system.x86_64-linux.children.machine.host == [
          "for all"
          "nearest"
          "direct"
        ];

    # A structural configuration is no level for `forDirectChildren`,
    # as a system is not: what a level gives its direct children passes
    # through the structural configurations declared in it, at any
    # depth, to the first configuration on each path that is not
    # structural. A structural configuration does not receive it. What
    # a structural configuration gives its direct children follows
    # what it passes on, and a setting of `unsafeCrossChildReferences`
    # it makes replaces the one it received. A configuration of
    # another class that is not structural is a level.
    lifecycleDirectAdditionsPassThroughStructural =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
          systems = [ "x86_64-linux" ];
        };
        classed = class: stubIntegrationWith { inherit class; };
        grouping = stubIntegrationWith {
          class = "group";
          structural = true;
        } "group";
        addition = file: value: {
          select = _lib: [ value ];
          inherit file;
        };
        selected =
          manifest:
          builtins.concatMap (entry: entry.select manifest.value.seenLib) (
            manifest.defaultModuleImports.${manifest.class} or [ ]
          );
        levelOf =
          manifest: if manifest.crossChildLevel == null then null else manifest.crossChildLevel.name;
        top = composed.caisson-core.finalizeTop (
          classed "holder" "holder" composed (lib: {
            forDirectChildren.extraDefaultModuleImports.stub = [ (addition "top.nix" "from the top") ];
            forDirectChildren.extraDefaultModuleImports.group = [ (addition "top.nix" "for a group") ];
            forDirectChildren.unsafeCrossChildReferences.stub = true;
            children.group.rack = grouping lib (lib: {
              children.group.shelf = grouping lib (lib: {
                forDirectChildren.extraDefaultModuleImports.stub = [ (addition "shelf.nix" "from the shelf") ];
                children.stub.node = classed "stub" "stub" lib (lib: {
                  children.stub.inner = classed "stub" "stub" lib (_lib: { });
                });
                children.machine.host = stubIntegrationWith {
                  class = "stub";
                  perSystem = true;
                } "machine" lib (_lib: { });
              });
              children.stub.sideways = classed "stub" "stub" lib (_lib: { });
            });
            children.group.off = grouping lib (lib: {
              forDirectChildren.unsafeCrossChildReferences.stub = false;
              children.stub.unread = classed "stub" "stub" lib (_lib: { });
            });
            children.layout.disk = classed "layout" "layout" lib (lib: {
              children.stub.under = classed "stub" "stub" lib (_lib: { });
            });
          })
        );
        rack = top.children.group.rack;
        shelf = rack.children.group.shelf;
        node = shelf.children.stub.node;
        host = shelf.children.system.x86_64-linux.children.machine.host;
      in
      rack.structural
      && !node.structural
      && selected rack == [ ]
      && selected shelf == [ ]
      && levelOf rack == null
      &&
        selected node == [
          "from the top"
          "from the shelf"
        ]
      &&
        builtins.map (entry: entry.level) node.defaultModuleImports.stub == [
          [ ]
          [
            {
              type = "group";
              name = "rack";
            }
            {
              type = "group";
              name = "shelf";
            }
          ]
        ]
      && builtins.all (entry: entry.direct) node.defaultModuleImports.stub
      && selected node.children.stub.inner == [ ]
      &&
        selected host == [
          "from the top"
          "from the shelf"
        ]
      && selected rack.children.stub.sideways == [ "from the top" ]
      && levelOf node == "probe-project"
      && levelOf host == "probe-project"
      && levelOf node.children.stub.inner == null
      && levelOf top.children.group.off.children.stub.unread == null
      && selected top.children.layout.disk.children.stub.under == [ ];

    # `excludedDefaultModuleImports` of each container is handed down as
    # its `extraDefaultModuleImports` is, and the manifest holds the
    # entries in force as `excludedDefaultModuleImports`: through
    # `forChildren` to every configuration of the class beneath, through
    # `forNearestChildren` to the nearest ones, and through
    # `forDirectChildren` to the direct children. Each container records
    # the field, empty where the evaluation gives none.
    lifecycleExclusionsAreHandedDownByContainer =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
        };
        classed = class: stubIntegrationWith { inherit class; };
        exclusion = file: value: {
          select = _lib: [ value ];
          inherit file;
        };
        excluded =
          manifest:
          builtins.concatMap (entry: entry.select manifest.value.seenLib) (
            manifest.excludedDefaultModuleImports.stub or [ ]
          );
        top = composed.caisson-core.finalizeTop (
          classed "holder" "holder" composed (lib: {
            forChildren.excludedDefaultModuleImports.stub = [ (exclusion "all.nix" "all") ];
            forNearestChildren.excludedDefaultModuleImports.stub = [ (exclusion "near.nix" "nearest") ];
            forDirectChildren.excludedDefaultModuleImports.stub = [ (exclusion "direct.nix" "direct") ];
            children.stub.child = classed "stub" "stub" lib (lib: {
              children.stub.grandchild = classed "stub" "stub" lib (_lib: { });
            });
            children.group.layout = classed "group" "group" lib (lib: {
              children.stub.inside = classed "stub" "stub" lib (_lib: { });
            });
          })
        );
        child = top.children.stub.child;
      in
      excluded child == [
        "all"
        "nearest"
        "direct"
      ]
      && (builtins.elemAt child.excludedDefaultModuleImports.stub 1).nearest
      && (builtins.elemAt child.excludedDefaultModuleImports.stub 2).direct
      && excluded child.children.stub.grandchild == [ "all" ]
      &&
        excluded top.children.group.layout.children.stub.inside == [
          "all"
          "nearest"
        ]
      && child.forChildren.excludedDefaultModuleImports == { }
      && child.forNearestChildren.excludedDefaultModuleImports == { }
      && child.forDirectChildren.excludedDefaultModuleImports == { };

    # `extraDefaultTags` and `excludedDefaultTags` of each container are
    # handed down as the selections are, and the manifest holds the
    # entries in force as `defaultTags` and `excludedDefaultTags`.
    lifecycleTagsAreHandedDownByContainer =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
        };
        classed = class: stubIntegrationWith { inherit class; };
        tagged = file: tags: { inherit file tags; };
        tagsIn =
          field: manifest: builtins.concatMap (entry: entry.tags) (manifest.${field}.stub or [ ]);
        top = composed.caisson-core.finalizeTop (
          classed "holder" "holder" composed (lib: {
            forChildren.extraDefaultTags.stub = [ (tagged "all.nix" [ "all" ]) ];
            forNearestChildren.extraDefaultTags.stub = [ (tagged "near.nix" [ "nearest" ]) ];
            forDirectChildren.excludedDefaultTags.stub = [ (tagged "direct.nix" [ "direct" ]) ];
            children.stub.child = classed "stub" "stub" lib (lib: {
              children.stub.grandchild = classed "stub" "stub" lib (_lib: { });
            });
          })
        );
        child = top.children.stub.child;
      in
      tagsIn "defaultTags" child == [
        "all"
        "nearest"
      ]
      && tagsIn "excludedDefaultTags" child == [ "direct" ]
      && tagsIn "defaultTags" child.children.stub.grandchild == [ "all" ]
      && tagsIn "excludedDefaultTags" child.children.stub.grandchild == [ ]
      && child.forChildren.extraDefaultTags == { };

    # `unsafeCrossChildReferences.<class>` lets the configurations of
    # the class it reaches read the full evaluation of the level that
    # set it (`crossChildLevel`), where they would otherwise see only
    # its childless view. Each container reaches as it does for
    # additions. A setting through `forDirectChildren` beats one through
    # `forNearestChildren`, which beats one through `forChildren`, and
    # within one container the nearest parent wins. A setting through
    # `forNearestChildren` connects at the nearest configuration of its
    # class whether or not it wins there.
    lifecycleCrossChildReferences =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
        };
        classed = class: stubIntegrationWith { inherit class; };
        levelOf =
          manifest: if manifest.crossChildLevel == null then null else manifest.crossChildLevel.name;
        top = composed.caisson-core.finalizeTop (
          classed "holder" "holder" composed (lib: {
            forNearestChildren.unsafeCrossChildReferences.stub = true;
            children.group.layout = classed "group" "group" lib (lib: {
              children.stub.node = classed "stub" "stub" lib (lib: {
                children.stub.inner = classed "stub" "stub" lib (_lib: { });
              });
            });
            children.stub.sibling = classed "stub" "stub" lib (_lib: { });
            children.outer.wide = classed "outer" "outer" lib (lib: {
              forChildren.unsafeCrossChildReferences.leaf = true;
              forDirectChildren.unsafeCrossChildReferences.stub = true;
              children.outer.mid = classed "outer" "outer" lib (lib: {
                forChildren.unsafeCrossChildReferences.leaf = true;
                children.leaf.deep = classed "leaf" "leaf" lib (_lib: { });
              });
              children.leaf.shallow = classed "leaf" "leaf" lib (_lib: { });
              children.stub.direct = classed "stub" "stub" lib (_lib: { });
            });
          })
        );
        node = top.children.group.layout.children.stub.node;
        wide = top.children.outer.wide;
      in
      levelOf node == "probe-project"
      && !node.crossChildLevel.childless
      && node.crossChildLevel.children ? group
      && levelOf node.children.stub.inner == null
      && levelOf top.children.stub.sibling == "probe-project"
      && levelOf wide.children.stub.direct == "wide"
      && levelOf wide.children.outer.mid.children.leaf.deep == "mid"
      && levelOf wide.children.leaf.shallow == "wide"
      && node.crossChildLevelPath == [ ]
      &&
        wide.children.stub.direct.crossChildLevelPath == [
          {
            type = "outer";
            name = "wide";
          }
        ];

    # `unsafeCrossChildReferences.<class> = false` takes part in
    # precedence as `true` does. A nearer parent that sets it to false
    # through `forChildren` turns off a true from above for the
    # configurations beneath it, and leaves the true in force elsewhere.
    lifecycleCrossChildReferencesNearerFalseWins =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
        };
        classed = class: stubIntegrationWith { inherit class; };
        top = composed.caisson-core.finalizeTop (
          classed "holder" "holder" composed (lib: {
            forChildren.unsafeCrossChildReferences.stub = true;
            children.group.off = classed "group" "group" lib (lib: {
              forChildren.unsafeCrossChildReferences.stub = false;
              children.stub.inside = classed "stub" "stub" lib (lib: {
                children.group.on = classed "group" "group" lib (lib: {
                  forChildren.unsafeCrossChildReferences.stub = true;
                  children.stub.deep = classed "stub" "stub" lib (_lib: { });
                });
              });
            });
            children.stub.outside = classed "stub" "stub" lib (_lib: { });
          })
        );
        inside = top.children.group.off.children.stub.inside;
      in
      inside.crossChildLevel == null
      && inside.crossChildLevelPath == null
      && top.children.stub.outside.crossChildLevelPath == [ ]
      && !top.children.stub.outside.crossChildLevel.childless
      &&
        inside.children.group.on.children.stub.deep.crossChildLevelPath == [
          {
            type = "group";
            name = "off";
          }
          {
            type = "stub";
            name = "inside";
          }
          {
            type = "group";
            name = "on";
          }
        ];

    # A false through `forDirectChildren` beats a true through
    # `forNearestChildren`, and a false through `forNearestChildren`
    # beats a true through `forChildren`. A true through
    # `forDirectChildren` still beats a false through
    # `forNearestChildren`.
    lifecycleCrossChildReferencesFalseByContainer =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
        };
        classed = class: stubIntegrationWith { inherit class; };
        top = composed.caisson-core.finalizeTop (
          classed "holder" "holder" composed (lib: {
            forChildren.unsafeCrossChildReferences.stub = true;
            forNearestChildren.unsafeCrossChildReferences.stub = true;
            forDirectChildren.unsafeCrossChildReferences.stub = false;
            children.stub.direct = classed "stub" "stub" lib (lib: {
              children.stub.below = classed "stub" "stub" lib (_lib: { });
            });
            children.group.near = classed "group" "group" lib (lib: {
              forNearestChildren.unsafeCrossChildReferences.stub = false;
              children.stub.nearest = classed "stub" "stub" lib (_lib: { });
            });
            children.group.both = classed "group" "group" lib (lib: {
              forNearestChildren.unsafeCrossChildReferences.stub = false;
              forDirectChildren.unsafeCrossChildReferences.stub = true;
              children.stub.child = classed "stub" "stub" lib (_lib: { });
            });
          })
        );
        direct = top.children.stub.direct;
      in
      direct.crossChildLevel == null
      # The nearest setting connected at `direct` whether or not it won,
      # so beneath it the true through `forChildren` is in force.
      && direct.children.stub.below.crossChildLevelPath == [ ]
      && top.children.group.near.children.stub.nearest.crossChildLevel == null
      &&
        top.children.group.both.children.stub.child.crossChildLevelPath == [
          {
            type = "group";
            name = "both";
          }
        ];

    # Only the configurations of a class `unsafeCrossChildReferences`
    # names get the full evaluation of the level, and only on their
    # full manifests. A configuration of another class finds it on no
    # manifest it can read: not on its parent, its ancestors, the
    # nearest ancestor of each integration or itself, and not in the
    # lib a reader of the parent reaches through its value. That holds
    # for one nested in a configuration of a named class, and for one
    # evaluated per system there, whose parent is a system. The lib
    # of a childless evaluation finalizes children with nothing. A
    # configuration with no class has no `crossChildLevel` field.
    lifecycleCrossChildFullOnlyForTheNamedClasses =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
          systems = [ "x86_64-linux" ];
        };
        classed = class: stubIntegrationWith { inherit class; };
        hidden = [
          "crossChildFull"
          "crossChildFrom"
          "nearestCrossPending"
          "_crossChildLevels"
        ];
        holdsNone = manifest: builtins.all (field: !(manifest ? ${field})) hidden;
        top = composed.caisson-core.finalizeTop (
          classed "holder" "holder" composed (lib: {
            forChildren.unsafeCrossChildReferences.leaf = true;
            children.group.mid = classed "group" "group" lib (lib: {
              forNearestChildren.unsafeCrossChildReferences.leaf = true;
              forDirectChildren.unsafeCrossChildReferences.leaf = true;
              children.stub.other = classed "stub" "stub" lib (_lib: { });
              children.leaf.named = classed "leaf" "leaf" lib (lib: {
                children.stub.inner = classed "stub" "stub" lib (_lib: { });
                children.machine.host = stubIntegrationWith {
                  class = "stub";
                  perSystem = true;
                } "machine" lib (_lib: { });
              });
              children.plain.unclassed = stubIntegrationWith { } "plain" lib (_lib: { });
            });
          })
        );
        mid = top.children.group.mid;
        other = mid.children.stub.other;
        named = mid.children.leaf.named;
        inner = named.children.stub.inner;
        host = named.children.system.x86_64-linux.children.machine.host;
        # Every manifest of an ancestor `manifest` can read, and the
        # manifest of the lib each one's value holds.
        readable =
          manifest:
          let
            ancestors = [ manifest.parent ] ++ manifest.ancestors ++ builtins.attrValues manifest.nearest;
          in
          ancestors
          ++ builtins.map (ancestor: ancestor.value.seenLib.caisson-core.evalManifest) (
            builtins.filter (ancestor: ancestor ? value.seenLib) ancestors
          );
        levelOf = manifest: manifest.crossChildLevel or null;
        pathOf = manifest: manifest.crossChildLevelPath or null;
        seesNoLevel =
          manifest:
          levelOf manifest == null
          && builtins.all (ancestor: levelOf ancestor == null && pathOf ancestor == null) (
            readable manifest
          );
        forged =
          other.parent.value.seenLib.caisson-core.finalizeChild
            {
              name = "forged";
              inherit (other) parent;
            }
            {
              _caissonConfiguration = true;
              __functor =
                _self:
                { name, parent }:
                {
                  _type = "caisson-manifest";
                  levels = parent._crossChildLevels or null;
                };
            };
      in
      other.crossChildLevel == null
      && builtins.all holdsNone ([ other ] ++ other.ancestors)
      && builtins.all holdsNone ([ named ] ++ named.ancestors)
      && forged.levels == {
        from = { };
        nearest = { };
        direct = { };
      }
      && named.crossChildLevel.name == "mid"
      && !named.crossChildLevel.childless
      && named.crossChildLevelPath == [
        {
          type = "group";
          name = "mid";
        }
      ]
      && named.value.seenLib.caisson-core.evalManifest.crossChildLevel.name == "mid"
      && named.childlessManifest.crossChildLevel == null
      && named.childlessManifest.crossChildLevelPath == null
      && inner.parent.name == "named"
      && builtins.length (readable inner) > builtins.length inner.ancestors
      && builtins.all seesNoLevel [
        other
        inner
        host
      ]
      && !(mid.children.plain.unclassed ? crossChildLevel)
      && !(mid.children.plain.unclassed ? crossChildLevelPath);

    # A child declared as a plain function of `{ name, parent }` gets no
    # levels, even when the configuration it builds is of a class that
    # `unsafeCrossChildReferences` names: the levels go only to what
    # `mkConfiguration` returns, so the code of a plain function cannot
    # read them.
    lifecycleCrossChildNoneForAPlainFunctionChild =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
        };
        classed = class: stubIntegrationWith { inherit class; };
        top = composed.caisson-core.finalizeTop (
          classed "holder" "holder" composed (lib: {
            forChildren.unsafeCrossChildReferences.stub = true;
            children.stub.typed = classed "stub" "stub" lib (_lib: { });
            children.stub.plain =
              { name, parent }: classed "stub" "stub" lib (_lib: { }) { inherit name parent; };
          })
        );
        plain = top.children.stub.plain;
      in
      plain.type == "stub"
      && plain.crossChildLevel == null
      && plain.crossChildLevelPath == null
      && top.children.stub.typed.crossChildLevelPath == [ ];

    # An `evaluate` that names `crossChildFull` receives the full
    # manifest of the configuration it evaluates, in the childless
    # view too, where the configuration sets
    # `unsafeCrossChildReferences` for some class; null elsewhere.
    lifecycleEvaluateReceivesCrossChildFull =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
        };
        reader =
          setting:
          composed.caisson-core.mkConfiguration {
            type = "reader";
            class = "reader";
            evaluate =
              {
                lib,
                manifest,
                crossChildFull,
              }:
              let
                base = stubEvaluate (lib: {
                  forDirectChildren.unsafeCrossChildReferences.stub = setting;
                  children.stub.member = stubIntegrationWith { class = "stub"; } "stub" lib (_lib: { });
                }) { inherit lib manifest; };
              in
              base
              // {
                value = base.value // {
                  members = if crossChildFull == null then null else builtins.attrNames crossChildFull.children.stub;
                };
              };
          };
        on = composed.caisson-core.finalizeTop (reader true);
        off = composed.caisson-core.finalizeTop (reader false);
      in
      on.childlessManifest.value.members == [ "member" ]
      && on.value.members == [ "member" ]
      && off.childlessManifest.value.members == null;

    # `elide` keeps, of each path, its last segment and the segments
    # where paths that end in the same name fork. A name that is alone
    # stays bare whatever sits above it, so a system above a
    # configuration with a single system in force drops out, and the
    # same name at several systems keeps the system.
    elideKeepsTheNameAndTheForks =
      let
        segment = type: name: { inherit type name; };
        system = segment "system";
        nixos = segment "nixos";
        home = segment "home-manager";
        structural = segment "structural";
      in
      core.elide [ ] == [ ]
      &&
        core.elide [
          [
            (system "x86_64-linux")
            (nixos "hostname1")
          ]
          [
            (system "x86_64-linux")
            (nixos "hostname2")
          ]
          [
            (system "aarch64-linux")
            (nixos "hostname2")
          ]
        ] == [
          [ "hostname1" ]
          [
            "x86_64-linux"
            "hostname2"
          ]
          [
            "aarch64-linux"
            "hostname2"
          ]
        ]
      # A shared prefix and a segment on which no paths diverge never
      # appear.
      &&
        core.elide [
          [
            (nixos "hostname2")
            (system "x86_64-linux")
            (structural "sub")
            (home "user")
          ]
          [
            (nixos "hostname2")
            (system "aarch64-linux")
            (structural "sub")
            (home "user")
          ]
        ] == [
          [
            "x86_64-linux"
            "user"
          ]
          [
            "aarch64-linux"
            "user"
          ]
        ]
      # Names that do not collide gain nothing, though their paths
      # differ.
      &&
        core.elide [
          [
            (structural "top")
            (structural "a")
            (nixos "laptop")
          ]
          [
            (structural "top")
            (structural "b")
            (nixos "desktop")
          ]
        ] == [
          [ "laptop" ]
          [ "desktop" ]
        ]
      # A fork between branches that hold a name under several types
      # keeps the type.
      &&
        core.elide [
          [
            (nixos "nas")
            (home "alice")
          ]
          [
            (segment "colmena" "nas")
            (home "alice")
          ]
        ] == [
          [
            "nixos/nas"
            "alice"
          ]
          [
            "colmena/nas"
            "alice"
          ]
        ]
      # A fork inside a branch is kept beside the fork above it.
      &&
        core.elide [
          [
            (system "x86_64-linux")
            (nixos "hostname1")
            (home "user")
          ]
          [
            (system "x86_64-linux")
            (nixos "hostname2")
            (home "user")
          ]
          [
            (system "aarch64-linux")
            (nixos "hostname2")
            (home "user")
          ]
        ] == [
          [
            "x86_64-linux"
            "hostname1"
            "user"
          ]
          [
            "x86_64-linux"
            "hostname2"
            "user"
          ]
          [
            "aarch64-linux"
            "user"
          ]
        ]
      # Where several segments would tell paths apart, the fork is the
      # segment nearest the top configuration: the widest scope that separates them.
      # The segments beneath it differ too and are left out.
      &&
        core.elide [
          [
            (structural "a")
            (structural "x")
            (nixos "host-1")
          ]
          [
            (structural "b")
            (structural "y")
            (nixos "host-1")
          ]
          [
            (structural "a")
            (structural "x")
            (nixos "host-2")
          ]
        ] == [
          [
            "a"
            "host-1"
          ]
          [
            "b"
            "host-1"
          ]
          [ "host-2" ]
        ]
      # The same holds where the segments beneath the fork are
      # systems: a name in two groups, each at another system, is told
      # apart by the group, and the system is left out.
      &&
        core.elide [
          [
            (structural "a")
            (system "x86_64-linux")
            (nixos "host-1")
          ]
          [
            (structural "b")
            (system "aarch64-linux")
            (nixos "host-1")
          ]
        ] == [
          [
            "a"
            "host-1"
          ]
          [
            "b"
            "host-1"
          ]
        ]
      # A path that ends at the fork keeps its last segment alone, and
      # a path that goes on keeps the segment where it does. The cases
      # are a check of a configuration with a check of the same name in
      # a configuration nested in it, and a configuration with a
      # configuration of the same name nested in it.
      &&
        core.elide [
          [
            (nixos "laptop")
            (segment "check" "toplevel")
          ]
          [
            (nixos "laptop")
            (nixos "installer")
            (segment "check" "toplevel")
          ]
          [ (nixos "laptop") ]
          [
            (nixos "laptop")
            (nixos "laptop")
          ]
        ] == [
          [ "toplevel" ]
          [
            "installer"
            "toplevel"
          ]
          [ "laptop" ]
          [
            "laptop"
            "laptop"
          ]
        ]
      # Equal paths stay equal, for whoever publishes them to report.
      &&
        core.elide [
          [ (nixos "twin") ]
          [ (nixos "twin") ]
        ] == [
          [ "twin" ]
          [ "twin" ]
        ];

    # A segment kept as its name does not let a path, written out with
    # `/`, equal a path in another branch whose segment is kept as
    # `type/name`. The branch whose name would is kept as `type/name`
    # too, and a branch that clashes with nothing keeps its name.
    elideWrittenNamesDoNotClash =
      let
        segment = type: name: { inherit type name; };
        nixos = segment "nixos";
        structural = segment "structural";
      in
      core.elide [
        [
          (nixos "a")
          (nixos "h")
        ]
        [
          (structural "a")
          (nixos "h")
        ]
        [
          (structural "nixos")
          (structural "a")
          (nixos "h")
        ]
        [
          (structural "nixos")
          (structural "b")
          (nixos "h")
        ]
        [
          (structural "c")
          (nixos "h")
        ]
      ] == [
        [
          "nixos/a"
          "h"
        ]
        [
          "structural/a"
          "h"
        ]
        [
          "structural/nixos"
          "a"
          "h"
        ]
        [
          "structural/nixos"
          "b"
          "h"
        ]
        [
          "c"
          "h"
        ]
      ];

    # Over many sets of distinct paths, whose types and names are drawn
    # from a few words that serve as both, the segments `elide` keeps,
    # written out with `/`, differ for every two paths. The paths end
    # in a segment of one type, and the sets are drawn by a fixed
    # pseudo-random sequence from every path of up to three segments
    # above the last.
    elideWrittenNamesAreDistinct =
      let
        words = [
          "x"
          "y"
          "a"
        ];
        segments = builtins.concatMap (type: builtins.map (name: { inherit type name; }) words) (
          builtins.filter (word: word != "a") words
        );
        above =
          length:
          if length == 0 then
            [ [ ] ]
          else
            builtins.concatMap (prefix: builtins.map (s: prefix ++ [ s ]) segments) (above (length - 1));
        universe =
          builtins.concatMap
            (
              leaf:
              builtins.map (prefix: prefix ++ [ leaf ]) (
                builtins.concatMap above [
                  0
                  1
                  2
                  3
                ]
              )
            )
            [
              {
                type = "x";
                name = "h";
              }
              {
                type = "x";
                name = "x";
              }
            ];
        size = builtins.length universe;
        next = seed: builtins.bitAnd (seed * 1103515245 + 12345) 2147483647;
        draw =
          count: seed:
          if count == 0 then
            [ ]
          else
            [ (builtins.elemAt universe (seed - seed / size * size)) ] ++ draw (count - 1) (next seed);
        distinct = list: builtins.attrNames (builtins.groupBy builtins.toJSON list);
        unique = list: builtins.length (distinct list) == builtins.length list;
        holdsFor =
          paths:
          let
            distinctPaths = builtins.map builtins.fromJSON (distinct paths);
          in
          unique (builtins.map (builtins.concatStringsSep "/") (core.elide distinctPaths));
        sets = builtins.genList (i: draw (2 + i - i / 9 * 9) (next (next (i + 1)))) 600;
      in
      holdsFor universe && builtins.all holdsFor sets;

    # What `mkConfiguration` returns is a configuration, callable as a
    # function of exactly `{ name, parent }`, so a parent finalizes it as it
    # finalizes any other. The `record` of an integration is carried on
    # both views and may not name a field mkConfiguration writes. A top is
    # finalized only under a lib that carries a manifest.
    lifecycleEvaluationIsAConfiguration =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
        };
        configuration =
          record:
          composed.caisson-core.mkConfiguration {
            type = "stub";
            evaluate = _: { value = { }; };
            inherit record;
          };
        recorded = composed.caisson-core.finalizeTop (configuration {
          ecosystemSrc = "/src";
        });
        child = composed.caisson-core.finalizeChild {
          name = "declared";
          parent = recorded.childlessManifest;
        } (configuration { });
      in
      composed.caisson-core.functions.functionArgs (configuration { }) == {
        name = false;
        parent = false;
      }
      && recorded.ecosystemSrc == "/src"
      && recorded.childlessManifest.ecosystemSrc == "/src"
      && recorded.outputs == { }
      && child.name == "declared"
      && child.nearest.stub.name == "probe-project"
      &&
        throws
          (composed.caisson-core.finalizeTop (configuration {
            children = { };
          }))._type
      && throws (composed.caisson-core.finalizeTop { })
      && throws (core.finalizeTop (configuration { }));

    lifecyclePkgSetsMustBeAFunctionReturningAnAttrset =
      throws (
        core.mkLib {
          dependencies = { };
          pkgSets = { };
        }
      )
      && throws (
        core.mkLib {
          dependencies = { };
          pkgSets = _lib: [ ];
        }
      );

    # The history of each stage begins with the history of the stage
    # before it: the prefix consistency the record promises, compared
    # on each event's identity.
    lifecycleStageHistoriesArePrefixes =
      let
        composed = core.mkLib {
          dependencies = { };
          name = "probe-project";
          libOverlays = lib: {
            base = lib.caisson-core.mkLibOverlay ./fixtures/history-overlays/base;
            top = lib.caisson-core.mkLibOverlay ./fixtures/history-overlays/top;
          };
          libOverlayImports = lib: [
            lib.caisson-core.libManifest.libOverlays.base
            lib.caisson-core.libManifest.libOverlays.top
            {
              imports = [ ];
              overlay = _final: _prev: { coreSeen = lib; };
            }
          ];
          modules = lib: {
            nixos.local = lib.caisson-core.mkModule "nixos" ({ ... }: { });
          };
          configs = lib: { nixos.probe.bootstrapSeen = lib; };
        };
        identity = e: {
          inherit (e)
            manifest
            type
            operation
            key
            index
            origin
            ;
        };
        historyOf = lib: builtins.map identity lib.caisson-core.libManifest.history;
        core' = historyOf composed.coreSeen;
        bootstrap = historyOf composed.caisson-core.libManifest.configs.nixos.probe.bootstrapSeen;
        full = historyOf composed;
        prefix = short: long: short == builtins.genList (builtins.elemAt long) (builtins.length short);
      in
      prefix core' bootstrap
      && prefix bootstrap full
      && builtins.length core' < builtins.length bootstrap
      && builtins.length bootstrap < builtins.length full
      && builtins.all (e: e.operation == "registry") (
        builtins.genList (i: builtins.elemAt full (builtins.length bootstrap + i)) (
          builtins.length full - builtins.length bootstrap
        )
      );

    # A registration under a forced entry's key replaces it from the
    # bootstrap stage on: the core lib keeps the entry caisson-core ships,
    # the returned lib has the replacement, and the history records the
    # replacement as a later layer, so `definers` names it the winner.
    lifecycleReplacingAForcedEntryAppliesFromBootstrap =
      let
        composed = core.mkLib {
          dependencies = { };
          libOverlays = lib: {
            "caisson-core/strings" = lib.caisson-core.mkLibOverlay (
              { ... }:
              {
                overlay = _final: prev: {
                  caisson-core = prev.caisson-core // {
                    strings = "replaced";
                  };
                };
              }
            );
          };
          libOverlayImports = lib: [
            {
              imports = [ ];
              overlay = _final: _prev: { coreSeen = lib; };
            }
          ];
        };
        stringsDefiners = core.definers composed.caisson-core.libManifest [
          "caisson-core"
          "strings"
        ];
      in
      composed.caisson-core.strings == "replaced"
      && builtins.isAttrs composed.coreSeen.caisson-core.strings
      &&
        builtins.map (d: d.key) stringsDefiners == [
          "caisson-core/strings"
          "caisson-core/strings"
        ]
      && (builtins.elemAt stringsDefiners 1).value == "replaced";

    # A registry function takes its reader from the library it is
    # handed, so a composition that registers another
    # `caisson-core/readers` entry reads its directories with that
    # entry.
    lifecycleReadersComeFromTheLibraryHandedIn =
      let
        composed = core.mkLib {
          dependencies = { };
          libOverlays = lib: {
            "caisson-core/readers" = lib.caisson-core.mkLibOverlay (
              { ... }:
              {
                overlay = _final: prev: {
                  caisson-core = prev.caisson-core // {
                    mkModules = dir: { generic.readBy = "the replacement, at ${baseNameOf dir}"; };
                  };
                };
              }
            );
          };
          modules = lib: lib.caisson-core.mkModules ./fixtures/modules-dir;
        };
      in
      composed.caisson-core.libManifest.modules.generic == {
        readBy = "the replacement, at modules-dir";
      };

    # `libOverlayImports` replaces the default selection, the entry
    # named `default`, and `extraLibOverlayImports` adds to the
    # selection, whichever it is.
    lifecycleExtraLibOverlayImportsAddToTheSelection =
      let
        marking = name: {
          imports = [ ];
          overlay = _final: _prev: { ${name} = true; };
        };
        compose =
          selection:
          core.mkLib (
            {
              dependencies = { };
              libOverlays = _lib: {
                default = marking "default";
                other = marking "other";
              };
            }
            // selection
          );
        marks = lib: {
          default = lib.default or false;
          other = lib.other or false;
          added = lib.added or false;
        };
      in
      marks (compose { }) == {
        default = true;
        other = false;
        added = false;
      }
      &&
        marks (compose {
          libOverlayImports = lib: [ lib.caisson-core.libManifest.libOverlays.other ];
        }) == {
          default = false;
          other = true;
          added = false;
        }
      &&
        marks (compose {
          extraLibOverlayImports = _lib: [ (marking "added") ];
        }) == {
          default = true;
          other = false;
          added = true;
        }
      &&
        marks (compose {
          libOverlayImports = lib: [ lib.caisson-core.libManifest.libOverlays.other ];
          extraLibOverlayImports = _lib: [ (marking "added") ];
        }) == {
          default = false;
          other = true;
          added = true;
        }
      && throws (compose {
        extraLibOverlayImports = [ ];
      });

    # The entries named `core` and `default` mean the same for a
    # project the composition lists as for the composition: `core`
    # composes whatever the selection, `default` composes unless a
    # selection replaces it, and any other entry composes once a
    # selection names it.
    lifecycleCoreAndDefaultLibOverlaysOfAProject =
      let
        marking = name: {
          imports = [ ];
          overlay = _final: _prev: { ${name} = true; };
        };
        compose =
          selection:
          core.mkLib (
            {
              dependencies = { };
              projects = _dependencies: {
                dep.libOverlays = {
                  core = marking "depCore";
                  default = marking "depDefault";
                  extra = marking "depExtra";
                };
              };
              libOverlays = _lib: {
                core = marking "localCore";
                default = marking "localDefault";
                extra = marking "localExtra";
              };
            }
            // selection
          );
        marks = lib: {
          depCore = lib.depCore or false;
          depDefault = lib.depDefault or false;
          depExtra = lib.depExtra or false;
          localCore = lib.localCore or false;
          localDefault = lib.localDefault or false;
          localExtra = lib.localExtra or false;
        };
      in
      marks (compose { }) == {
        depCore = true;
        depDefault = true;
        depExtra = false;
        localCore = true;
        localDefault = true;
        localExtra = false;
      }
      &&
        marks (compose {
          extraLibOverlayImports = lib: [ lib.caisson-core.libManifest.libOverlays."dep/extra" ];
        }) == {
          depCore = true;
          depDefault = true;
          depExtra = true;
          localCore = true;
          localDefault = true;
          localExtra = false;
        }
      &&
        marks (compose {
          libOverlayImports = _lib: [ ];
        }) == {
          depCore = true;
          depDefault = false;
          depExtra = false;
          localCore = true;
          localDefault = false;
          localExtra = false;
        };

    # The manifest records how the composition selected its lib
    # overlays: the act, the entries named `core` and `default` with
    # the file each was built from, and the keys the selection named.
    lifecycleLibOverlaySelectionIsRecorded =
      let
        composed = core.mkLib {
          dependencies = { };
          projects = _dependencies: {
            dep.libOverlays = {
              default = {
                imports = [ ];
                overlay = _final: _prev: { };
              };
            };
          };
          libOverlays = lib: {
            core = lib.caisson-core.mkLibOverlay ./fixtures/history-overlays/base;
            extra = lib.caisson-core.mkLibOverlay ./fixtures/history-overlays/top;
          };
          extraLibOverlayImports = lib: [ lib.caisson-core.libManifest.libOverlays.extra ];
        };
        record = composed.caisson-core.libManifest.libOverlayImports;
      in
      record == {
        act = "appended";
        core = [
          {
            key = "core";
            level = null;
            file = toString ./fixtures/history-overlays/base;
          }
        ];
        default = [
          {
            key = "dep/default";
            level = null;
            file = null;
          }
        ];
        selected = [
          "dep/default"
          "extra"
        ];
      };

    # A selection may name a registered lib overlay by its key. The
    # record lists that key, as it lists the key of an overlay selected
    # as an entry.
    lifecycleLibOverlaySelectionByNameIsRecorded =
      let
        composed = core.mkLib {
          dependencies = { };
          libOverlays = lib: {
            core = lib.caisson-core.mkLibOverlay ./fixtures/history-overlays/base;
            extra = lib.caisson-core.mkLibOverlay ./fixtures/history-overlays/top;
          };
          libOverlayImports = lib: [
            "extra"
            lib.caisson-core.libManifest.libOverlays.core
          ];
        };
      in
      composed.caisson-core.libManifest.libOverlayImports.selected == [
        "extra"
        "core"
      ];

    # `definers` names every layer that defines a path, the winner last,
    # with the value after each layer and its binding position when the
    # position lies in the layer's file. A layer returning
    # `prev.x // { ... }` carries the names under `x` without defining
    # them, and a computed name reports no position.
    lifecycleDefinersNameTheWinnerAndTheShadowed =
      let
        composed = core.mkLib {
          dependencies = { };
          libOverlays = lib: {
            base = lib.caisson-core.mkLibOverlay ./fixtures/history-overlays/base;
            top = lib.caisson-core.mkLibOverlay ./fixtures/history-overlays/top;
          };
          libOverlayImports = lib: [
            lib.caisson-core.libManifest.libOverlays.base
            lib.caisson-core.libManifest.libOverlays.top
          ];
        };
        manifest = composed.caisson-core.libManifest;
        definersOf = path: core.definers manifest path;
        greeting = definersOf [
          "probe"
          "greeting"
        ];
        made = definersOf [
          "probe"
          "made"
        ];
        computed = definersOf [
          "probe"
          "computed"
        ];
      in
      builtins.map (d: d.key) greeting == [
        "base"
        "top"
      ]
      &&
        builtins.map (d: d.value) greeting == [
          "from base"
          "from top"
        ]
      && composed.probe.greeting == "from top"
      && builtins.all (
        d: d.position.file == toString ./fixtures/history-overlays + "/${d.key}/default.nix"
      ) greeting
      && builtins.map (d: d.key) made == [ "base" ]
      && (builtins.head made).position.line == 8
      && builtins.map (d: d.key) computed == [ "base" ]
      && (builtins.head computed).position == null
      && definersOf [ "absent" ] == [ ];

    lifecycleNameMustBeAString =
      throws (
        core.mkLib {
          dependencies = { };
          name = [ "my-project" ];
        }
      )
      && throws (
        core.mkLib {
          dependencies = { };
          name = 1;
        }
      );

    # A project name is a part of the keys of the project's entries,
    # `modules.<class>.<name>@<project>` and `<project>/<name>`, so
    # `mkLib` refuses a `name`, and the name of a project `projects`
    # returns, that is empty or holds `@` or `/`. A name with other
    # punctuation is accepted.
    lifecycleProjectNameMustFitTheKeys =
      let
        named =
          name:
          core.mkLib {
            dependencies = { };
            inherit name;
          };
        consumed =
          name:
          builtins.attrNames
            (core.mkLib {
              dependencies.dep = projectTree;
              projects = dependencies: { ${name} = import dependencies.dep; };
            }).caisson-core.libManifest.modules.nixos;
      in
      throws (named "acme@corp")
      && throws (named "acme/gaming")
      && throws (named "")
      && !throws (named "my-project.v2_x+y")
      && throws (consumed "acme@corp")
      && throws (consumed "acme/gaming")
      && throws (consumed "")
      && !throws (consumed "my-dep.v2_x+y");

    # A module of the registry is keyed by the project that registered
    # it: the name its manifest declares, or the name it is listed under
    # where it declares none. `mkLib` refuses two listed projects that
    # would key their modules by the same project unless both have a
    # source and the sources are the same, and it refuses a listed
    # project that would key its modules by the name of the composition.
    lifecycleListedProjectsKeyTheirModulesApart =
      let
        # A project read from the tree `source`, exporting the module
        # `service`, whose manifest declares `name` where it is not null.
        projectAt =
          source: name:
          {
            caisson.manifest = {
              _type = "caisson-manifest";
              outputs.exports = {
                libOverlays = { };
                pkgOverlays = { };
                modules.nixos.service = { };
              };
            }
            // (if name == null then { } else { inherit name; });
          }
          // (if source == null then { } else { outPath = source; });
        registryOf =
          args:
          builtins.attrNames
            (core.mkLib (
              {
                dependencies = { };
              }
              // args
            )).caisson-core.libManifest.modules.nixos;
        refusal =
          args:
          let
            result = builtins.tryEval (registryOf args);
          in
          !result.success;
        listing = projects: { projects = _dependencies: projects; };
        first = projectAt "/probe-first" "shared";
        second = projectAt "/probe-second" "shared";
      in
      # Two projects that declare one name, from different sources.
      refusal (listing {
        x = first;
        y = second;
      })
      # The same project listed under two names.
      &&
        registryOf (listing {
          x = first;
          y = projectAt "/probe-first" "shared";
        }) == [
          "x/service"
          "y/service"
        ]
      # Two projects that declare one name and have no source to compare.
      && refusal (listing {
        x = projectAt null "shared";
        y = projectAt null "shared";
      })
      # A listed project that declares the name of the composition.
      && refusal (listing { caisson = projectAt "/probe-first" "caisson"; } // { name = "caisson"; })
      && refusal (listing { other = first; } // { name = "shared"; })
      # A project that declares no name is keyed by the name it is
      # listed under, which another project declares, or which names
      # the composition.
      && refusal (listing {
        x = first;
        shared = projectAt "/probe-second" null;
      })
      && refusal (listing { shared = projectAt "/probe-second" null; } // { name = "shared"; })
      # Projects that declare different names, and projects that declare
      # none listed under different names, are accepted.
      &&
        registryOf (
          listing {
            x = first;
            y = projectAt "/probe-second" "other";
            z = projectAt null null;
            w = projectAt null null;
          }
          // {
            name = "reader";
          }
        ) == [
          "w/service"
          "x/service"
          "y/service"
          "z/service"
        ];

    # A project that declares no name keys its modules by the name it is
    # listed under. `mkLib` refuses such a project listed under two
    # names from the same source, whose modules would take a key for
    # each name. It accepts the project listed once, projects that
    # declare no name from different sources, and a project that
    # declares a name listed under two names from the same source.
    lifecycleUnnamedProjectListedOnce =
      let
        projectAt = source: name: {
          outPath = source;
          caisson.manifest = {
            _type = "caisson-manifest";
            outputs.exports = {
              libOverlays = { };
              pkgOverlays = { };
              modules.nixos.service = { };
            };
          }
          // (if name == null then { } else { inherit name; });
        };
        registryOf =
          projects:
          builtins.attrNames
            (core.mkLib {
              dependencies = { };
              projects = _dependencies: projects;
            }).caisson-core.libManifest.modules.nixos;
        refusal = projects: !(builtins.tryEval (registryOf projects)).success;
      in
      refusal {
        x = projectAt "/probe-first" null;
        y = projectAt "/probe-first" null;
      }
      && refusal {
        x = projectAt "/probe-first" null;
        y = projectAt "/probe-first" null;
        z = projectAt "/probe-second" "other";
      }
      && registryOf { x = projectAt "/probe-first" null; } == [ "x/service" ]
      &&
        registryOf {
          x = projectAt "/probe-first" null;
          y = projectAt "/probe-second" null;
        } == [
          "x/service"
          "y/service"
        ]
      &&
        registryOf {
          x = projectAt "/probe-first" "shared";
          y = projectAt "/probe-first" "shared";
        } == [
          "x/service"
          "y/service"
        ];

    # `defaultEcosystemSrc` is a selection from the tree's dependencies: the
    # manifest holds what it selected, by ecosystem.
    lifecycleEcosystemDeclarationsJoinTheManifest =
      let
        composed = core.mkLib {
          dependencies.pinned = "/probe-source";
          defaultEcosystemSrc = dependencies: { probe = dependencies.pinned; };
        };
      in
      composed.caisson-core.libManifest.defaultEcosystemSrc.probe == "/probe-source";

    # `defaultEcosystemSrc` is refused unless it is a function returning
    # an attribute set, an attribute set itself included.
    lifecycleDefaultEcosystemSrcMustBeASelection =
      throws (
        core.mkLib {
          dependencies = { };
          defaultEcosystemSrc = 42;
        }
      )
      && throws (
        core.mkLib {
          dependencies.pinned = "/probe-source";
          defaultEcosystemSrc = {
            probe = "/probe-source";
          };
        }
      )
      && throws (
        core.mkLib {
          dependencies = { };
          defaultEcosystemSrc = _dependencies: 42;
        }
      );

    # The lib manifest names the pinned source `defaultEcosystemSrc`
    # selects for each ecosystem, null where the selection builds the
    # value, and reading the names forces no source the selection does
    # not read.
    lifecycleDefaultEcosystemSrcNamesNameTheSelection =
      let
        manifest =
          (core.mkLib {
            dependencies = {
              first.outPath = "/probe-first";
              second.outPath = "/probe-second";
              unread = builtins.throw "the unread dependency was forced";
            };
            defaultEcosystemSrc = dependencies: {
              picked = dependencies.first;
              built.outPath = "${dependencies.second}/lib";
            };
          }).caisson-core.libManifest;
      in
      manifest.defaultEcosystemSrcNames == {
        picked = "first";
        built = null;
      }
      && manifest.defaultEcosystemSrc.picked.outPath == "/probe-first";

    # `selectedSourceName` names the source a selection returns, or
    # null for a value the selection builds.
    resolveSelectedSourceName =
      let
        dependencies = {
          first.outPath = "/probe-first";
          unread = builtins.throw "the unread dependency was forced";
        };
      in
      core.selectedSourceName {
        inherit dependencies;
        selection = dependencies: dependencies.first;
      } == "first"
      &&
        core.selectedSourceName {
          inherit dependencies;
          selection = dependencies: { outPath = "${dependencies.first}/lib"; };
        } == null;

    # `namePathOf` gives the `{ type, name }` of each manifest beneath
    # the top configuration down to the one asked about. A lib, a
    # system and the top configuration contribute no segment.
    lifecycleNamePathOfIsTheAddressBeneathTheTopConfiguration =
      let
        lib = {
          type = "lib";
        };
        top = {
          type = "structural";
          name = "top";
          ancestors = [ lib ];
        };
        system = {
          type = "system";
          name = "x86_64-linux";
          ancestors = [
            lib
            top
          ];
        };
        machine = {
          type = "nixos";
          name = "laptop";
          ancestors = [
            lib
            top
            system
          ];
        };
      in
      core.namePathOf lib == [ ]
      && core.namePathOf top == [ ]
      &&
        core.namePathOf machine == [
          {
            type = "system";
            name = "x86_64-linux";
          }
          {
            type = "nixos";
            name = "laptop";
          }
        ];

    lifecycleInjectedMkLibIsTheSameMkLib =
      let
        outer = core.mkLib { dependencies = { }; };
        inner = outer.caisson-core.mkLib {
          libOverlayImports = everyRegisteredLibOverlay;
          dependencies.lib-stub = ./fixtures/lib-stub;
          defaultEcosystemSrc = dependencies: { probe-lib = dependencies.lib-stub; };
          libOverlays = lib: {
            lib-from-source = lib.caisson-core.mkLibOverlay ./fixtures/lib-from-source;
          };
        };
      in
      inner.stubIncrement 1 == 2;

    lifecycleImportApplyThreadsStaticArgs =
      let
        applied = core.importApply ({ n }: { config.value = n; }) { n = 7; };
      in
      applied.config.value == 7;

    # A wrapper with `_file` and one entry in `imports` keeps its other
    # attributes through `importApply` and `mkModule`, which apply to
    # the entry in `imports` alone.
    lifecycleWrapperKeepsItsAttributes =
      let
        composed = core.mkLib {
          dependencies = { };
        };
        wrapper = inner: {
          _file = "probe.nix";
          key = "probe";
          imports = [ inner ];
          options.kept = "options";
          config.kept = "config";
        };
        applied = core.importApply (wrapper ({ n }: { config.value = n; })) { n = 7; };
        closed = composed.caisson-core.mkModule "nixos" (
          wrapper (closure: {
            names = builtins.attrNames closure;
          })
        );
        others = module: builtins.removeAttrs module [ "imports" ];
      in
      others applied == others (wrapper null)
      && (builtins.head applied.imports).config.value == 7
      && others closed == others (wrapper null)
      &&
        (builtins.head closed.imports).names == [
          "closure-lib"
          "mkModule"
        ];

    # A module file that holds a wrapper gets the closure applied to the
    # entry in its `imports`, as the same wrapper given directly does.
    # The module that `mkModule` returns for the path imports the
    # wrapper, which keeps its `_file`.
    mkModuleAppliesTheClosureInsideAWrapperFile =
      let
        composed = core.mkLib {
          dependencies = { };
        };
        module = composed.caisson-core.mkModule "nixos" ./fixtures/wrapped-module;
        wrapper = builtins.head module.imports;
        inner = builtins.head wrapper.imports;
      in
      module.key == toString ./fixtures/wrapped-module
      && wrapper._file == ./fixtures/wrapped-module/default.nix
      && (inner { config = { }; }).config.marker == true;

    lifecycleProjectsRegisterAsUnits =
      let
        dep = {
          libOverlays.greeter = {
            imports = [ ];
            overlay = _final: _prev: {
              greet = name: "hello, ${name}";
            };
          };
          modules.nixos.service = {
            config.origin = "dep";
          };
        };
        composed = mkLibAll {
          dependencies = { };
          projects = _dependencies: {
            inherit dep;
          };
        };
      in
      composed.greet "world" == "hello, world"
      && composed.caisson-core.libManifest.modules.nixos."dep/service".config.origin == "dep"
      && builtins.attrNames composed.caisson-core.libManifest.projects == [ "dep" ]
      # The manifest dictionaries carry the registered union, so the
      # export side sees project entries like hand-registered entries.
      &&
        builtins.attrNames composed.caisson-core.libManifest.libOverlays == coreNames
        ++ [
          "dep/greeter"
        ]
      && composed.caisson-core.libManifest.modules.nixos."dep/service".config.origin == "dep";

    # A project that is built with caisson carries a manifest in its
    # library, at `lib.caisson-core.evalManifest`. What the project
    # exports is in that manifest, as `outputs.exports`.
    #
    # The project below is shaped like such a flake. Its manifest
    # exports the module `from-manifest` and the lib overlay `marker`.
    # Its flake outputs hold a different module, `from-flake-output`,
    # and no lib overlay. The composition must take what the manifest
    # exports and ignore the flake outputs.
    lifecycleProjectIsReadFromItsManifest =
      let
        dep = {
          lib.caisson-core.evalManifest = {
            _type = "caisson-manifest";
            outputs.exports = {
              libOverlays.marker = {
                imports = [ ];
                overlay = _final: _prev: {
                  fromTheManifest = true;
                };
              };
              pkgOverlays = { };
              modules.nixos.from-manifest = {
                config.origin = "manifest";
              };
            };
          };
          modules.nixos.from-flake-output = {
            config.origin = "flake output";
          };
        };
        composed = core.mkLib {
          dependencies = { };
          projects = _dependencies: {
            inherit dep;
          };
        };
        registry = composed.caisson-core.libManifest.modules.nixos;
      in
      builtins.attrNames registry == [ "dep/from-manifest" ]
      && registry."dep/from-manifest".config.origin == "manifest"
      && composed.caisson-core.libManifest.libOverlays ? "dep/marker";

    # A project whose manifest holds no exports is read from its
    # attributes, as a project with no manifest is. The manifest of a
    # library alone is such a manifest: it is the record of a
    # composition, and no configuration has been evaluated on it.
    lifecycleProjectWithoutExportsIsReadFromItsAttributes =
      let
        dep = {
          lib.caisson-core.libManifest = {
            _type = "caisson-manifest";
          };
          modules.nixos.service = {
            config.origin = "attribute";
          };
        };
        composed = core.mkLib {
          dependencies = { };
          projects = _dependencies: {
            inherit dep;
          };
        };
      in
      composed.caisson-core.libManifest.modules.nixos."dep/service".config.origin == "attribute";

    lifecycleProjectOverlaysObeySelection =
      let
        dep = {
          libOverlays.marker = {
            imports = [ ];
            overlay = _final: _prev: {
              fromDep = true;
            };
          };
        };
        composed = core.mkLib {
          dependencies = { };
          projects = _dependencies: {
            inherit dep;
          };
          libOverlays = lib: {
            local = lib.caisson-core.mkLibOverlay (
              { ... }: { overlay = _final: _prev: { fromLocal = true; }; }
            );
          };
          # Per-item choice over the combined dictionary: prefixed
          # project names beside local short names.
          libOverlayImports = lib: [ lib.caisson-core.libManifest.libOverlays.local ];
        };
      in
      composed.fromLocal
      && !(composed ? fromDep)
      # Selection controls application only; the unselected project
      # overlay stays registered in the manifest dictionary.
      &&
        builtins.attrNames composed.caisson-core.libManifest.libOverlays == coreNames
        ++ [
          "dep/marker"
          "local"
        ];

    lifecycleLocalModulesBeatProjectModules =
      let
        dep = {
          modules.nixos.service = {
            config.origin = "project";
          };
        };
        composed = core.mkLib {
          dependencies = { };
          projects = _dependencies: {
            inherit dep;
          };
          modules = composedLib: {
            nixos."dep/service" = composedLib.caisson-core.mkModule "nixos" (
              { ... }: { config.origin = "local"; }
            );
          };
        };
      in
      composed.caisson-core.libManifest.modules.nixos."dep/service".config.origin == "local"
      && composed.caisson-core.libManifest.modules.nixos."dep/service".config.origin == "local";

    # Every registered lib overlay records where it came from: null for a
    # local registration, the project's name for a contributed entry, and
    # `caisson-core` for the entries caisson-core publishes itself. The
    # filter on `project == null` is the local view an export selector
    # keeps.
    lifecycleLibOverlaysRecordTheirProject =
      let
        dep = {
          libOverlays.greeter = {
            imports = [ ];
            overlay = _final: _prev: { };
          };
        };
        registry =
          (core.mkLib {
            dependencies = { };
            projects = _dependencies: {
              inherit dep;
            };
            libOverlays = lib: {
              local = lib.caisson-core.mkLibOverlay ({ ... }: { overlay = _final: _prev: { }; });
            };
          }).caisson-core.libManifest.libOverlays;
      in
      registry."dep/greeter".project == "dep"
      && registry.local.project == null
      && registry."caisson-core/compose".project == "caisson-core"
      &&
        builtins.filter (name: registry.${name}.project == null) (builtins.attrNames registry) == [
          "local"
        ];

    # Beside the module dictionary, the project each module came from; a
    # local registration that shadows a project's entry is local.
    lifecycleModuleProjectsRecordOrigins =
      let
        dep = {
          modules.nixos = {
            service = {
              config.origin = "dep";
            };
            shadowed = {
              config.origin = "dep";
            };
          };
        };
        manifest =
          (core.mkLib {
            dependencies = { };
            projects = _dependencies: {
              inherit dep;
            };
            modules = composedLib: {
              nixos = {
                here = composedLib.caisson-core.mkModule "nixos" ({ ... }: { });
                "dep/shadowed" = composedLib.caisson-core.mkModule "nixos" ({ ... }: { });
              };
            };
          }).caisson-core.libManifest;
      in
      manifest.moduleProjects.nixos == {
        "dep/service" = "dep";
        "dep/shadowed" = null;
        here = null;
      }
      && builtins.attrNames manifest.moduleProjects.nixos == builtins.attrNames manifest.modules.nixos;

    # Beside each overlay registry, the project each entry came from,
    # read from the names: an entry that throws when it is read, local
    # or from a project, is listed with its project, and the entries
    # beside it compose.
    lifecycleOverlayProjectsRecordOrigins =
      let
        dep = {
          libOverlays = {
            default = {
              overlay = _final: _prev: { fromDep = true; };
            };
            wip = throw "work in progress";
            shadowed = throw "work in progress";
          };
          pkgOverlays.wip = throw "work in progress";
        };
        composed = core.mkLib {
          dependencies = { };
          projects = _dependencies: {
            inherit dep;
          };
          libOverlays = _lib: {
            here = throw "work in progress";
            "dep/shadowed" = throw "work in progress";
          };
          pkgOverlays = _lib: {
            here = throw "work in progress";
          };
        };
        manifest = composed.caisson-core.libManifest;
        coreProjects = builtins.filter (project: project != "caisson-core") (
          builtins.attrValues (
            builtins.removeAttrs manifest.libOverlayProjects [
              "dep/default"
              "dep/shadowed"
              "dep/wip"
              "here"
            ]
          )
        );
      in
      composed.fromDep
      && coreProjects == [ ]
      && builtins.attrNames manifest.libOverlayProjects == builtins.attrNames manifest.libOverlays
      && manifest.libOverlayProjects."dep/default" == "dep"
      && manifest.libOverlayProjects."dep/wip" == "dep"
      && manifest.libOverlayProjects."dep/shadowed" == null
      && manifest.libOverlayProjects.here == null
      && manifest.pkgOverlayProjects == {
        "dep/wip" = "dep";
        here = null;
      }
      && throws manifest.libOverlays."dep/wip"
      && throws manifest.pkgOverlays."dep/wip"
      && throws manifest.libOverlays.here;

    # `projects` is refused unless it is a function returning an
    # attribute set. `tryEval` cannot read a message; caisson's
    # nix-unit tests match it.
    lifecycleProjectsMustBeASelection =
      throws
        (core.mkLib {
          dependencies = { };
          projects = 42;
        }).caisson-core.libManifest
      &&
        throws
          (core.mkLib {
            dependencies.dep = projectTree;
            projects = {
              dep = projectTree;
            };
          }).caisson-core.libManifest
      &&
        throws
          (core.mkLib {
            dependencies = { };
            projects = _dependencies: 42;
          }).caisson-core.libManifest;

    # `projects` receives the dependencies `mkLib` was given, as
    # `defaultEcosystemSrc` does, and selects from them.
    #
    # A flake pin reader hands over a flake input as the flake itself,
    # its outputs beside `pin`, so the dependency carries the manifest
    # in `lib` and is the project.
    lifecycleProjectsSelectAFlakeDependency =
      let
        composed = core.mkLib {
          dependencies.dep = projectFlake;
          projects = dependencies: { inherit (dependencies) dep; };
        };
      in
      composed.fromTheProject
      && composed.caisson-core.libManifest.modules.nixos."dep/service".config.origin == "project";

    # A pin tool hands over a source tree, `{ outPath; pin; }`, which
    # carries no manifest. Importing it gives the value of the
    # default.nix at its root, the project's top configuration, which carries
    # the manifest.
    lifecycleProjectsImportASourceTreeDependency =
      let
        composed = core.mkLib {
          dependencies.dep = projectTree;
          projects = dependencies: { dep = import dependencies.dep; };
        };
      in
      composed.fromTheProject
      && composed.caisson-core.libManifest.modules.nixos."dep/service".config.origin == "project";

    # The source tree, selected without importing it, carries no
    # manifest and none of the registries. It is refused, as is an empty
    # attribute set. A project that holds only `pkgOverlays` is read.
    lifecycleProjectsSourceTreeAloneIsRefused =
      let
        libManifestOf =
          project:
          (core.mkLib {
            dependencies.dep = projectTree;
            projects = _dependencies: { dep = project; };
          }).caisson-core.libManifest;
      in
      throws (libManifestOf projectTree).libOverlays
      && throws (libManifestOf { }).libOverlays
      && !((libManifestOf { pkgOverlays = { }; }).libOverlays ? "dep/default");

    # caisson-core composes itself: the entries that make the
    # top-level value are those mkLib composes into a consumer, so
    # a composition assembled with `compose` directly takes them as
    # keyed entries.
    lifecycleCoreEntriesComposeDirectly =
      let
        r = compose { entries = builtins.attrValues (core.coreEntries { dependencies = { }; }); };
      in
      builtins.isFunction r.lib.caisson-core.mkLibOverlay
      && builtins.isFunction r.lib.caisson-core.mkLib
      && r.meta.order == coreNames
      && builtins.attrNames r.lib.caisson-core == builtins.attrNames core;

    # caisson-core's function sets merge over what an earlier overlay
    # put under their names: an attribute that a keyed entry applied
    # before them adds to each set stays beside the functions
    # caisson-core ships.
    lifecycleCoreFunctionSetsKeepEarlierAttributes =
      let
        sets = [
          "attrsets"
          "functions"
          "lists"
          "strings"
        ];
        extra = entry "test.extra" [ ] (
          _final: prev: {
            caisson-core =
              (prev.caisson-core or { })
              // builtins.listToAttrs (
                builtins.map (name: {
                  inherit name;
                  value.extra = "kept";
                }) sets
              );
          }
        );
        r = compose {
          entries = [ extra ] ++ builtins.attrValues (core.coreEntries { dependencies = { }; });
        };
        cc = r.lib.caisson-core;
      in
      builtins.all (name: (cc.${name}.extra or null) == "kept") sets
      && cc.attrsets ? genAttrs
      && cc.functions ? setFunctionArgs
      && cc.lists ? last
      && cc.strings ? hasInfix;

    # `mkExtendedLib` composes lib overlay entries over the empty seed
    # and returns the library. It applies an entry after the entries
    # it imports, and a keyed entry that two imports share once. It
    # refuses a name, since the composition has no registry.
    lifecycleMkExtendedLibComposesEntries =
      let
        counted = entry "test.counted" [ ] (
          _final: prev: {
            count = (prev.count or 0) + 1;
            order = (prev.order or [ ]) ++ [ "counted" ];
          }
        );
        left = entry "test.left" [ counted ] (_final: prev: { order = prev.order ++ [ "left" ]; });
        right = entry "test.right" [ counted ] (
          final: prev: {
            order = prev.order ++ [ "right" ];
            sees = final.count;
          }
        );
        lib = core.mkExtendedLib [
          left
          right
          {
            imports = [ ];
            overlay = _final: prev: { order = prev.order ++ [ "keyless" ]; };
          }
        ];
      in
      lib.count == 1
      && lib.sees == 1
      && lib.order == [
        "counted"
        "left"
        "right"
        "keyless"
      ]
      && !(lib ? caisson-core)
      && throws (core.mkExtendedLib [ "test.left" ]);

    # A dependency whose pin names the directory holding its pin files (as
    # a reader given a directory records it): the record states the
    # pin files relative to the root when the directory lies in the
    # root's tree, and keeps `pin.dir` otherwise.
    lifecycleRecordRelativizesPinFiles =
      let
        read.dependencies.local = {
          outPath = ./fixtures/pins-plain-dir;
          pin = {
            system = "flake";
            dir = ./fixtures/lib-stub;
            files = {
              refs = "flake.nix";
              revisions = "flake.lock";
            };
          };
        };
        inside = core.mkLib {
          inherit (read) dependencies;
          root = {
            outPath = ./fixtures;
            dirty = false;
          };
        };
        outside = core.mkLib {
          inherit (read) dependencies;
          root = {
            outPath = ./fixtures/other-lib-stub;
            dirty = false;
          };
        };
        # A root fetched from a working tree: its out path is the copy,
        # and `path` the directory the copy was made from, which holds
        # the pin directory.
        inWorkingTree = core.mkLib {
          inherit (read) dependencies;
          root = {
            outPath = ./fixtures/other-lib-stub;
            path = ./fixtures;
            dirty = false;
          };
        };
        # A pin directory inside the root's `path` is stated relative
        # to the root without reading its `outPath`, as for a top
        # configuration in a flake, whose root's `outPath` is
        # `self.outPath`.
        atPathOnly = core.mkLib {
          inherit (read) dependencies;
          root = {
            outPath = throw "root outPath read";
            path = ./fixtures;
            dirty = false;
          };
        };
        noRoot = core.mkLib { inherit (read) dependencies; };
        pinOf = lib: lib.caisson-core.libManifest.dependencies.local.pin;
      in
      (pinOf inside).files == {
        refs = "lib-stub/flake.nix";
        revisions = "lib-stub/flake.lock";
      }
      && !((pinOf inside) ? dir)
      && pinOf inWorkingTree == pinOf inside
      && pinOf atPathOnly == pinOf inside
      && (pinOf outside).dir == ./fixtures/lib-stub
      && (pinOf outside).files.refs == "flake.nix"
      && (pinOf noRoot).dir == ./fixtures/lib-stub;

    # At a flake top the root's out path is `self.outPath`, which the
    # flake's outputs cannot read while they are being computed; the
    # record reads it only for a directory reader's source, so resolving
    # a flake input from the manifest leaves it unread.
    lifecycleRecordLeavesTheRootUnread =
      (core.mkLib {
        dependencies.probe = {
          outPath = ./fixtures/pins-plain-dir;
          pin.system = "flake";
        };
        root = {
          outPath = throw "root read";
          dirty = false;
        };
      }).caisson-core.libManifest.dependencies.probe.outPath == ./fixtures/pins-plain-dir;

    # `upgrades` is recorded on each dependency under `upgrade`: the
    # updater, its arguments (`{ }` where the entry leaves `args` out)
    # and the position of the entry. A dependency `upgrades` does not
    # name carries the native default with no position, and a
    # dependency without a `pin`, a bare path or an attribute set with
    # no `pin`, is kept as it is, with no updater.
    lifecycleUpgradesRecordedOnDependencies =
      let
        tree = {
          outPath = ./fixtures/pins-plain-dir;
          pin.system = "flake";
        };
        handWired = {
          outPath = ./fixtures/pins-plain-dir;
        };
        composed = core.mkLib {
          dependencies = {
            caisson = tree;
            colmena = tree;
            nixpkgs = tree;
            bare = ./fixtures/lib-stub;
            inherit handWired;
          };
          upgrades = {
            caisson.updater = "release";
            colmena = {
              updater = "tag";
              args = {
                pattern = "^v[0-9]+$";
                upperBound = 2;
                ratio = 0.5;
                prerelease = false;
              };
            };
          };
        };
        recorded = composed.caisson-core.libManifest.dependencies;
        here = builtins.unsafeGetAttrPos "upgrades" { upgrades = null; };
      in
      recorded.caisson.upgrade.updater == "release"
      && recorded.caisson.upgrade.args == { }
      && recorded.caisson.upgrade.position.file == here.file
      && recorded.caisson.upgrade.position.line < here.line
      && recorded.caisson.upgrade.position.project == null
      &&
        builtins.attrNames recorded.caisson.upgrade.position == [
          "file"
          "line"
          "project"
        ]
      && recorded.colmena.upgrade.updater == "tag"
      &&
        recorded.colmena.upgrade.args == {
          pattern = "^v[0-9]+$";
          upperBound = 2;
          ratio = 0.5;
          prerelease = false;
        }
      && recorded.colmena.upgrade.position.file == here.file
      && recorded.colmena.upgrade.position.line > recorded.caisson.upgrade.position.line
      &&
        recorded.nixpkgs.upgrade == {
          updater = "native";
          args = { };
          position = null;
        }
      && recorded.nixpkgs.pin.system == "flake"
      && recorded.nixpkgs.outPath == ./fixtures/pins-plain-dir
      && recorded.bare == ./fixtures/lib-stub
      && recorded.handWired == handWired;

    # The position of an entry in the Nix store is written relative to
    # the source it lies in, with the project of the root where the
    # root holds the file, and an entry with no position (built by a
    # function) takes the position of the `upgrades` attribute.
    lifecycleUpgradesPositionInSourceAndFallback =
      let
        source = builtins.path {
          path = ./fixtures/upgrades-in-source;
          name = "source";
        };
        tree = {
          outPath = ./fixtures/pins-plain-dir;
          pin.system = "flake";
        };
        args = builtins.import "${source}/default.nix" { dependencies.probe = tree; };
        fromStore = core.mkLib args;
        named = core.mkLib (
          args
          // {
            name = "probe-top";
            # The source is a store path, which a root holds as its
            # `outPath`; a root's `path` is a path value or null.
            root = {
              outPath = source;
              path = null;
              dirty = false;
            };
          }
        );
        computed = core.mkLib {
          dependencies.probe = tree;
          upgrades = builtins.listToAttrs [
            {
              name = "probe";
              value.updater = "tag";
            }
          ];
        };
        computedPosition = computed.caisson-core.libManifest.dependencies.probe.upgrade.position;
        here = builtins.unsafeGetAttrPos "upgrades" { upgrades = null; };
      in
      fromStore.caisson-core.libManifest.dependencies.probe.upgrade.position == {
        project = null;
        file = "default.nix";
        line = 9;
      }
      &&
        named.caisson-core.libManifest.dependencies.probe.upgrade.position == {
          project = "probe-top";
          file = "default.nix";
          line = 9;
        }
      && computedPosition.file == here.file
      && computedPosition.line < here.line;

    # A dependency declared as a `follows` that `upgrades` does not name
    # carries the `native` default updater, as every other dependency
    # with a `pin` does.
    lifecycleUpgradeOfFollowsIsNative =
      let
        tree = {
          outPath = ./fixtures/pins-plain-dir;
          pin.system = "flake";
        };
        manifest =
          (core.mkLib {
            dependencies = {
              probe = tree;
              following = tree // {
                pin = tree.pin // {
                  follows = [ "probe" ];
                };
              };
            };
          }).caisson-core.libManifest;
      in
      manifest.dependencies.following.upgrade == {
        updater = "native";
        args = { };
        position = null;
      };

    # An `upgrades` entry for a dependency declared as a `follows` is
    # refused where a field of its `upgrade` is read. `pin.follows` is
    # read there alone, so a library whose `pin.follows` cannot be read
    # yet, as a flake reader's cannot while the outputs of a flake are
    # computed, is built, the names of the `upgrade` are read, and the
    # entries for other dependencies are recorded.
    lifecycleUpgradeOfFollowsIsRefusedWhereRead =
      let
        tree = {
          outPath = ./fixtures/pins-plain-dir;
          pin.system = "flake";
        };
        libWith =
          follows:
          core.mkLib {
            dependencies = {
              probe = tree;
              following = tree // {
                pin = tree.pin // {
                  inherit follows;
                };
              };
            };
            upgrades = {
              probe.updater = "tag";
              following.updater = "tag";
            };
          };
        unread = (libWith (throw "pin.follows read")).caisson-core.libManifest;
        followed = (libWith [ "probe" ]).caisson-core.libManifest;
      in
      unread.dependencies.probe.upgrade.updater == "tag"
      && builtins.attrNames unread.dependencies.following.upgrade == [
        "args"
        "position"
        "updater"
      ]
      && throws followed.dependencies.following.upgrade
      && (libWith null).caisson-core.libManifest.dependencies.following.upgrade.updater == "tag";

    # `projectOfFile` names the project whose source holds a file: the
    # root by its `path` and the name of the manifest, a listed project
    # by the name its manifest declares or the name it is listed under,
    # at any depth, and a dependency by its name. The longest directory
    # decides, a listed project comes before a dependency of the same
    # source, and the `outPath` of a root with a `path` is not read.
    lifecycleProjectOfFile =
      let
        projectOf = core.projectOfFile {
          name = "top";
          root = {
            path = "/top";
            outPath = throw "root read";
          };
          projects = {
            listed = {
              _type = "caisson-manifest";
              name = "declared";
              root = {
                path = null;
                outPath = "/store/declared";
              };
              projects.unnamed.outPath = "/store/declared/unnamed";
            };
            plain.outPath = "/store/plain";
          };
          dependencies = {
            nixpkgs.outPath = "/store/nixpkgs";
            bare = "/store/bare";
            same.outPath = "/store/plain";
            inside.outPath = "/top/inside";
          };
        };
      in
      projectOf "/top/flake.nix" == "top"
      && projectOf "/top" == "top"
      && projectOf "/top/inside/default.nix" == "inside"
      && projectOf "/store/declared/a.nix" == "declared"
      && projectOf "/store/declared/unnamed/b.nix" == "unnamed"
      && projectOf "/store/plain/c.nix" == "plain"
      && projectOf "/store/nixpkgs/lib/default.nix" == "nixpkgs"
      && projectOf "/store/bare/x.nix" == "bare"
      && projectOf "/topx/flake.nix" == null
      && projectOf "/elsewhere/flake.nix" == null
      && core.projectOfFile {
        name = "top";
        root = null;
      } "/top/flake.nix" == null
      && core.projectOfFile {
        root = {
          path = "/top";
          outPath = "/top";
        };
      } "/top/flake.nix" == null;

    # `namedKeys` gives the keys that name an entry: the entry of each
    # listed project, in the order of the project names, then the
    # composition's entry. For a manifest that lists no project, it
    # gives the bare name. The default selection of lib overlays reads
    # these keys, so an entry that a listed project re-exports from a
    # project it lists is not selected.
    lifecycleNamedKeys =
      let
        entry = label: {
          imports = [ ];
          overlay = _final: prev: { applied = (prev.applied or [ ]) ++ [ label ]; };
        };
        composed = core.mkLib {
          dependencies = { };
          name = "c";
          projects = _: {
            p.libOverlays = {
              default = entry "p/default";
              "u/default" = entry "p/u/default";
            };
          };
        };
      in
      core.namedKeys {
        projects = {
          q = { };
          p = { };
        };
      } "default" == [
        "p/default"
        "q/default"
        "default"
      ]
      && core.namedKeys { } "core" == [ "core" ]
      && composed.caisson-core.namedKeys composed.caisson-core.libManifest "default" == [
        "p/default"
        "default"
      ]
      && composed.applied == [ "p/default" ];

    # The refusals of `upgrades`, each surfacing as soon as the library
    # is used: not an attribute set, an entry naming no dependency, an
    # entry for a dependency without a `pin` (a bare path, or an
    # attribute set with no `pin`), an entry that is not an attribute
    # set, names no updater, has another field, or names the updater by
    # anything but a non-empty string without a store path, and
    # arguments that are not an attribute set of data. `tryEval` cannot
    # read a message; tests/messages.sh matches them.
    lifecycleUpgradesRefusals =
      let
        tree = {
          outPath = ./fixtures/pins-plain-dir;
          pin.system = "flake";
        };
        dependencies = {
          probe = tree;
          other = tree;
          bare = ./fixtures/lib-stub;
          handWired.outPath = ./fixtures/pins-plain-dir;
        };
        refused = upgrades: throws (core.mkLib { inherit dependencies upgrades; }).caisson-core.libManifest;
        withStorePath = "${./fixtures/lib-stub}";
        withArgs = args: {
          probe = {
            updater = "tag";
            inherit args;
          };
        };
      in
      refused [ ]
      && refused { missing.updater = "tag"; }
      && refused { bare.updater = "tag"; }
      && refused { handWired.updater = "tag"; }
      && refused { probe = "tag"; }
      && refused { probe = { }; }
      && refused { probe.args.pattern = "x"; }
      && refused {
        probe = {
          updater = "tag";
          arg.pattern = "x";
        };
      }
      && refused { probe.updater = ""; }
      && refused { probe.updater = 1; }
      && refused { probe.updater = withStorePath; }
      && refused (withArgs "pattern")
      && refused (withArgs {
        type = "derivation";
        outPath = "/x";
      })
      && refused (withArgs {
        run = _: "code";
      })
      && refused (withArgs {
        program = ./fixtures/lib-stub;
      })
      && refused (withArgs {
        program = withStorePath;
      })
      && refused (withArgs {
        list = [ "a" ];
      })
      && refused (withArgs {
        nested.pattern = "x";
      })
      && refused (withArgs {
        missing = null;
      })
      && !(refused null)
      && !(refused { })
      && !(refused (withArgs { }));

    # Resolution reads the dependencies: a dependency named exactly as
    # the ecosystem supplies the source when nothing is declared.
    lifecycleSourceLibraryFromDependencies =
      (mkLibAll {
        dependencies.probe-lib = ./fixtures/lib-stub;
        libOverlays = lib: {
          lib-from-source = lib.caisson-core.mkLibOverlay ./fixtures/lib-from-source;
        };
      }).stubIncrement
        1 == 2;

  };

  failures = builtins.filter (n: results.${n} != true) (builtins.attrNames results);

in
{
  inherit results failures;
  ok = failures == [ ];
  summary =
    if failures == [ ] then
      "ok: ${toString (builtins.length (builtins.attrNames results))} tests passed"
    else
      throw "caisson-core tests failed: ${builtins.concatStringsSep ", " failures}";
}
