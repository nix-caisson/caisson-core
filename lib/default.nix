# SPDX-License-Identifier: MIT
#
# caisson-core, composed from the entries it ships.
#
# `compose` below is the primitive: keyed overlay composition with
# identity, replacement and deterministic order, over plain builtins.
# Everything else caisson-core exports is an ordinary library overlay
# under lib-overlays/<name>/default.nix, composed here over the empty
# seed into the `caisson-core` namespace. mkLib composes the same
# entries into every consumer's library, so `import caisson-core` and
# `caisson-core` inside a composed library are one definition, and
# each part is a registered entry (`caisson-core/<name>`), replaceable
# by a same-key entry like any other.
#
# An entry is an attribute set:
#
#   {
#     key ? null;      # stable identity: a string, or null for anonymous
#     imports ? [ ];   # entries this entry depends on (keyed entries only)
#     overlay;         # final: prev: { ... }
#   }
#
# Composition semantics:
#
#   - Keyed entries are collected by a depth-first, post-order walk of
#     the consumer's entry list: an entry's imports are walked before
#     the entry itself.  The first occurrence of a key fixes its
#     position; the last occurrence supplies its value (replacement).
#     An entry may carry `origin`, the file it was built from; two
#     occurrences of a key with different origins are refused, since
#     one key names one entry. An entry with no origin replaces, and
#     is replaced, as described.
#     A replacement's imports are still walked, so entries it
#     introduces join the composition, but at the walk's current end:
#     a replacement inherits the replaced entry's position, and its
#     imports guarantee reachability, not precedence.
#   - A key already on the walk's path is skipped, so cycles
#     terminate. The members of a cycle are placed in the same
#     post-order: a member is placed after the members the walk
#     reaches through its imports, so the member reached first is
#     placed last.
#   - An entry is walked once however many paths reach it, cycles
#     included. It is walked again only where a key beneath it has
#     taken another entry since, or where an import it skipped for
#     being on the path is off the path and is not the entry its key
#     holds, so that the entries beneath it supply the values again.
#   - Anonymous (keyless) entries cannot be imported.  They are
#     collected in consumer-list order and applied after the entire
#     keyed world, stacking when listed repeatedly.
#   - Application is a classic overlay fold: `prev` is everything
#     accumulated so far, and references through `final` refer to the
#     finished fixpoint.
#   - An overlay's output attribute NAMES must not depend on `final`;
#     a fixpoint whose attribute names depend on itself diverges.
#
# This file and the overlays use builtins only, on purpose.  Nothing
# here may reference a library from outside this tree.

