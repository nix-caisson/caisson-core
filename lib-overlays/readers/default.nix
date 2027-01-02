# SPDX-License-Identifier: MIT
#
# The directory readers: registrations derived from the layout the
# conventions fix, so a tree that keeps the layout names only the
# directory. The readers (`mkModules`, `mkLibOverlays`,
# `mkPkgOverlays`, `mkEvalDataDirs`, `mkSourceDirs`, `mkPackages`, and
# `mkShardedPackages`), `defaultDirs`, the entry constructors of the
# two directory registries (`mkEvalDataDir`, `mkSourceDir`), and
# `mkRawPackages`, which makes the package entries the packages readers
# return, carry doc comments below.
#
# Neither constructor filters files. mkLib checks the kinds and the
# entries of both registries, local and contributed: each kind is an
# attribute set of entries by name, and each entry is a path or a
# string with store-path context, as the constructors return.
#
# A directory that does not exist registers nothing: each reader gives
# the empty set for it, so `defaultDirs` gives every argument whatever
# the root holds.
#
# A reader is a function of the library a registry function receives,
# and it uses the constructors of that library. The registry functions
# of mkLib each receive a library, so a call site takes the reader
# from it: `modules = lib: lib.caisson-core.mkModules ./modules;`. A
# composition that registers another `caisson-core/readers` entry gets
# that entry's readers at every such call site. An entry is a
# directory holding a default.nix, a symlink to such a directory
# included. A symlink counts as what it points to. Any other entry of
# a directory being read, such as a file, a symlink to a file or a
# symlink that points to nothing, is listed under its name and throws
# when its value is forced, with a message that names it and says what
# the directory may hold, so a stray file cannot silently vanish from
# a registry. Listing the directory does not
# throw: what forces no stray entry evaluates, and what forces every
# entry fails. The first level of a modules directory is the class,
# whatever its name. A stray entry at that level is listed as a class
# that holds one entry, under the same name, which throws when it is
# forced, so listing the classes and their entries does not throw
# either. The directories of `mkEvalDataDirs` and `mkSourceDirs`
# have the same two levels, with a kind in place of a class: caisson-core
# keeps no list of kinds, and an entry is any directory, or a symlink to
# one, whatever it holds. A stray entry at either level is listed and
# throws when it is forced, as in a modules directory. The packages
# readers differ: an entry is a directory named after an attribute
# path, a file beside the entries is not listed, and a directory
# without a package.nix fails where its package is called
# (packages.nix). A tree with another layout registers by hand, and
# its packages through `mkRawPackages`.
{ ... }:
let

  packages = builtins.import ./packages.nix;

  # What an entry of a directory being read is, for the messages.
  entryRule = "a directory that holds a default.nix, or a symlink to such a directory";

  # Whether `path` is a directory, or a symlink to one. `readDir` and
  # `readFileType` give a symlink as "symlink" whatever it points to;
  # `pathExists` of a string that ends in a slash holds only for a
  # directory, and follows symlinks to it.
  isDirectory = path: builtins.pathExists "${builtins.toString path}/";

  # What an entry of `type`, as `readDir` gives it, at `path` is, for
  # the messages; null for a directory, or a symlink to one.
  strayKind =
    type: path:
    if type == "directory" then
      null
    else if type == "regular" then
      "a file"
    else if type == "symlink" then
      if isDirectory path then null else "a symlink that does not point to a directory"
    else
      "neither a directory nor a file";

  # The subdirectories of `dir`, name -> path, a symlink to a directory
  # included; any other entry is `stray` applied to its name and the
  # error that forcing it raises. A `dir` that does not exist has none,
  # and a `dir` that is not a directory throws. `holds` says what each
  # entry is, for the message.
  subdirectoriesOf =
    what: holds: stray: dir:
    if !builtins.pathExists dir then
      { }
    else if !isDirectory dir then
      builtins.throw ''
        caisson-core: ${what} reads `${builtins.toString dir}`, which is not a directory.
        Move it away, or point ${what} at a directory.
      ''
    else
      builtins.mapAttrs (
        name: type:
        let
          path = dir + "/${name}";
          kind = strayKind type path;
        in
        if kind == null then
          path
        else
          stray name (
            builtins.throw ''
              caisson-core: ${what} reads `${builtins.toString dir}`, and its entry `${name}` is ${kind}.
              Each entry of the directory is ${holds}.
              Move `${name}` out of the directory, or register the entries by hand.
            ''
          )
      ) (builtins.readDir dir);

  # A stray entry of a directory of entries: the error itself, which
  # is raised when the entry is forced.
  strayEntry = _name: error: error;

  # The entries of `dir`, name -> path: every subdirectory holding a
  # default.nix; a subdirectory without a default.nix throws when its
  # value is forced.
  entriesOf =
    what: dir:
    builtins.mapAttrs (
      name: path:
      if builtins.pathExists (path + "/default.nix") then
        path
      else
        builtins.throw ''
          caisson-core: ${what} reads `${builtins.toString dir}`, and its entry `${name}` holds no default.nix.
          Each entry of the directory is ${entryRule}.
          Add a default.nix to `${name}`, move `${name}` out of the directory, or register the
          entries by hand.
        ''
    ) (subdirectoriesOf what entryRule strayEntry dir);

  # A stray entry of a modules directory, where each entry is a class:
  # a class that holds one entry, under the name of the stray entry,
  # which raises the error when it is forced. The classes are listed
  # without forcing their entries, as the entries of a class are, so
  # what forces no stray entry evaluates.
  strayClass = name: error: { ${name} = error; };

  mkModules =
    composedLib: dir:
    let
      mkModuleOf = composedLib.caisson-core.mkModule;
    in
    builtins.mapAttrs
      (
        class: classDir:
        if builtins.isAttrs classDir then
          classDir
        else
          builtins.mapAttrs (_name: path: mkModuleOf class path) (entriesOf "mkModules" classDir)
      )
      (
        subdirectoriesOf "mkModules"
          "the directory of a class, or a symlink to one, which holds the modules of the class, each ${entryRule}"
          strayClass
          dir
      );

  # What an entry of a directory of data directories is, for the
  # messages.
  dataDirRule = "a directory, or a symlink to a directory";

  # The entries of a directory laid out as `<dir>/<kind>/<name>`, each
  # `mkEntry` applied to the directory of the entry. A stray entry at
  # the level of the kinds is listed as a kind that holds one entry, as
  # in a modules directory.
  dataDirsOf =
    what: mkEntry: dir:
    builtins.mapAttrs
      (
        _kind: kindDir:
        if builtins.isAttrs kindDir then
          kindDir
        else
          builtins.mapAttrs (_name: mkEntry) (subdirectoriesOf what dataDirRule strayEntry kindDir)
      )
      (
        subdirectoriesOf what
          "the directory of a kind, or a symlink to one, which holds the entries of the kind, each ${dataDirRule}"
          strayClass
          dir
      );

  # A path given to a constructor of a data directory, refused when it
  # is not a path: a string may be a store path already, or name a
  # copy that a read-only evaluation never makes. `example` is a path
  # in the directory the reader of the constructor reads.
  dataDirPath =
    what: example: path:
    if builtins.isPath path then
      path
    else
      builtins.throw ''
        caisson-core.${what} expects a path, such as `${example}`,
        but got ${if builtins.isInt path then "an" else "a"} ${builtins.typeOf path}.
      '';

  /**
    The `evalDataDirs` registry entry for a directory that
    evaluation reads, such as a `flake.nix` and `flake.lock` that a pin
    reader reads, or a key file that a NixOS configuration reads.

    `mkEvalDataDir` returns the path itself, a part of the tree it is
    in. It does not copy the path to the store.
    `nix flake check --no-build` evaluates in read-only mode, where a
    copy to the store is computed and never made. A read through such a
    copy fails there with "path '…' is not valid". A read through the
    path itself succeeds. The constructor filters no files, and it
    refuses a value that is not a path. Nothing in the registry is for
    secrets: an entry is in the store whenever the tree that contains
    it is.

    # Inputs

    `path`

    : The directory.

    # Type

    ```
    mkEvalDataDir :: Path -> Path
    ```

    # Examples

    A configuration refers to a registry entry by kind and name:

    ```nix
    caisson.children.flake-parts.checks =
      lib.caisson.flake-parts.mkConfiguration {
        dependencies =
          lib.caisson.pins.flake-compat
            lib.caisson.evalDataDirs.flake-pins.dev-dependencies;
      };
    ```
  */
  mkEvalDataDir = path: dataDirPath "mkEvalDataDir" "./eval-data-dirs/ssh-keys/admins" path;

  /**
    The `sourceDirs` registry entry for a directory of files
    meant to end up in the store, such as the source of a package, a
    wallpaper, or a web root.

    `mkSourceDir` returns the path itself. A derivation that
    interpolates it, or takes it as `src`, copies that directory alone
    to the store, so the derivation does not depend on the whole tree
    the directory is in. The path is a valid `root` for
    `lib.fileset.toSource`, which narrows it further. The constructor
    filters no files, and it refuses a value that is not a path.
    Nothing in the registry is for secrets: an entry is copied into
    the store when a derivation uses it.

    # Inputs

    `path`

    : The directory.

    # Type

    ```
    mkSourceDir :: Path -> Path
    ```

    # Examples

    A repository whose crate is its root directory registers it by hand:

    ```nix
    sourceDirs = lib: { rust-crates.app = lib.caisson.mkSourceDir ./.; };
    ```
  */
  mkSourceDir = path: dataDirPath "mkSourceDir" "./source-dirs/crates/app" path;

  mkEvalDataDirs = lib: dir: dataDirsOf "mkEvalDataDirs" lib.caisson-core.mkEvalDataDir dir;

  mkSourceDirs = lib: dir: dataDirsOf "mkSourceDirs" lib.caisson-core.mkSourceDir dir;

  mkLibOverlays =
    lib: dir:
    builtins.mapAttrs (_name: path: lib.caisson-core.mkLibOverlay path) (entriesOf "mkLibOverlays" dir);

  mkPkgOverlays =
    lib: dir:
    builtins.mapAttrs (_name: path: lib.caisson-core.mkPkgOverlay path) (entriesOf "mkPkgOverlays" dir);

  # The name of the project of a library, as its manifest records it;
  # null for a library without one.
  projectOf =
    lib:
    let
      manifest = lib.caisson-core.libManifest or null;
    in
    if builtins.isAttrs manifest then manifest.name or null else null;

  mkRawPackages = lib: functions: packages.entriesOf (projectOf lib) functions;

  # The package functions of a set of package files: `mkPackage` of the
  # library applied to each file.
  functionsOf = lib: files: builtins.mapAttrs (_key: file: lib.caisson-core.mkPackage file) files;

  mkPackages =
    lib: dir: lib.caisson-core.mkRawPackages (functionsOf lib (packages.packageFilesIn dir));

  mkShardedPackages =
    lib: dir: lib.caisson-core.mkRawPackages (functionsOf lib (packages.shardedPackageFilesIn dir));

  /**
    The `mkLib` arguments that the layout assigns a directory under a
    path: `modules`, `configs`, `libOverlays`, `pkgOverlays`,
    `evalDataDirs`, `sourceDirs`, and `packages`. Each is a function of
    a library that applies that library's reader to the directory of
    that name under the path (`modules`, `configs`, `lib-overlays`,
    `pkg-overlays`, `eval-data-dirs`, `source-dirs`, and `packages`).
    The reader of `packages` is
    [`mkPackages`](lib-caisson.md#lib.caisson.mkPackages).

    `defaultDirs` is a `conventions` for `mkLib`, which calls it with its
    `root`'s `path`.
    [`lib.caisson.conventions`](lib-caisson.md#lib.caisson.conventions)
    gives the same functions plus `pkgSets`. By default,
    `lib.caisson.mkLib` takes `lib.caisson.conventions` when the call
    leaves `conventions` out and gives a root whose `path` is not null.

    # Inputs

    `root`

    : The path that contains the directories.

    # Type

    ```
    defaultDirs :: Path -> {
      modules :: Lib -> AttrsOf (AttrsOf Module);
      configs :: Lib -> AttrsOf (AttrsOf Module);
      libOverlays :: Lib -> AttrsOf LibOverlay;
      pkgOverlays :: Lib -> AttrsOf PkgOverlay;
      evalDataDirs :: Lib -> AttrsOf (AttrsOf Path);
      sourceDirs :: Lib -> AttrsOf (AttrsOf Path);
      packages :: Lib -> [Package];
    }
    ```

    # Examples

    ```nix
    (lib.caisson.defaultDirs ./.).modules lib
    => lib.caisson.mkModules ./modules
    ```
  */
  defaultDirs = root: {
    modules = lib: lib.caisson-core.mkModules (root + "/modules");
    configs = lib: lib.caisson-core.mkModules (root + "/configs");
    libOverlays = lib: lib.caisson-core.mkLibOverlays (root + "/lib-overlays");
    pkgOverlays = lib: lib.caisson-core.mkPkgOverlays (root + "/pkg-overlays");
    evalDataDirs = lib: lib.caisson-core.mkEvalDataDirs (root + "/eval-data-dirs");
    sourceDirs = lib: lib.caisson-core.mkSourceDirs (root + "/source-dirs");
    packages = lib: lib.caisson-core.mkPackages (root + "/packages");
  };

