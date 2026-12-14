# 手作業の記録

## 1.1 TrueNAS の導入の状態 (2026-12-10 実測)

- 版: 25.10.8 (`system.info`)。要件どおり
- 起動ディスク: `sda` (`boot.get_disks`)。HDD、型番 ST1000LM035-1RK172、1,000,204,886,016 バイト。要件どおり (HDD、8,000,000,000 バイト以上)
- `enp2s0f0`: 192.168.1.10/24、MTU 1500、リンク UP
- `enp2s0f1`: 172.16.0.10/24、MTU 9000、リンク DOWN (未結線)
- ネットワーク設定: hostname `truenas`、ipv4gateway 192.168.1.1、nameserver1 192.168.1.1、nameserver2 8.8.8.8、nameserver3 8.8.4.4
- 172.16.0.10 への ping: k3s-agent-z440・hp-z440・nas・n100 の 4 台から、MTU 9000 でも通常でも不達 (ARP 未解決)。`enp2s0f1` が未結線のため

## 1.2 ストレージ側の NIC の結線 (2026-12-11 実測)

- 172.16 のセグメントはスイッチ TL-SG105 (jumbo frame 対応) で、n100 の `nic1`・hp-z440 の `nic0`・TrueNAS の `enp2s0f1` がつながる
- hp-z440 の `nic0`: リンク UP、1000Mb/s
- `ping -M do -s 8972 172.16.0.10`: k3s-agent-z440・hp-z440・nas・n100 の 4 台とも 3/3 応答
- corosync の link1 (`172.16.0.2`): nodeid 2 と connected

## 3.4 LXC の自動起動の変数 (2026-12-14)

- HCP Terraform に到達できないため `terraform plan` は実行していない。代わりに次の 2 点で既存のコンテナに差分が出ないことを確かめた
- bpg/proxmox v0.111.1 の `start_on_boot` は既定 `true` で、読み込み時に実機の `onboot` を state に入れる (`proxmoxtf/resource/container/container.go` L98、L1072-1077、L3396-3400)
- 実機の `onboot`: hp-z440 の CT202 と n100 の CT200 がともに `1`。モジュールの既定 `true` と一致する
