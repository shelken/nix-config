#!/usr/bin/env bash
set -euo pipefail

die() {
  echo "$*" >&2
  exit 1
}

removable() {
  diskutil info -plist "/dev/$1" | plutil -convert json -o - - | jq -er '
    select(.WholeDisk and .Internal == false and .VirtualOrPhysical == "Physical"
           and .RemovableMedia and .WritableMedia) | .TotalSize'
}

show_disk() {
  diskutil info -plist "/dev/$1" | plutil -extract MediaName raw -o - -
  diskutil list "/dev/$1"
}

if [[ $# == 1 && $1 == --list ]]; then
  disks=$(diskutil list -plist external physical | plutil -convert json -o - - | jq -r '.AllDisksAndPartitions[].DeviceIdentifier')
  for disk in $disks; do
    if removable "$disk" >/dev/null; then
      show_disk "$disk"
    fi
  done
  exit 0
fi

[[ $# == 2 ]] || die '用法: just mac::disks 或 just mac::flash <镜像.img|镜像.img.zst> <diskN>'
image=$1
disk=$2
[[ $disk =~ ^disk[0-9]+$ ]] || die '请指定整盘号 diskN'
[[ -f $image && -s $image ]] || die "镜像不存在或为空：$image"
capacity=$(removable "$disk") || die "$disk 不是可写的外接可移动物理盘"
raw="/dev/r$disk"
inode=$(/usr/bin/stat -f %i "$raw")
case "$image" in
  *.img)
    read_image=(cat)
    size=$(/usr/bin/stat -f %z "$image")
    ;;
  *.img.zst)
    read_image=(zstd -dcq)
    size=$(zstd -dcq <"$image" | wc -c)
    size=$((size))
    ;;
  *) die '仅支持 .img 和 .img.zst' ;;
esac

((size > 0 && size <= capacity && size % 512 == 0)) || die '镜像为空、超过磁盘容量或未按 512 字节对齐'
show_disk "$disk"
echo "即将用 $image 覆盖整盘及所有分区。"
[[ -t 0 ]] || die '请在终端交互确认'
read -r -p "输入 $disk 确认：" answer
[[ $answer == "$disk" ]] || die '已取消，未写入'

sudo -v
[[ $(removable "$disk") == "$capacity" && $(/usr/bin/stat -f %i "$raw") == "$inode" ]] || die '目标磁盘已变化'
diskutil unmountDisk "/dev/$disk"
[[ $(/usr/bin/stat -f %i "$raw") == "$inode" ]] || die '目标磁盘已变化'
# EXTERNAL: 关闭写入句柄会触发 macOS 自动挂载并改写 FAT，校验结束前保持整盘打开
"${read_image[@]}" <"$image" | sudo -n /usr/bin/python3 -IS -c '
import hashlib
import os
import subprocess
import sys
import time

path, inode, size = sys.argv[1:]
size = int(size)
block = 4 * 1024 * 1024
with open(path, "r+b", buffering=0) as disk:
    if os.fstat(disk.fileno()).st_ino != int(inode):
        sys.exit("目标磁盘已变化")

    expected = hashlib.sha256()
    written = 0
    start = time.monotonic()
    while written < size:
        length = min(block, size - written)
        data = sys.stdin.buffer.read(length)
        if len(data) != length:
            sys.exit("镜像提前结束")
        if disk.write(data) != length:
            sys.exit("磁盘写入不完整")
        expected.update(data)
        written += length
        speed = written / (time.monotonic() - start) / 1e6
        print(f"\r已写入 {written}/{size} 字节，{speed:.1f} MB/s", end="", file=sys.stderr, flush=True)
    if sys.stdin.buffer.read(1):
        sys.exit("镜像长度已变化")

    subprocess.run(["/bin/sync"], check=True)
    print("\n正在回读校验…", file=sys.stderr)
    disk.seek(0)
    actual = hashlib.sha256()
    remaining = size
    while remaining:
        data = disk.read(min(block, remaining))
        if not data:
            sys.exit("磁盘回读提前结束")
        actual.update(data)
        remaining -= len(data)
    if actual.digest() != expected.digest():
        sys.exit("回读校验失败：磁盘与镜像的 SHA-256 不一致")
' "$raw" "$inode" "$size"
echo '回读校验通过'
diskutil eject "/dev/$disk"