in
{
  # Each reader is bound to the lib that holds it: the entry
  # constructors it uses are those of that lib.
  overlay = final: prev: {
    caisson-core = (prev.caisson-core or { }) // {
      /**
        Builds the registry that `mkLib` takes as `modules` or as
        `configs` from a directory of modules or configurations, such
        as `modules/` or `configs/`. A project with the layout that
        [Repository layout](../layout.md) describes passes one reader
        for each directory.

        `mkModules` registers each `<dir>/<key>/<name>/default.nix`. The first
        directory level is the registry key, whatever its name. In
        `modules` the key is the class, and in `configs` it is the
        integration. caisson keeps no list of classes: the integration
        that evaluates a class declares it. Each entry
        directory is registered under its directory name, through
        [`lib.caisson.mkModule`](lib-caisson.md#lib.caisson.mkModule),
        taken from the library that holds the reader. `mkModule` receives the
        first-level directory name as the registry key.

        A reader is a function of a library, and it builds the
        registrations with the entry constructors of that library.
        Each registry function passed to `mkLib` receives a library, so a
        call takes the reader from it and passes the directory. The
        readers, [`lib.caisson.mkEvalDataDir`](lib-caisson.md#lib.caisson.mkEvalDataDir),
        and [`lib.caisson.mkSourceDir`](lib-caisson.md#lib.caisson.mkSourceDir)
        are the registered `caisson-core/readers` entry. A composition
        that registers another entry under that name reads its
        directories with that entry.

        An entry is a directory that holds a `default.nix`, or a symlink
        to such a directory. A symlink counts as what it points to. Any
        other entry in a directory being read is listed under its name,
        and forcing it throws an error. Such an entry may be a
        `README.md`, a directory without a `default.nix`, a symlink to a
        file, or a symlink that points to nothing. The error names the
        entry and says what the directory may contain. A stray entry at the
        first level is listed as a class with one entry under the
        same name. Listing the directory does not throw, so an output
        that forces no such entry builds. The `registries` check forces
        every registry entry and lists each entry that throws, so by
        default `nix flake check` fails while a directory contains such an
        entry. A stray file cannot silently vanish from a registry.

        A directory that does not exist registers nothing, and the reader
        gives the empty set. In a flake, a directory that git does not
        track is not in the flake source, so it registers nothing too. A
        path that exists and is not a directory is refused. A project
        with another layout writes the registration by hand.

        # Inputs

        `dir`

        : The directory to read.

        # Type

        ```
        mkModules :: Path -> AttrsOf (AttrsOf Module)
        ```

        # Examples

        ```nix
        modules = lib: lib.caisson.mkModules ./modules;
        configs = lib: lib.caisson.mkModules ./configs;
        ```
      */
      mkModules = mkModules final;
      /**
        Builds the registry that `mkLib` takes as `libOverlays` from a
        directory of library overlays, `<dir>/<name>/default.nix`. Each entry
        directory is built with
        [`lib.caisson.mkLibOverlay`](lib-caisson.md#lib.caisson.mkLibOverlay),
        taken from the library that holds the reader. Entries, stray entries,
        and a missing directory are handled as
        [`lib.caisson.mkModules`](lib-caisson.md#lib.caisson.mkModules)
        handles them.

        # Inputs

        `dir`

        : The directory to read.

        # Type

        ```
        mkLibOverlays :: Path -> AttrsOf LibOverlay
        ```

        # Examples

        ```nix
        libOverlays = lib: lib.caisson.mkLibOverlays ./lib-overlays;
        ```
      */
      mkLibOverlays = mkLibOverlays final;
      /**
        Builds the registry that `mkLib` takes as `pkgOverlays` from a
        directory of package overlays, `<dir>/<name>/default.nix`. Each entry
        directory is built with
        [`lib.caisson.mkPkgOverlay`](lib-caisson.md#lib.caisson.mkPkgOverlay),
        taken from the library that holds the reader. Entries, stray entries,
        and a missing directory are handled as
        [`lib.caisson.mkModules`](lib-caisson.md#lib.caisson.mkModules)
        handles them.

        # Inputs

        `dir`

        : The directory to read.

        # Type

        ```
        mkPkgOverlays :: Path -> AttrsOf PkgOverlay
        ```

        # Examples

        ```nix
        pkgOverlays = lib: lib.caisson.mkPkgOverlays ./pkg-overlays;
        ```
      */
      mkPkgOverlays = mkPkgOverlays final;
      /**
        Builds the registry that `mkLib` takes as `evalDataDirs` from a
        directory of evaluation data directories, `<dir>/<kind>/<name>/`.
        The first directory level is the kind, whatever
        its name, and caisson keeps no list of kinds. Each entry directory
        is built with
        [`lib.caisson.mkEvalDataDir`](lib-caisson.md#lib.caisson.mkEvalDataDir),
        taken from the library that holds the reader.

        An entry is any directory, or a symlink to a directory, whatever
        it contains. Any other entry is listed under its name and throws
        when it is forced. A stray entry at the first level is listed as a
        kind with one entry under the same name. A missing directory registers
        nothing, as for
        [`lib.caisson.mkModules`](lib-caisson.md#lib.caisson.mkModules).

        # Inputs

        `dir`

        : The directory to read.

        # Type

        ```
        mkEvalDataDirs :: Path -> AttrsOf (AttrsOf Path)
        ```

        # Examples

        ```nix
        evalDataDirs = lib: lib.caisson.mkEvalDataDirs ./eval-data-dirs;
        ```
      */
      mkEvalDataDirs = mkEvalDataDirs final;
      /**
        Builds the registry that `mkLib` takes as `sourceDirs` from a
        directory of source directories, `<dir>/<kind>/<name>/`. The first
        directory level is the kind, whatever its name, and caisson keeps
        no list of kinds. Each entry directory is built with
        [`lib.caisson.mkSourceDir`](lib-caisson.md#lib.caisson.mkSourceDir),
        taken from the library that holds the reader. Entries, stray entries,
        and a missing directory are handled as
        [`lib.caisson.mkEvalDataDirs`](lib-caisson.md#lib.caisson.mkEvalDataDirs)
        handles them.

        # Inputs

        `dir`

        : The directory to read.

        # Type

        ```
        mkSourceDirs :: Path -> AttrsOf (AttrsOf Path)
        ```

        # Examples

        ```nix
        sourceDirs = lib: lib.caisson.mkSourceDirs ./source-dirs;
        ```
      */
      mkSourceDirs = mkSourceDirs final;
      /**
        Builds the list of package entries that `mkLib` takes as
        `packages` from a directory of packages,
        `<dir>/<attr.path>/package.nix`.

        Each directory name is the attribute path of its package,
        relative to the project. Segments are separated by dots, and a
        segment that contains a dot is written in double quotes, as in
        `nodePackages."foo.js"`. An unquoted segment takes any other
        byte but a double quote as it is, as in `1password`. The reader
        gives each directory name the function
        [`lib.caisson.mkPackage`](lib-caisson.md#lib.caisson.mkPackage)
        makes of its `package.nix`, and passes that set to
        [`lib.caisson.mkRawPackages`](lib-caisson.md#lib.caisson.mkRawPackages),
        both taken from the library that holds the reader. The entries
        are the ones `mkRawPackages` makes, in the order of the
        directory names.

        The reader lists the directories at one fixed depth and builds
        the path of the `package.nix` in each. It does not check that
        the file exists, so a directory without a `package.nix` fails
        where its package is called. A file beside the directories is
        not listed. A directory that does not exist gives the empty
        list. A project with another layout passes its package
        functions to `mkRawPackages`.

        # Inputs

        `dir`

        : The directory to read.

        # Type

        ```
        mkPackages :: Path -> [Package]
        ```

        # Examples

        ```nix
        packages = lib: lib.caisson.mkPackages ./packages;
        ```
      */
      mkPackages = mkPackages final;
      /**
        Builds the same package entries as
        [`lib.caisson.mkPackages`](lib-caisson.md#lib.caisson.mkPackages)
        from a directory sharded as nixpkgs' `pkgs/by-name` is,
        `<dir>/<shard>/<attr.path>/package.nix`.

        By convention, the shard is the first two characters of the
        last segment of the attribute path, lowercased, as in
        `qt/kdePackages.qtTopside`. The reader does not check the shard:
        a package under another shard gets the attribute path of its
        directory name all the same. Entries, a file at either level,
        and a missing directory are handled as `mkPackages` handles
        them.

        # Inputs

        `dir`

        : The directory to read.

        # Type

        ```
        mkShardedPackages :: Path -> [Package]
        ```

        # Examples

        ```nix
        packages = lib: lib.caisson.mkShardedPackages ./packages;
        ```
      */
      mkShardedPackages = mkShardedPackages final;
      /**
        Builds the list of package entries that `mkLib` takes as
        `packages` from an attribute set of package functions. The
        packages readers
        [`lib.caisson.mkPackages`](lib-caisson.md#lib.caisson.mkPackages)
        and
        [`lib.caisson.mkShardedPackages`](lib-caisson.md#lib.caisson.mkShardedPackages)
        build such a set from a directory and pass it here.

        Each key is the attribute path of a package, relative to the
        project, as a directory name of `packages/` writes it, as in
        `kdePackages.qtTopside` or `nodePackages."foo.js"`. Each value
        is the function that `callPackage` calls, such as
        `{ stdenv }: stdenv.mkDerivation { … }`. A package file that
        takes the closure becomes that function through
        [`lib.caisson.mkPackage`](lib-caisson.md#lib.caisson.mkPackage).
        An entry holds the attribute path as a list, the function, and
        the name of the project that the library's manifest records,
        or null. The entries come in the order of the keys. A value
        that is not a function is refused, naming its key, where its
        package is called.

        # Inputs

        `functions`

        : An attribute set from attribute path to package function.

        # Type

        ```
        mkRawPackages :: AttrsOf (AttrSet -> Any) -> [Package]
        ```

        # Examples

        ```nix
        packages =
          lib:
          lib.caisson.mkRawPackages {
            "kdePackages.qtFoo" = lib.caisson.mkPackage ./nix/qt-foo.nix;
          };
        ```
      */
      mkRawPackages = mkRawPackages final;
      inherit
        defaultDirs
        mkEvalDataDir
        mkSourceDir
        ;
    };
  };
}
