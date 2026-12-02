set working-directory := '..'
set positional-arguments := true

# 查看包文件树
qip:
    @nix-store --gc --print-roots | rg -v '/proc/' | rg -Po '(?<= -> ).*' | xargs -o nix-tree

# 清除历史；默认`3d`; 三天前
wipe duration="3d":
    @sudo nix profile wipe-history --older-than {{ duration }} --profile /nix/var/nix/profiles/system
