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
#     terminate; members of a cycle get no mutual ordering guarantee.
#   - Anonymous (keyless) entries cannot be imported.  They are
#     collected in consumer-list order and applied after the entire
#     keyed world, stacking when listed repeatedly.
#   - Application is a classic overlay fold: `prev` is everything
#     accumulated so far, and references through `final` see the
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
  # A walk that skipped an import because its key was on the path may
  # walk that import where the entry is reached off the path, so such
  # a walk is never skipped: `cuts` counts the imports skipped for
  # being on the path, and a walk that skipped one records null in
  # `walkedAt`.
  walk =
    entries:
    let
      goEntry =
        state: stack: raw:
        let
          e = validateEntry raw;
          k = e.key or null;
          onPath = k != null && builtins.elem k stack;
          unchanged =
            k != null
            && state.winners ? ${k}
            && state.walkedAt.${k} == state.changes
            && sameEntry e state.winners.${k};
          stack' = if k == null then stack else stack ++ [ k ];
          walkImport =
            s: rawImport:
            let
              i = validateEntry rawImport;
            in
            if (i.key or null) == null then
              builtins.throw "caisson-core: a keyless entry cannot be imported; imports address stable identities, so give the entry a key"
            else
              goEntry s stack' i;
          afterImports = builtins.foldl' walkImport state (e.imports or [ ]);
        in
        if onPath then
          state // { cuts = state.cuts + 1; }
        else if unchanged then
          state
        else if k == null then
          afterImports // { tail = afterImports.tail ++ [ e ]; }
        else if
          afterImports.winners ? ${k}
          && (e.origin or null) != null
          && (afterImports.winners.${k}.origin or null) != null
          && e.origin != afterImports.winners.${k}.origin
        then
          builtins.throw ''
            caisson-core: two different entries are composed under the key `${k}`,
            from `${afterImports.winners.${k}.origin}` and from `${e.origin}`. One key
            names one entry: give one of them another name, or register the entry
            you mean under that key.
          ''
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
            walkedAt = afterImports.walkedAt // {
              ${k} = if afterImports.cuts == state.cuts then changes else null;
            };
          };
    in
    builtins.removeAttrs
      (builtins.foldl' (s: e: goEntry s [ ] e) {
        winners = { };
        order = [ ];
        tail = [ ];
        changes = 0;
        cuts = 0;
        walkedAt = { };
      } entries)
      [
        "changes"
        "cuts"
        "walkedAt"
      ];

  # The overlay fold, keeping each layer beside the lib: `layers` holds,
  # per entry in application order, the entry, the attrset its overlay
  # returned (`result`) and the accumulation it received (`prev`).
  # Each is the value the fold used, so a reader of `layers` sees what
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

  # The composition of `entries`: the lib, its layers, and `meta`, the
  # keyed order the walk found. The keyed entries are applied first, in
  # walk order, and the keyless entries after them, in list order.
  #
  # `appendKeyless more` is the composition of `entries ++ more`, where
  # every entry of `more` has no key and imports nothing. Such an entry
  # adds nothing to the walk: it goes at the end of the keyless entries,
  # so it is applied after every entry of `entries`, and the keyed order
  # stays as the walk of `entries` found it. `appendKeyless` therefore
  # reuses that walk and only applies the overlays again. A caller that
  # composes the same entries with different keyless entries after them
  # walks the entries once.
  compose =
    { entries }:
    let
      walked = walk entries;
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

  # The overlays caisson-core is made of, in composition order.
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

  # The keyed entries of caisson-core, bound to a composition: the
  # dependencies of the composition and the default source per
  # ecosystem it declares. Each overlay file takes the closure
  # `{ dependencies, defaultEcosystemSrc, compose, coreEntries, ... }` and
  # returns `{ imports ? [ ], overlay }`, the shape mkLibOverlay
  # produces; the closure is applied here by hand, since mkLibOverlay
  # is itself one of the things being composed.
  coreEntries =
    {
      dependencies ? { },
      # The default source per ecosystem the composition declares.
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
