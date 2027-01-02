# SPDX-License-Identifier: MIT
#
# A module file that holds a wrapper: `_file` and a single entry in
# `imports`, whose entry takes the closure attrset.
{
  _file = ./default.nix;
  imports = [
    (
      { closure-lib, ... }:
      { config, ... }:
      {
        config.marker = closure-lib ? caisson-core;
      }
    )
  ];
}
