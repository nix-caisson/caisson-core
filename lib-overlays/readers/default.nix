# SPDX-License-Identifier: MIT
#
# The directory readers: registrations derived from the layout the
# conventions fix, so a tree that keeps the layout names only the
# directory.
#
#   mkModules ./modules        reads <dir>/<class>/<name> into the
#                              class-keyed registrations mkLib takes as
#                              `modules` and as `configs`; the leaf is
#                              `caisson-core.mkModule` of the library,
#                              given the class, applied to the
#                              directory of the entry.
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
#   defaultDirs ./.            gives, for a root, the mkLib arguments
#                              `modules`, `configs`, `libOverlays` and
#                              `pkgOverlays`, each the reader above
#                              applied to the directory of that name
#                              under the root (`modules`, `configs`,
#                              `lib-overlays`, `pkg-overlays`).
#
# A directory that does not exist registers nothing: each reader gives
# the empty set for it, so `defaultDirs` gives every argument whatever
# the root holds, and a mkLib call inherits the ones it uses.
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
# either. A tree with another layout registers by hand.
{ ... }:
let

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

  mkLibOverlays =
    lib: dir:
    builtins.mapAttrs (_name: path: lib.caisson-core.mkLibOverlay path) (entriesOf "mkLibOverlays" dir);

  mkPkgOverlays =
    lib: dir:
    builtins.mapAttrs (_name: path: lib.caisson-core.mkPkgOverlay path) (entriesOf "mkPkgOverlays" dir);

  # The mkLib arguments that the layout ties to a directory under
  # `root`. Each takes its reader from the library mkLib hands it, as a
  # call site written by hand does.
  defaultDirs = root: {
    modules = lib: lib.caisson-core.mkModules (root + "/modules");
    configs = lib: lib.caisson-core.mkModules (root + "/configs");
    libOverlays = lib: lib.caisson-core.mkLibOverlays (root + "/lib-overlays");
    pkgOverlays = lib: lib.caisson-core.mkPkgOverlays (root + "/pkg-overlays");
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
      inherit defaultDirs;
    };
  };
}
