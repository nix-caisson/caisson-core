# SPDX-License-Identifier: MIT
#
# Package entries, which the packages readers make of a packages
# directory. An entry is one package of the project, with its
# attribute path as a list, the function `callPackage` calls, the
# `package.nix` it was read from, and the project that registers it.
# An entry holds nothing about scopes or package sets: an integration
# that builds package sets places the entries.
#
# The readers list the directories at a fixed depth and build the
# path of the package.nix in each, so a directory without one fails
# where its package is called. A file at that depth is not a package
# and is not listed. A directory that does not exist holds no
# packages.
#
# It uses builtins only.
let

  /**
    The segments of an attribute path written as a directory name, as
    a list of strings. Segments are separated by dots. A segment that
    holds a dot is written in double quotes, and a backslash in a
    quoted segment escapes the byte after it. An unquoted segment
    takes any other byte but a double quote as it is. An empty path,
    an empty unquoted segment, or an unterminated quote is refused,
    naming `what`.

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
      # being parsed, whether it is quoted, whether the byte before was a
      # backslash in quotes, and whether the segment is complete (its
      # closing quote parsed).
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

  # The names of the directories in `dir`, a symlink to one included;
  # none where `dir` does not exist.
  directoriesIn =
    dir:
    if !builtins.pathExists dir then
      [ ]
    else
      let
        entries = builtins.readDir dir;
      in
      builtins.filter (name: entries.${name} == "directory" || entries.${name} == "symlink") (
        builtins.attrNames entries
      );

  # `dir/<name>/package.nix` for each directory `name` in `dir`, by name.
  packageFilesIn =
    dir:
    builtins.listToAttrs (
      builtins.map (name: {
        inherit name;
        value = dir + "/${name}/package.nix";
      }) (directoriesIn dir)
    );

  # `packageFilesIn` of each shard of `dir`, joined.
  shardedPackageFilesIn =
    dir:
    builtins.foldl' (files: shard: files // packageFilesIn (dir + "/${shard}")) { } (
      directoriesIn dir
    );

  /**
    The package entries of a set of package files, one per attribute, in
    the order of the keys. Each key is the attribute path of a package
    as its directory name writes it (`attrPathOf`), and each value is its
    `package.nix`. An entry holds the attribute path as a list, the
    function `callPackage` calls, which `mkPackage` makes of the file,
    the file, and the project that registers it. An entry holds no
    scope, lookup, or package set: the code that places packages in a
    package set takes the entries as they are.

    # Inputs

    `mkPackage`

    : The package constructor of the library the packages belong to,
      which applies the closure to a package file.

    `project`

    : The name of the project that registers the packages, or null.

    `files`

    : An attribute set from attribute path to `package.nix`.

    # Type

    ```
    entriesOf ::
      (Path -> AttrSet -> Any) ->
      String | Null ->
      AttrSet ->
      [
        {
          _type :: String,
          attrPath :: [ String ],
          package :: AttrSet -> Any,
          file :: Path,
          project :: String | Null,
        }
      ]
    ```

    # Examples

    ```nix
    entriesOf lib.caisson-core.mkPackage "topside" {
      "kdePackages.qtTopside" = ./packages/kdePackages.qtTopside/package.nix;
    }
    => [
      {
        _type = "caisson-package";
        attrPath = [ "kdePackages" "qtTopside" ];
        package = <the function package.nix returns>;
        file = ./packages/kdePackages.qtTopside/package.nix;
        project = "topside";
      }
    ]
    ```
  */
  entriesOf =
    mkPackage: project: files:
    builtins.map (key: {
      _type = "caisson-package";
      attrPath = attrPathOf "the directory of a package" key;
      package = mkPackage files.${key};
      file = files.${key};
      inherit project;
    }) (builtins.attrNames files);

in
{
  inherit
    attrPathOf
    entriesOf
    packageFilesIn
    shardedPackageFilesIn
    ;
}
