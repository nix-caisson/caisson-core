# SPDX-License-Identifier: MIT
{ closure-lib, mkPackage, ... }:
{
  greeting ? "hello",
}:
{
  inherit greeting;
  entries = builtins.length closure-lib.caisson-core.libManifest.packages;
  sub = mkPackage ({ ... }: { name }: name);
}
