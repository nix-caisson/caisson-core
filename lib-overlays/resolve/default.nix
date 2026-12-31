# SPDX-License-Identifier: MIT
#
# `caisson-core.resolve`: layered ecosystem-source resolution, the
# function in resolve.nix. `caisson-core.selectedSourceName`: the name
# of the pinned source a selection returns, from source-names.nix, or
# null where the selection returns a value it built in another way.
{ ... }:
{
  overlay = _final: prev: {
    caisson-core = (prev.caisson-core or { }) // {
      /**
        Resolves an [ecosystem source](../concepts/ecosystem-sources.md)
        from layered places, and returns null when no place gives a source.

        `resolve` tries `explicit` first, then `defaults.<name>`, then the
        dependency named exactly `name` in `dependencies`. A null
        `explicit` and a null default give no source, and the next place is
        used. `resolve` never throws: the caller decides what a null
        result means. It uses only builtins, so `mkLib` can
        resolve a source before the library it builds exists.

        # Inputs

        Takes an attribute set with these attributes:

        `name` (String; _required_)

        : The ecosystem key, such as `"nixpkgs"`.

        `explicit` (Null | a; default `null`)

        : The source that the caller passes explicitly.

        `defaults` (AttrSet; default `{ }`)

        : The default source for each ecosystem key.

        `dependencies` (AttrSet; default `{ }`)

        : The pinned dependencies, by name.

        # Type

        ```
        resolve :: {
          name :: String;
          explicit? :: Null | a;
          defaults? :: AttrSet;
          dependencies? :: AttrSet;
        } -> Null | a
        ```

        # Examples

        ```nix
        resolve {
          name = "nixpkgs";
          dependencies = { inherit nixpkgs; };
        }
        => nixpkgs
        ```
      */
      resolve = builtins.import ./resolve.nix;
      /**
        The name of the dependency that an ecosystem-source selection
        returns, or null for a selection that builds its value in another
        way, such as a directory inside a dependency.

        `selectedSourceName` applies `selection` to a copy of
        `dependencies` in which each dependency that is an attribute set
        has its name added as an attribute. It returns the name recorded
        in the result. The copy forces a dependency only where the
        selection reads it.
        [`lib.caisson.integrations.ecosystemAccountOf`](lib-caisson-integrations.md#lib.caisson.integrations.ecosystemAccountOf)
        reads a source's name this way.

        # Inputs

        Takes an attribute set with these attributes:

        `selection` (AttrSet -> a; _required_)

        : The selection, such as `dependencies: dependencies.nixpkgs`.

        `dependencies` (AttrSet; _required_)

        : The dependencies that the selection reads.

        # Type

        ```
        selectedSourceName :: {
          selection :: AttrSet -> a;
          dependencies :: AttrSet;
        } -> Null | String
        ```

        # Examples

        ```nix
        selectedSourceName {
          selection = dependencies: dependencies.nixpkgs-stable;
          inherit dependencies;
        }
        => "nixpkgs-stable"
        ```
      */
      selectedSourceName =
        let
          names = builtins.import ./source-names.nix;
        in
        { selection, dependencies }: names.nameOf (selection (names.tagged dependencies));
    };
  };
}