let

  validateEntry =
    e:
    if !builtins.isAttrs e then
      builtins.throw "caisson-core: an entry must be an attribute set { key ? null, imports ? [ ], overlay }"
    else if !(e ? overlay) || !builtins.isFunction e.overlay then
      builtins.throw "caisson-core: entry.overlay must be a function (final: prev: { ... })"
    else if !builtins.isList (e.imports or [ ]) then
      builtins.throw "caisson-core: entry.imports must be a list of entries"
    else if (e.key or null) != null && !builtins.isString (e.key or null) then
      builtins.throw "caisson-core: entry.key must be a string or null"
    else
      e;

  # Whether two entries under one key are the same entry: the same
  # overlay value, the same origin, and imports under the same keys.
  # Nix compares two attribute sets as equal when each attribute holds
  # one and the same value, functions included, and `intersectAttrs`
  # and `//` keep the value of an attribute they copy. So an entry
  # reached again through another path, or rebuilt with `//` around
  # its overlay, compares as the same. Two entries that this does not
  # find the same are walked as different entries, which costs a walk
  # and changes no result.
  overlayOf = builtins.intersectAttrs { overlay = null; };
  sameEntry =
    a: b:
    overlayOf a == overlayOf b
    && (a.origin or null) == (b.origin or null)
    &&
      builtins.map (i: (validateEntry i).key or null) (a.imports or [ ])
      == builtins.map (i: (validateEntry i).key or null) (b.imports or [ ]);

  # Depth-first, post-order walk producing:
  #   winners: key -> entry (last occurrence)
  #   order:   list of keys (first-occurrence order)
  #   tail:    list of anonymous entries (consumer-list order)
  #
  # Walking an entry again sets the entries beneath it as winners
  # again, and places no key. When no key has changed its winner
  # since the entry was last walked, walking it again changes
  # nothing, and the walk skips it. `changes` counts the times a key
  # took a winner that is not the same entry as the one before it,
  # and `walkedAt` holds, by key, the count when that key's entry was
  # last walked. A key reached again with the same entry, and with
  # the count unchanged since, is skipped, so a shared import is
  # walked once however many paths reach it.
  #
  # An import skipped because its key was on the path is a cut. The
  # cut entry was not walked there, so `walkedAt` also holds, by key,
  # the cuts beneath that key's last walk: the entries skipped there
  # whose keys were above it on the path, and the entries under its own
  # key other than its entry. `cuts` collects them for the walk in
  # progress. A key reached again with the same entry is skipped when
  # each walk that walking it again would repeat is unchanged: its own
  # last walk, and the last walk of every key cut beneath it and off
  # the path, and of every key cut beneath those, have the count
  # unchanged since, and each of their cuts is on the path again or is
  # the winner of its key. Such a cut was resolved by the walk of its
  # key, so the members of a cycle are walked once too. A skipped key
  # passes the cuts it relied on being on the path to the walk above
  # it, which relies on them in turn.
  #
  # `path` holds, by key, the entries the walk is inside. `cutDiffers`
  # records whether a cut was an entry other than the entry of its key
  # on the path. While it is false and `changes` is 0, each key has held
  # one entry, so a key reached again with its entry is skipped at once.
  # The walk of imports that form cycles then costs about what the same
  # imports cost without the cycles.
  #
  # Which keys are on the path decides which imports a walk cuts, so a
  # walk repeated on another path can cut what the first walk walked.
  # The walk keeps what the first walk set instead: a key reached again
  # is never walked again for the path it is reached on. This matters
  # only when a key in a cycle is given two different entries.
  walk =
    entries:
    let
      # The cuts of `a` and of `b`, by key. A key holds each entry once.
      # The cuts of sibling walks overlap, so keeping every copy would
      # double a list at each level of a cycle that two paths cross.
      addCuts =
        a: b:
        if b == { } then
          a
        else
          a
          // builtins.mapAttrs (
            ck: bs:
            if a ? ${ck} then a.${ck} ++ builtins.filter (be: !builtins.any (sameEntry be) a.${ck}) bs else bs
          ) b;
      goEntry =
        state: path: raw:
        let
          e = validateEntry raw;
          k = e.key or null;
          onPath = k != null && path ? ${k};
          lastWalk = key: state.walkedAt.${key} or { cuts = { }; };
          # The keys whose last walks walking `e` again would repeat:
          # `k`, and every key cut beneath one of them and off the path.
          repeated = builtins.genericClosure {
            startSet = [ { key = k; } ];
            operator =
              item:
              builtins.map (ck: { key = ck; }) (
                builtins.filter (ck: !(path ? ${ck})) (builtins.attrNames (lastWalk item.key).cuts)
              );
          };
          # A repeated walk is unchanged when no key has changed its
          # winner since it, and each of its cuts is on the path or is
          # the winner of its key.
          unchangedWalk =
            item:
            state.walkedAt ? ${item.key}
            && state.walkedAt.${item.key}.changes == state.changes
            && builtins.all (
              ck:
              path ? ${ck}
              ||
                state.winners ? ${ck}
                && builtins.all (ce: sameEntry ce state.winners.${ck}) state.walkedAt.${item.key}.cuts.${ck}
            ) (builtins.attrNames state.walkedAt.${item.key}.cuts);
          # While no key has changed its winner and every cut is the
          # same entry as the entry of its key on the path, each key has
          # held one entry, and every repeated walk is unchanged: a cut
          # off the path is of a key whose walk has ended, and that key
          # holds the same entry as the cut. The walk skips a key reached
          # again with its entry without forcing the repeated walks.
          uniform = state.changes == 0 && !state.cutDiffers;
          unchanged =
            k != null
            && state.winners ? ${k}
            && sameEntry e state.winners.${k}
            && (uniform || builtins.all unchangedWalk repeated);
          # The cuts on the path that the repeated walks hold, which a
          # skip relies on, for the walk above it to carry.
          cutsOnPath = builtins.foldl' addCuts { } (
            builtins.map (item: builtins.intersectAttrs path (lastWalk item.key).cuts) repeated
          );
          path' = if k == null then path else path // { ${k} = e; };
          # Whether `other`, an entry under `k`, and `e` both have an
          # origin and the origins differ.
          differentOrigin =
            other: (e.origin or null) != null && (other.origin or null) != null && e.origin != other.origin;
          # The refusal of `e` and `other` under one key.
          clash =
            other:
            builtins.throw ''
              caisson-core: two different entries are composed under the key `${k}`,
              from `${other.origin}` and from `${e.origin}`. One key
              names one entry: give one of them another name, or register the entry
              you mean under that key.
            '';
          walkImport =
            s: rawImport:
            let
              i = validateEntry rawImport;
            in
            if (i.key or null) == null then
              builtins.throw "caisson-core: a keyless entry cannot be imported; imports address stable identities, so give the entry a key"
            else
              goEntry s path' i;
          afterImports = builtins.foldl' walkImport (state // { cuts = { }; }) (e.imports or [ ]);
          # A cut of `k` itself with `e` is repeated by any walk of `e`;
          # a cut of `k` with another entry is kept.
          ownCuts =
            if k == null || !(afterImports.cuts ? ${k}) then
              afterImports.cuts
            else
              let
                others = builtins.filter (ce: !sameEntry ce e) afterImports.cuts.${k};
              in
              if others == [ ] then
                builtins.removeAttrs afterImports.cuts [ k ]
              else
                afterImports.cuts // { ${k} = others; };
        in
        if onPath && differentOrigin path.${k} then
          clash path.${k}
        else if onPath then
          state
          // {
            cuts = addCuts state.cuts { ${k} = [ e ]; };
            cutDiffers = state.cutDiffers || !sameEntry e path.${k};
          }
        else if unchanged then
          state // { cuts = addCuts state.cuts cutsOnPath; }
        else if k == null then
          afterImports
          // {
            tail = afterImports.tail ++ [ e ];
            cuts = addCuts state.cuts ownCuts;
          }
        else if afterImports.winners ? ${k} && differentOrigin afterImports.winners.${k} then
          clash afterImports.winners.${k}
        else
          let
            placed = builtins.hasAttr k afterImports.winners;
            changes =
              if placed && !(sameEntry e afterImports.winners.${k}) then
                afterImports.changes + 1
              else
                afterImports.changes;
          in
          afterImports
          // {
            winners = afterImports.winners // {
              ${k} = e;
            };
            order = if placed then afterImports.order else afterImports.order ++ [ k ];
            inherit changes;
            cuts = addCuts state.cuts ownCuts;
            walkedAt = afterImports.walkedAt // {
              ${k} = {
                inherit changes;
                cuts = ownCuts;
              };
            };
          };
    in
    builtins.removeAttrs
      (builtins.foldl' (s: e: goEntry s { } e) {
        winners = { };
        order = [ ];
        tail = [ ];
        changes = 0;
        cuts = { };
        cutDiffers = false;
        walkedAt = { };
      } entries)
      [
        "changes"
        "cuts"
        "cutDiffers"
        "walkedAt"
      ];

  # The overlay fold, keeping each layer beside the lib: `layers` holds,
  # per entry in application order, the entry, the attrset its overlay
  # returned (`result`) and the accumulation it received (`prev`).
  # Each is the value the fold used, so code that uses `layers` gets what
  # the lib was built from, and nothing is evaluated twice. Every overlay receives the finished
  # lib as `final` and the accumulation so far as `prev`, exactly as a
  # fixpoint of `extends` would give it.
  applyEntries =
    entryList:
    let
      folded =
        builtins.foldl'
          (
            acc: e:
            let
              result = e.overlay lib acc.prev;
            in
            {
              prev = acc.prev // result;
              layers = acc.layers ++ [
                {
                  entry = e;
                  inherit result;
                  inherit (acc) prev;
                }
              ];
            }
          )
          {
            prev = { };
            layers = [ ];
          }
          entryList;
      lib = folded.prev;
    in
    {
      inherit lib;
      inherit (folded) layers;
    };

  /**
    Composes overlay entries by key into a library. `compose` is the
    primitive that `mkLib` and every composition in caisson are built
    on. [Composing `lib`](../deep-dives/how-lib-is-composed.md)
    describes how it orders and replaces entries.

    An entry is `{ key ? null; imports ? [ ]; overlay; }`, with an
    optional `origin`, the file it was built from. The keyed entries are
    collected by a depth-first walk in which an entry's imports come
    before the entry. The first occurrence of a key fixes its position,
    and the last occurrence supplies its value. Two occurrences of a key
    whose origins are both set and differ are refused. An entry with no
    origin replaces an earlier occurrence of its key, and a later
    occurrence replaces it. A key already on
    the walk's path is skipped, so import cycles end. An entry without a
    key cannot be imported. The entries without a key are applied after
    every keyed entry, in list order. Each overlay receives the finished
    library as `final` and what the entries before it built as `prev`.

    The result has `lib`, the composed library; `layers`, the entry
    that each step applied, with what its overlay returned (`result`) and
    what it received (`prev`); and `meta`, with the keyed entries by key
    (`winners`), their order (`order`), and the number of entries without
    a key (`tailLength`). `appendKeyless more` is the composition of
    `entries ++ more`, where every entry of `more` has no key and imports
    nothing, and it refuses any other entry. It reuses the walk of
    `entries` and only applies the overlays again.

    # Inputs

    Takes an attribute set with this attribute:

    `entries` ([AttrSet]; _required_)

    : The entries to compose.

    # Type

    ```
    compose :: { entries :: [AttrSet]; } -> {
      lib :: AttrSet;
      layers :: [AttrSet];
      meta :: AttrSet;
      appendKeyless :: [AttrSet] -> AttrSet;
    }
    ```

    # Examples

    ```nix
    (lib.caisson.compose {
      entries = [
        {
          key = "greeting";
          overlay = final: prev: { greeting = "hello"; };
        }
        {
          overlay = final: prev: { loud = final.greeting + "!"; };
        }
      ];
    }).lib
    => {
      greeting = "hello";
      loud = "hello!";
    }
    ```
  */
  compose =
    { entries }:
    let
      walked =
        if builtins.isList entries then
          walk entries
        else
          builtins.throw "caisson-core: compose takes `entries`, a list of entries { key ? null, imports ? [ ], overlay }, but got a ${builtins.typeOf entries}";
      keyedEntries = builtins.map (k: walked.winners.${k}) walked.order;
      composition =
        tail:
        let
          applied = applyEntries (keyedEntries ++ tail);
        in
        {
          inherit (applied) lib layers;
          meta = {
            inherit (walked) winners order;
            tailLength = builtins.length tail;
          };
        };
      appendable =
        raw:
        let
          e = validateEntry raw;
        in
        if (e.key or null) != null || (e.imports or [ ]) != [ ] then
          builtins.throw "caisson-core: compose's appendKeyless takes entries with no key that import nothing"
        else
          e;
    in
    composition walked.tail
    // {
      appendKeyless = more: composition (walked.tail ++ builtins.map appendable more);
    };

  # The overlays caisson-core is made of. `coreEntries` returns them
  # as an attribute set keyed `caisson-core/<name>`. A composition
  # takes its entries from that set with `builtins.attrValues`, so they
  # compose in the alphabetical order of their names, not in the order
  # of this list.
  names = [
    "compose"
    "resolve"
    "lifecycle"
    "readers"
    "lists"
    "attrsets"
    "strings"
    "functions"
  ];

  # Each overlay file takes the closure
  # `{ dependencies, defaultEcosystemSrc, compose, coreEntries, ... }` and
  # returns `{ imports ? [ ], overlay }`, the shape mkLibOverlay
  # produces; the closure is applied here by hand, since mkLibOverlay
  # is itself one of the things being composed.
  /**
    The caisson-core entries for a composition that calls
    [`lib.caisson.compose`](lib-caisson.md#lib.caisson.compose)
    directly, in place of `mkLib`.

    `coreEntries` returns the entries by key, `caisson-core/<name>`,
    bound to its arguments. Each entry records the file it was built
    from as its `origin`. `mkLib` composes the same entries into every
    library it builds.

    # Inputs

    Takes an attribute set with these attributes:

    `dependencies` (AttrSet; default `{ }`)

    : The composition's dependencies.

    `defaultEcosystemSrc` (AttrSet; default `{ }`)

    : The default source for each ecosystem key.

    # Type

    ```
    coreEntries :: {
      dependencies? :: AttrSet;
      defaultEcosystemSrc? :: AttrSet;
    } -> AttrsOf AttrSet
    ```

    # Examples

    ```nix
    (lib.caisson.compose {
      entries = builtins.attrValues (lib.caisson.coreEntries { });
    }).lib.caisson-core
    ```
  */
  coreEntries =
    {
      dependencies ? { },
      defaultEcosystemSrc ? { },
    }:
    builtins.listToAttrs (
      builtins.map (
        name:
        let
          key = "caisson-core/${name}";
          file = ../lib-overlays + "/${name}";
          applied = builtins.import file {
            inherit
              compose
              dependencies
              coreEntries
              defaultEcosystemSrc
              ;
          };
        in
        {
          name = key;
          value = {
            inherit key;
            imports = applied.imports or [ ];
            overlay = applied.overlay;
            origin = builtins.toString file;
          };
        }
      ) names
    );

in
(compose { entries = builtins.attrValues (coreEntries { }); }).lib.caisson-core
