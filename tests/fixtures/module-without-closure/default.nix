# SPDX-License-Identifier: MIT
#
# A module written without the closure layer: its first argument
# requires `config` and `lib`, which the closure attrset does not hold.
{ config, lib, ... }:
{
  config.origin = lib.mkDefault config.origin;
}
