# SPDX-License-Identifier: MIT
#
# `caisson-core.functions`: getting and setting the arguments a
# function names, which code written on caisson-core needs and
# `builtins` covers for plain functions alone. Each behaves as the
# function of the same name in the library of nixpkgs does; this file
# imports nothing.
{ ... }:
let

  /**
    The arguments that a function's pattern names, as nixpkgs'
    `lib.trivial.functionArgs` gives them: each name maps to
    whether it has a default. For a plain function it is what
    `builtins.functionArgs` gives. For a functor, an attribute set
    callable through `__functor`, it is the `__functionArgs` that
    [`lib.caisson.functions.setFunctionArgs`](lib-caisson.md#lib.caisson.functions.setFunctionArgs)
    recorded, or else the arguments of the function the functor
    returns. This is the nixpkgs library's convention, so nixpkgs'
    `lib.trivial.functionArgs` gives the same arguments for a function
    wrapped with `setFunctionArgs`.

    # Inputs

    `f`

    : The function or functor.

    # Type

    ```
    functionArgs :: (a -> b) -> AttrsOf Bool
    ```

    # Examples

    ```nix
    functionArgs (
      {
        a,
        b ? 1,
      }:
      a
    )
    => {
      a = false;
      b = true;
    }
    ```
  */
  functionArgs =
    f:
    if builtins.isAttrs f && f ? __functor then
      f.__functionArgs or (functionArgs (f.__functor f))
    else
      builtins.functionArgs f;

  /**
    A function as a functor whose arguments, as
    [`lib.caisson.functions.functionArgs`](lib-caisson.md#lib.caisson.functions.functionArgs)
    returns them, are `args`, as nixpkgs' `lib.trivial.setFunctionArgs`
    makes it.

    # Inputs

    `f`

    : The function.

    `args`

    : The arguments to record, each name mapped to whether it has a
      default.

    # Type

    ```
    setFunctionArgs :: (a -> b) -> AttrsOf Bool -> AttrSet
    ```

    # Examples

    ```nix
    functionArgs (setFunctionArgs (args: args.a) { a = false; })
    => { a = false; }
    ```
  */
  setFunctionArgs = f: args: {
    __functor = _self: f;
    __functionArgs = args;
  };

in
{
  overlay = _final: prev: {
    caisson-core = (prev.caisson-core or { }) // {
      functions = ((prev.caisson-core or { }).functions or { }) // {
        inherit functionArgs setFunctionArgs;
      };
    };
  };
}
