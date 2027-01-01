# SPDX-License-Identifier: MIT
#
# The top configuration of a project read from its source tree: a value
# carrying the project's manifest under `caisson.manifest`, which
# exports the lib overlay `default` and the module `service`.
{
  caisson.manifest = {
    _type = "caisson-manifest";
    outputs.exports = {
      libOverlays.default = {
        imports = [ ];
        overlay = _final: _prev: {
          fromTheProject = true;
        };
      };
      pkgOverlays = { };
      modules.nixos.service = {
        config.origin = "project";
      };
    };
  };
}
