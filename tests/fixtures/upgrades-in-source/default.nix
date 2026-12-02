# SPDX-License-Identifier: MIT
#
# mkLib arguments with an `upgrades` entry, read from a copy of this
# directory in the Nix store, where the record writes the file of the
# entry relative to the copy.
{ dependencies }:
{
  inherit dependencies;
  upgrades.probe.updater = "tag";
}
