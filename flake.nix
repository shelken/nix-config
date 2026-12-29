{
  description = "My flake configuration";

  nixConfig.experimental-features = [
    "nix-command"
    "flakes"
  ];

  outputs =
    inputs@{ self, ... }:
    let
      inherit (inputs.nixpkgs) lib;
      myvars = import ./vars { inherit lib; };
      secretVars = import (inputs.secrets + "/vars");
      mylib = import ./lib {
        inherit lib myvars;
        inherit (inputs) secrets;
      };

      specialArgs = {
        inherit
          inputs
          self
          mylib
          myvars
          secretVars
          ;
      };
      args = {
        inherit
          inputs
          lib
          mylib
          myvars
          specialArgs
          ;
      };
      hosts = import ./hosts;

      darwinHosts = lib.filterAttrs (_: v: v.type == "darwin") hosts;
      nixosHosts = lib.filterAttrs (_: v: v.type == "nixos") hosts;
    in
    inputs.flake-parts.lib.mkFlake
      {
        inherit inputs;
        specialArgs = {
          inherit
            mylib
            myvars
            secretVars
            hosts
            ;
        };
      }
      {
        imports = [
          inputs.flake-parts.flakeModules.modules
          (inputs.import-tree [
            ./modules/flake
            ./modules/features
            ./modules/profiles
          ])
        ];

        systems = [
          "x86_64-linux"
          "aarch64-linux"
          "aarch64-darwin"
        ];

        flake = {
          nixosConfigurations = lib.mapAttrs (
            name: v: mylib.nixosSystem (v // args // { inherit name; })
          ) nixosHosts;
          darwinConfigurations = lib.mapAttrs (
            name: v: mylib.macosSystem (v // args // { inherit name; })
          ) darwinHosts;
          homeConfigurations = mylib.mkHomeConfigurations (
            self.darwinConfigurations // self.nixosConfigurations
          );
        };
      };

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    # EXTERNAL: nixpkgs-unstable 不等待 NixOS 测试套件，避免 darwin 修复被无关的 NixOS 测试失败阻塞
    nixpkgs-darwin.url = "github:nixos/nixpkgs/nixpkgs-unstable";
    # EXTERNAL: homelab-1 的 6.12 内核与 vGPU 驱动降频输入；不用 ADR 0006 的 git+https，避免 nixpkgs 走 git 拉取拖慢 comin 与 CI，由 Renovate git-refs 按月独立推进
    # renovate: datasource=git-refs depName=nixpkgs-vgpu branch=nixos-unstable
    nixpkgs-vgpu.url = "github:NixOS/nixpkgs/cdaea047fcab9e534ffff5011e32872ec500665d";
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };
    import-tree.url = "github:denful/import-tree";
    nix-darwin = {
      url = "github:nix-darwin/nix-darwin";
      inputs.nixpkgs.follows = "nixpkgs-darwin";
    };
    home-manager = {
      url = "github:nix-community/home-manager/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    impermanence = {
      url = "github:nix-community/impermanence";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        home-manager.follows = "home-manager";
      };
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # EXTERNAL: nixpkgs 未收录 comin 包与模块，且构建重试上限为 v0.15.0 新增，故钉 release tag 用上游 flake
    comin = {
      url = "github:nlewo/comin/v0.15.0";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";
      };
    };

    catppuccin = {
      url = "github:catppuccin/nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    vgpu4nixos = {
      url = "github:shelken/vgpu4nixos";
      inputs.nixpkgs.follows = "nixpkgs-vgpu";
    };

    secrets = {
      url = "github:shelken/secrets.nix";
      flake = false;
    };

    # 钉 release tag：main 上的提交可能领先已发布的二进制
    agent-sandbox = {
      url = "github:shelken/agent-sandbox/v0.2.2";
      flake = false;
    };
    openwrt-nix = {
      url = "github:lonerOrz/openwrt-nix/v0.2.0";
      flake = false;
    };

    # 用 git+https 而不是 github:：github fetcher 拒绝同时给 ref 与 rev，而 Renovate 要靠两者开 digest PR。
    anti-slop = {
      url = "git+https://github.com/dmmulroy/anti-slop?ref=main&rev=63dbb09f73438e550a6991dc6d778f979ffbf183&shallow=1";
      flake = false;
    };
    caldo-skills = {
      url = "git+https://github.com/caldoai/skills?ref=main&rev=d5b68dace378219890d821adb3685538e2c69b04&shallow=1";
      flake = false;
    };
    cursor-plugins = {
      url = "git+https://github.com/cursor/plugins?ref=main&rev=3f7f415a493a0d5d42c8a178469f0146e8e7f6a1&shallow=1";
      flake = false;
    };
    humanlayer-skills = {
      url = "git+https://github.com/humanlayer/skills?ref=main&rev=4d69d20f6e9b57b4fcf0d501ccfb1be961f0f329&shallow=1";
      flake = false;
    };
    improve = {
      url = "git+https://github.com/shadcn/improve?ref=main&rev=cac56e1ebd3c279aa9153616cfeac7b174ab90f9&shallow=1";
      flake = false;
    };
    kitty-icon = {
      url = "git+https://github.com/DinkDonk/kitty-icon?ref=main&rev=b0108d7d4059164744eadd57ed644a7b2808ed3b&shallow=1";
      flake = false;
    };
    mattpocock-skills = {
      url = "git+https://github.com/mattpocock/skills?ref=main&rev=c00d7366b32ef2322bdf338c32962d7599c189d9&shallow=1";
      flake = false;
    };
    obelisk-skill = {
      url = "git+https://github.com/tommy0103/obelisk-skill?ref=main&rev=d32d1b9494b9529b3f642397d4def36a7c1a5715&shallow=1";
      flake = false;
    };
    rime-main = {
      url = "git+https://github.com/iDvel/rime-ice?ref=main&rev=1b6b7d8f02889df9a7fb17e6597bcb4b3835c8f9&shallow=1";
      flake = false;
    };
    security-audit-skill = {
      url = "git+https://github.com/cloudflare/security-audit-skill?ref=main&rev=ff8913ca900023b4b50b7d0db54fb9c321d7d29f&shallow=1";
      flake = false;
    };
    swipt-skills = {
      url = "git+https://github.com/swipt-automation/skills?ref=main&rev=f6ff37f026b39317a5db40d46989c25ee3857de4&shallow=1";
      flake = false;
    };
    waza = {
      url = "git+https://github.com/tw93/Waza?ref=main&rev=2e4da8393179ad2b6e3a3c4286518e8cabe729dc&shallow=1";
      flake = false;
    };
    weixin-runtime = {
      url = "git+https://github.com/shelken/weixin-runtime?ref=main&rev=ca0506dd80d8f521da5d05cc10fec4e4ba65b7b8&shallow=1";
      flake = false;
    };
  };
}
