#!/usr/bin/env bash
# Proxmox ノード上で Debian 12 genericcloud の cloud-init テンプレート VM を作る。
# 構成は hp-z440 の VM 9001 に揃える。ノード上で root として実行する。
#
# 使い方: create_debian_template.sh [vmid] [storage]   (既定: 9002 local-lvm)
set -euo pipefail

VMID="${1:-9002}"
STORAGE="${2:-local-lvm}"
BASE_URL="https://cloud.debian.org/images/cloud/bookworm/latest"
IMAGE="debian-12-genericcloud-amd64.qcow2"
DISK_SIZE_BYTES=$((3 * 1024 ** 3))

qm status "$VMID" >/dev/null 2>&1 && { echo "VM $VMID は既に存在します" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

curl -fsSLO "$BASE_URL/$IMAGE"
curl -fsSLO "$BASE_URL/SHA512SUMS"
grep " $IMAGE\$" SHA512SUMS | sha512sum -c -

# 縮小はできないため、上流イメージが 3G を超えたら 9001 と揃えられない
# JSON 出力は子ノードの virtual-size も含むため、行頭のトップレベル行だけを読む
vsize=$(qemu-img info -f qcow2 "$IMAGE" | sed -n 's/^virtual size: .*(\([0-9]*\) bytes)$/\1/p')
[[ $vsize =~ ^[0-9]+$ ]] && (( vsize <= DISK_SIZE_BYTES )) || { echo "イメージの仮想サイズ $vsize が 3G を超えています" >&2; exit 1; }

qm create "$VMID" --name debian-12-template --cores 2 --memory 2048 \
  --net0 virtio,bridge=vmbr0 --scsihw virtio-scsi-pci \
  --serial0 socket --vga serial0
qm set "$VMID" --scsi0 "$STORAGE:0,import-from=$work/$IMAGE"
qm resize "$VMID" scsi0 3G
qm set "$VMID" --ide2 "$STORAGE:cloudinit" --boot c --bootdisk scsi0
qm template "$VMID"
