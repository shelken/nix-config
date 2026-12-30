{ inputs, ... }:
{
  flake.modules.homeManager.ai = {
    shelken.dev.tools.ast-grep = { };
    shelken.dev.ai.skills = [ "${inputs.ast-grep-skill}/ast-grep/skills/ast-grep" ];
  };
}
