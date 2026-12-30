# SPDX-License-Identifier: MIT
#
# The directory readers: registrations derived from the layout the
# conventions fix, so a tree that keeps the layout names only the
# directory.
#
#   mkModules ./modules        reads <dir>/<key>/<name> into the
#                              registrations by registry key that mkLib
#                              takes as `modules` and as `configs`; the
#                              leaf is `caisson-core.mkModule` of the
#                              library, given the registry key, applied
#                              to the directory of the entry. The key
#                              is the class under `modules` and the
#                              integration under `configs`.
#   mkLibOverlays ./lib-overlays
#                              reads <dir>/<name> into the registrations
#                              mkLib takes as `libOverlays`; the leaf is
#                              `caisson-core.mkLibOverlay` of the
#                              library, applied to the directory of the
#                              entry.
#   mkPkgOverlays ./pkg-overlays
#                              reads <dir>/<name> into the registrations
#                              mkLib takes as `pkgOverlays`; the leaf is
#                              `caisson-core.mkPkgOverlay` of the
#                              library, applied to the directory of the
#                              entry.
#   mkEvalDataDirs ./eval-data-dirs
#                              reads <dir>/<kind>/<name> into the
#                              kind-keyed registrations mkLib takes as
#                              `evalDataDirs`; the leaf is
#                              `caisson-core.mkEvalDataDir` of the
#                              library, applied to the directory of the
#                              entry.
#   mkSourceDirs ./source-dirs reads <dir>/<kind>/<name> into the
#                              kind-keyed registrations mkLib takes as
#                              `sourceDirs`; the leaf is
#                              `caisson-core.mkSourceDir` of the
#                              library, applied to the directory of the
#                              entry.
#   mkPackages ./packages      reads <dir>/<attr.path>/package.nix into
#                              the package entries mkLib takes as
#                              `packages`, in the order of the
#                              directory names. The directory name is
#                              the attribute path written in Nix
#                              syntax, so a segment that holds a dot is
#                              quoted (`nodePackages."foo.js"`). Each
#                              entry holds the attribute path as a
#                              list, `caisson-core.mkPackage` of the
#                              library applied to the package.nix, the
#                              file, and the `name` the manifest of the
#                              library records, or null.
#   mkShardedPackages ./packages
#                              reads <dir>/<shard>/<attr.path>/package.nix,
#                              sharded as nixpkgs' by-name is, into the
#                              same entries. The shard is not checked:
#                              a package under the wrong shard is read
#                              under its directory name all the same.
#   defaultDirs ./.            gives, for the path of a root, the mkLib
#                              arguments `modules`, `configs`,
#                              `libOverlays`, `pkgOverlays`,
#                              `evalDataDirs`, `sourceDirs` and
#                              `packages`, each the reader above
#                              applied to the directory of that name
#                              under the path (`modules`, `configs`,
#                              `lib-overlays`, `pkg-overlays`,
#                              `eval-data-dirs`, `source-dirs`,
#                              `packages`); `packages` is `mkPackages`.
#                              It is a `conventions` for mkLib, which
#                              calls it with the `path` of its `root`.
#
# The entry constructors of the two directory registries:
#
#   mkEvalDataDir ./dir        the path itself, for data the Nix tree
#                              reads (a flake.lock a pin reader reads,
#                              a key file a configuration reads).
#   mkSourceDir ./dir          the path itself, for data packages
#                              build from (the source of a package).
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
# A reader belongs to the library it is read from and uses the
# constructors of that library. The registry functions
# of mkLib each receive a library, so a call site takes the reader
# from it: `modules = lib: lib.caisson-core.mkModules ./modules;`. A
# composition that registers another `caisson-core/readers` entry gets
# that entry's readers at every such call site. An entry is a
# directory holding a default.nix, a symlink to such a directory
# included. A symlink is read as what it points to. Any other entry of
# a directory being read, such as a file, a symlink to a file or a
# symlink that points to nothing, is listed under its name and throws
# when its value is read, with a message that names it and says what
# the directory may hold, so a stray file cannot silently vanish from
# a registry. Listing the directory does not
# throw: what reads no stray entry evaluates, and what reads every
# entry fails. The first level of a modules directory is the class,
# whatever its name. A stray entry at that level is listed as a class
# that holds one entry, under the same name, which throws when it is
# read, so listing the classes and their entries does not throw
# either. The directories of `mkEvalDataDirs` and `mkSourceDirs`
# have the same two levels, with a kind in place of a class: caisson-core
# keeps no list of kinds, and an entry is any directory, or a symlink to
# one, whatever it holds. A stray entry at either level is listed and
# throws when it is read, as in a modules directory. The packages
# readers differ: an entry is a directory named after an attribute
# path, a file beside the entries is not listed, and a directory
# without a package.nix fails where its package is called
# (packages.nix). A tree with another layout registers by hand.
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
  # error that reading it raises. A `dir` that does not exist has none,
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
  # is raised when the entry is read.
  strayEntry = _name: error: error;

  # The entries of `dir`, name -> path: every subdirectory holding a
  # default.nix; a subdirectory without a default.nix throws when its
  # value is read.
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
  # which raises the error when it is read. The classes are listed
  # without reading their entries, as the entries of a class are, so
  # what reads no stray entry evaluates.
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

  # The entries of a directory read as `<dir>/<kind>/<name>`, each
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
        but got a ${builtins.typeOf path}.
      '';

  mkEvalDataDir = path: dataDirPath "mkEvalDataDir" "./eval-data-dirs/ssh-keys/admins" path;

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

  mkPackages =
    lib: dir:
    packages.entriesOf lib.caisson-core.mkPackage (projectOf lib) (packages.packageFilesIn dir);

  mkShardedPackages =
    lib: dir:
    packages.entriesOf lib.caisson-core.mkPackage (projectOf lib) (
      packages.shardedPackageFilesIn dir
    );

  # The mkLib arguments that the layout ties to a directory under
  # `root`, the path of a root. Each takes its reader from the library
  # mkLib hands it, as a call site written by hand does.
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
  # Each reader is bound to the lib it is read from: the entry
  # constructors it uses are those of that lib.
  overlay = final: prev: {
    caisson-core = (prev.caisson-core or { }) // {
      mkModules = mkModules final;
      mkLibOverlays = mkLibOverlays final;
      mkPkgOverlays = mkPkgOverlays final;
      mkEvalDataDirs = mkEvalDataDirs final;
      mkSourceDirs = mkSourceDirs final;
      mkPackages = mkPackages final;
      mkShardedPackages = mkShardedPackages final;
      inherit
        defaultDirs
        mkEvalDataDir
        mkSourceDir
        ;
    };
  };
}
