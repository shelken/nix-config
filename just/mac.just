set working-directory := '..'
set positional-arguments := true

[doc('列出可写的外接可移动物理磁盘及分区')]
disks:
    @just mac::flash --list

[doc('写入并回读校验整盘镜像，用法: just mac::flash --list | just mac::flash <镜像.img|镜像.img.zst> <diskN>')]
flash *args:
    @{{ justfile_directory() }}/utils/script/just/mac-flash.sh "$@"

# 列出不在 nix 管理内的 brew 包（只列出，不删除）
brew-diff:
    @brew bundle cleanup --file=$(nix path-info /run/current-system --recursive 2>/dev/null | grep Brewfile | head -1)
