# 手動操作と実測の記録: ups-graceful-shutdown

## BIOS の「通電で起動」

| 機器 | メーカー・型番 | BIOS の版 | 項目名 | 設定した値 | 確かめた日 |
| --- | --- | --- | --- | --- | --- |
| hp-z440 | Hewlett-Packard HP Z440 Workstation | M60 v02.61 | Power state after power loss | Power On (変更前は Previous State) | 2026-12-21 |
| n100 | DMI は `Default string` (型番なし)。BIOS は AMI | NYM.N195REV30.001_15W | 未確認 | 未確認 | — |
| akishima | Dell Inc. OptiPlex 3010 | A11 | 未確認 | 未確認 | — |
| OPNsense (N150 機) | 未確認 | 未確認 | 未確認 | 未確認 | — |
| TrueNAS (HPE MicroServer Gen10) | 未確認 | 未確認 | 未確認 | 未確認 | — |

hp-z440 は OS から変更できる。BIOS の管理者パスワードは無く、書き込んだ値はすぐ読み戻せる
(`pending_reboot` は 0)。電源断からの起動は実機の試験で確かめる。

```bash
cd "/sys/class/firmware-attributes/hp-bioscfg/attributes/Power state after power loss"
printf 'Power On' > current_value
cat current_value
```

## Proxmox ノードの停止時間

logind の停止の開始から `Journal stopped` までを journal で測った (2026-12-21 に集計)。

| ノード | 実測 |
| --- | --- |
| n100 | 107〜110 秒 (2026-11-22 以降の 5 回)。2026-04-11 と 2026-06-23 は 469 秒 |
| hp-z440 | 110〜120 秒 (3 回)。2026-11-25 は 196 秒 |

- **上限は約 210 秒 (試算)**。停止の開始まで約 5 秒、ゲストの最大 194 秒 (180 秒で強制停止)、後処理約 10 秒の和。
  ゲストは並列に止まるので台数では増えない。04:30 からのバックアップ中は最大 15 秒増える。
- **469 秒は今の構成では起きない**。n100 の LXC 200 が hp-z440 の VM 201 の NFS を使ったまま、NFS のサーバーが
  先に止まったことによる (LXC の停止待ち 370 秒と `lxc.service` の 90 秒)。LXC 200 とそのマウントは撤去済み。
  LXC に他ノードの NFS を渡すと、同じことが起きる。
- **196 秒は今も起きうる**。VM 152 が 180 秒の上限で強制停止された。
- 通常の停止のうち約 90 秒は、k3s の VM の中で SIGTERM に反応しないコンテナを待つ時間。
- akishima はゲストを載せた後の停止が未実測。2026-12-20 の 13 秒はゲストが無いときの値。
- corosync は 3 ノード・quorum 2。各ノードの停止は quorum を待たない。3 ノードでの同時停止は未実測。
