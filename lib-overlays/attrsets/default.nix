# SPDX-License-Identifier: MIT
#
# `caisson-core.attrsets`: the attribute set functions that code
# written on caisson-core needs and `builtins` lacks. Each behaves as
# the function of the same name in the library of nixpkgs does; this
# file imports nothing.
{ ... }:
let

  /**
    The attribute set with an attribute for each name in a list, whose
    value is a function applied to the name, as `lib.attrsets.genAttrs`
    of nixpkgs gives it.

    # Inputs

    `names`

    : The names.

    `f`

    : The function that gives the value for a name.

    # Type

    ```
    genAttrs :: [String] -> (String -> a) -> AttrsOf a
    ```

    # Examples

    ```nix
    genAttrs [ "a" "b" ] (name: "x-" + name)
    => {
      a = "x-a";
      b = "x-b";
    }
    ```
  */
  genAttrs =
    names: f:
    builtins.listToAttrs (
      builtins.map (name: {
        inherit name;
        value = f name;
      }) names
    );

  /**
    The attributes of a set for which a predicate of the name and the
    value holds, as `lib.attrsets.filterAttrs` of nixpkgs gives them.
    The predicate is called for every name. The values it keeps stay as
    lazy as they were.

    # Inputs

    `predicate`

    : The predicate, called with the name and the value.

    `set`

    : The attribute set.

    # Type

    ```
    filterAttrs :: (String -> a -> Bool) -> AttrsOf a -> AttrsOf a
    ```

    # Examples

    ```nix
    filterAttrs (name: value: value > 1) {
      a = 1;
      b = 2;
    }
    => { b = 2; }
    ```
  */
  filterAttrs =
    predicate: set:
    builtins.removeAttrs set (
      builtins.filter (name: !predicate name set.${name}) (builtins.attrNames set)
    );

in
{
  overlay = _final: prev: {
    caisson-core = (prev.caisson-core or { }) // {
      attrsets = ((prev.caisson-core or { }).attrsets or { }) // {
        inherit filterAttrs genAttrs;
      };
    };
  };
}
