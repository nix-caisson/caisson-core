# SPDX-License-Identifier: MIT
#
# `caisson-core.lists`: the list functions that code written on
# caisson-core needs and `builtins` lacks. With `attrsets`, `strings`
# and `functions` beside it, such code (a builder of configurations,
# say) can be composed in a library that holds no other library. Each
# behaves as the function of the same name in the library of nixpkgs
# does; this file imports nothing.
{ ... }:
let

  /**
    The elements of a list without repeats, each where it first occurs,
    as `lib.lists.unique` of nixpkgs gives them.

    # Inputs

    `list`

    : The list.

    # Type

    ```
    unique :: [a] -> [a]
    ```

    # Examples

    ```nix
    unique [ 1 2 1 3 2 ]
    => [ 1 2 3 ]
    ```
  */
  unique =
    list:
    builtins.foldl' (acc: element: if builtins.elem element acc then acc else acc ++ [ element ]) [ ] list;

  /**
    A function applied to the elements of two lists pairwise, as far as
    the shorter list goes, as `lib.lists.zipListsWith` of nixpkgs
    applies it.

    # Inputs

    `f`

    : The function, applied to an element of each list.

    `first`

    : The first list.

    `second`

    : The second list.

    # Type

    ```
    zipListsWith :: (a -> b -> c) -> [a] -> [b] -> [c]
    ```

    # Examples

    ```nix
    zipListsWith (a: b: a + b) [ 1 2 3 ] [ 10 20 ]
    => [ 11 22 ]
    ```
  */
  zipListsWith =
    f: first: second:
    let
      a = builtins.length first;
      b = builtins.length second;
    in
    builtins.genList (n: f (builtins.elemAt first n) (builtins.elemAt second n)) (if a < b then a else b);

  /**
    The last element of a list, as `lib.lists.last` of nixpkgs gives it.
    It refuses the empty list.

    # Inputs

    `list`

    : The list.

    # Type

    ```
    last :: [a] -> a
    ```

    # Examples

    ```nix
    last [ 1 2 3 ]
    => 3
    ```
  */
  last =
    list:
    if list == [ ] then
      builtins.throw "caisson-core.lists.last: the list is empty"
    else
      builtins.elemAt list (builtins.length list - 1);

  /**
    A list without its last element, as `lib.lists.init` of nixpkgs
    gives it. It refuses the empty list.

    # Inputs

    `list`

    : The list.

    # Type

    ```
    init :: [a] -> [a]
    ```

    # Examples

    ```nix
    init [ 1 2 3 ]
    => [ 1 2 ]
    ```
  */
  init =
    list:
    if list == [ ] then
      builtins.throw "caisson-core.lists.init: the list is empty"
    else
      builtins.genList (builtins.elemAt list) (builtins.length list - 1);

in
{
  overlay = _final: prev: {
    caisson-core = (prev.caisson-core or { }) // {
      lists = ((prev.caisson-core or { }).lists or { }) // {
        inherit
          init
          last
          unique
          zipListsWith
          ;
      };
    };
  };
}
