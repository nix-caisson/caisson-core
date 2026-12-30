# SPDX-License-Identifier: MIT
#
# Layered ecosystem-source resolution. It can never throw or format a
# message, because a full miss is the interpretable value null, left
# to the caller to interpret. Priority: the explicit argument, then
# the client's declared defaults, then the source with exactly the
# declared name among the tree's dependencies. A null explicit
# argument and a null default give no source, and the next layer is
# used. A plain function, so mkLib can resolve a source before the
# fixpoint it is building exists.
{
  name,
  explicit ? null,
  defaults ? { },
  dependencies ? { },
}:
if explicit != null then
  explicit
else if (defaults.${name} or null) != null then
  defaults.${name}
else if builtins.hasAttr name dependencies then
  dependencies.${name}
else
  null
