# SPDX-License-Identifier: MIT
#
# Package entries: what mkLib makes of its `packages` registry. An
# entry is one package of the project, with its attribute path as a
# list, the `package.nix` it is called from, and the project that
# registers it. An entry holds nothing about scopes or package sets:
# an integration that builds package sets places the entries.
#
# It uses builtins only, and mkLib imports it by path.
let

  /**
    The segments of an attribute path written in Nix syntax, as a list
    of strings. Segments are separated by dots. A segment that holds a
    dot, or any other byte an identifier may not hold, is written in
    double quotes, and a backslash in a quoted segment escapes the byte
    after it. An empty path, an empty unquoted segment, or an
    unterminated quote is refused, naming `what`.

    # Inputs

    `what`

    : What the path is, for the message.

    `string`

    : The attribute path, such as `kdePackages.qtTopside`.

    # Type

    ```
    attrPathOf :: String -> String -> [ String ]
    ```

    # Examples

    ```nix
    attrPathOf "the key" ''nodePackages."foo.js"''
    => [ "nodePackages" "foo.js" ]
    ```
  */
  attrPathOf =
    what: string:
    let
      length = builtins.stringLength string;
      refuse =
        reason:
        builtins.throw ''
          caisson-core: ${what} is `${string}`, which is not an attribute path: ${reason}.
          An attribute path is written as in Nix: segments separated by dots, and a
          segment that holds a dot in double quotes, as in `nodePackages."foo.js"`.
        '';
      # The state after each byte: the segments so far, the segment
      # being read, whether it is quoted, whether the byte before was a
      # backslash in quotes, and whether the segment is complete (its
      # closing quote read).
      step =
        state: i:
        let
          c = builtins.substring i 1 string;
        in
        if state.escaped then
          state
          // {
            current = state.current + c;
            escaped = false;
          }
        else if state.quoted then
          if c == "\\" then
            state // { escaped = true; }
          else if c == "\"" then
            state
            // {
              quoted = false;
              closed = true;
            }
          else
            state // { current = state.current + c; }
        else if c == "." then
          if state.current == "" && !state.closed then
            refuse "it has an empty segment"
          else
            state
            // {
              segments = state.segments ++ [ state.current ];
              current = "";
              closed = false;
            }
        else if state.closed then
          refuse "a quoted segment is followed by `${c}` and not by a dot"
        else if c == "\"" then
          if state.current == "" then
            state // { quoted = true; }
          else
            refuse "a quote opens inside the segment `${state.current}`"
        else
          state // { current = state.current + c; };
      final = builtins.foldl' step {
        segments = [ ];
        current = "";
        quoted = false;
        escaped = false;
        closed = false;
      } (builtins.genList (i: i) length);
    in
    if length == 0 then
      refuse "it is empty"
    else if final.quoted then
      refuse "a quote is not closed"
    else if final.current == "" && !final.closed then
      refuse "it has an empty segment"
    else
      final.segments ++ [ final.current ];

  /**
    One package entry: the package's `package.nix` (a path, or the
    function itself), its attribute path as a list, the file it was
    read from, and the project that registers it. An entry holds no
    scope, lookup or package set; whatever places packages reads it.

    # Inputs

    `attrPath`

    : The attribute path of the package, a non-empty list of strings,
      such as `[ "kdePackages" "qtTopside" ]`.

    `package`

    : The `package.nix` of the package, as `callPackage` takes it: a
      path, or the function.

    `project`

    : The name of the project that registers the package, or null.

    # Type

    ```
    mkPackage ::
      {
        attrPath :: [ String ],
        package :: Path | (AttrSet -> Any),
        project :: String | Null,
      } ->
      {
        _type :: String,
        attrPath :: [ String ],
        package :: Path | (AttrSet -> Any),
        file :: Path | String | Null,
        project :: String | Null,
      }
    ```

    # Examples

    ```nix
    mkPackage {
      attrPath = [ "topside" ];
      package = ./packages/topside/package.nix;
      project = "topside";
    }
    => {
      _type = "caisson-package";
      attrPath = [ "topside" ];
      package = ./packages/topside/package.nix;
      file = ./packages/topside/package.nix;
      project = "topside";
    }
    ```
  */
  mkPackage =
    {
      attrPath,
      package,
      project,
    }:
    if !builtins.isList attrPath || attrPath == [ ] || !builtins.all builtins.isString attrPath then
      builtins.throw ''
        caisson-core.mkPackage expects `attrPath` to be a non-empty list of strings, such as
        `[ "kdePackages" "qtTopside" ]`, but got ${
          if builtins.isList attrPath then
            "a list that is empty or holds a non-string"
          else
            "a ${builtins.typeOf attrPath}"
        }.
      ''
    else if !(builtins.isPath package || builtins.isString package || builtins.isFunction package) then
      builtins.throw ''
        caisson-core.mkPackage expects `package` for `${builtins.concatStringsSep "." attrPath}` to be
        the package.nix of the package, a path or a function, but got a ${builtins.typeOf package}.
      ''
    else if !(project == null || builtins.isString project) then
      builtins.throw ''
        caisson-core.mkPackage expects `project` to be the name of a project or null, but got a
        ${builtins.typeOf project}.
      ''
    else
      {
        _type = "caisson-package";
        inherit attrPath package project;
        file = if builtins.isFunction package then null else package;
      };

  /**
    The package entries of a `packages` registry, one `mkPackage` per
    attribute, in the order of the keys. Each key is the attribute
    path of a package written in Nix syntax (`attrPathOf`), and each
    value is its `package.nix`.

    # Inputs

    `project`

    : The name of the project that registers the packages, or null.

    `registry`

    : The `packages` registry: an attribute set from attribute path
      to `package.nix`.

    # Type

    ```
    mkPackages ::
      String | Null ->
      AttrSet ->
      [
        {
          _type :: String,
          attrPath :: [ String ],
          package :: Path | (AttrSet -> Any),
          file :: Path | String | Null,
          project :: String | Null,
        }
      ]
    ```

    # Examples

    ```nix
    mkPackages "topside" {
      topside = ./packages/topside/package.nix;
      "kdePackages.qtTopside" = ./packages/kdePackages.qtTopside/package.nix;
    }
    => [
      {
        attrPath = [ "kdePackages" "qtTopside" ];
        package = ./packages/kdePackages.qtTopside/package.nix;
        project = "topside";
        # …
      }
      {
        attrPath = [ "topside" ];
        package = ./packages/topside/package.nix;
        project = "topside";
        # …
      }
    ]
    ```
  */
  mkPackages =
    project: registry:
    if !builtins.isAttrs registry then
      builtins.throw ''
        caisson-core.mkPackages expects the `packages` registry to be an attribute set from
        attribute path to package.nix, such as
        `{ topside = ./packages/topside/package.nix; }`, but got a ${builtins.typeOf registry}.
      ''
    else
      builtins.map (
        key:
        mkPackage {
          attrPath = attrPathOf "the key of a package in `packages`" key;
          package = registry.${key};
          inherit project;
        }
      ) (builtins.attrNames registry);

in
{
  inherit attrPathOf mkPackage mkPackages;
}
