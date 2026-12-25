# EXTERNAL: 上游 deploy-rs 的 lib 默认从源码现编 Rust 激活器，公共 binary cache 未命中会拖慢部署（#184），故保留其 lib 并替换激活器为 nixpkgs 自带包
{
  lib,
  nixpkgs,
  deploy-rs,
  systems,
}:
lib.genAttrs systems (
  system:
  let
    pkgs = nixpkgs.legacyPackages.${system};
    deployRs = lib.fix (
      self:
      (deploy-rs.overlays.default (pkgs // { deploy-rs = self; }) pkgs).deploy-rs
      // {
        deploy-rs = pkgs.deploy-rs;
      }
    );
  in
  deployRs.lib
)
