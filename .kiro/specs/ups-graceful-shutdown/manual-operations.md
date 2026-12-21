# 手動操作と実測の記録: ups-graceful-shutdown

## BIOS の「通電で起動」

| 機器 | メーカー・型番 | BIOS の版 | 項目名 | 設定した値 | 確かめた日 |
| --- | --- | --- | --- | --- | --- |
| hp-z440 | Hewlett-Packard HP Z440 Workstation | M60 v02.61 | Power state after power loss | Power On (変更前は Previous State) | 2026-12-21 |
| n100 | 未確認 | 未確認 | 未確認 | 未確認 | — |
| OPNsense (N150 機) | 未確認 | 未確認 | 未確認 | 未確認 | — |
| TrueNAS (HPE MicroServer Gen10) | 未確認 | 未確認 | 未確認 | 未確認 | — |

hp-z440 は OS から変更できる。BIOS の管理者パスワードは無く、書き込んだ値はすぐ読み戻せる
(`pending_reboot` は 0)。電源断からの起動は実機の試験で確かめる。

```bash
cd "/sys/class/firmware-attributes/hp-bioscfg/attributes/Power state after power loss"
printf 'Power On' > current_value
cat current_value
```
