{ config, inputs, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.weixin ];

  flake.modules.homeManager.weixin =
    { pkgs, ... }:
    let
      weixinSkill = pkgs.runCommand "skill-weixin-runtime" { } ''
        cp -r ${inputs.weixin-runtime}/skills/weixin-runtime $out
        chmod -R u+w $out
        substituteInPlace "$out/SKILL.md" \
          --replace-quiet '{{SUBFOLDER}}' ""
      '';
    in
    {
      shelken.dev.ai.mcpServers.weixin = {
        url = "https://weixin.int.ooooo.space/mcp";
        bearerTokenEnvVar = "WEIXIN_MCP_TOKEN";
        description = "查询微信本地历史记录、未读、联系人、群成员、朋友圈、公众号与附件，并通过桌面 API 操作微信客户端";
      };

      shelken.dev.ai.skills = [
        {
          source = weixinSkill;
          name = "weixin-runtime";
          upstream = "${inputs.weixin-runtime}/skills/weixin-runtime";
        }
      ];
    };
}
