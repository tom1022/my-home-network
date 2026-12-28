# 手動操作と実測の記録: ups-graceful-shutdown

## BIOS の「通電で起動」

| 機器 | メーカー・型番 | BIOS の版 | 項目名 | 設定した値 | 確かめた日 |
| --- | --- | --- | --- | --- | --- |
| hp-z440 | Hewlett-Packard HP Z440 Workstation | M60 v02.61 | Power state after power loss | Power On (変更前は Previous State) | 2026-12-21 |
| n100 | メーカー・型番なし (DMI の system・baseboard はすべて `Default string`、CPU は Intel Alder Lake-N) | AMI NYM.N195REV30.001_15W (2024-01-11) | 型番が無く文書から特定できない | 通電で起動 (設定済み) | 2026-12-29 |
| akishima | Dell Inc. OptiPlex 3010 | A11 | Power Management の `AC Recovery` (値は Power Off / Power On) | Power On (設定済み) | 2026-12-29 |
| OPNsense (N150 機) | メーカー・型番なし (SMBIOS の system・planar はすべて `Default string`、CPU は Intel N150) | American Megatrends International 5.27 (2025-04-07) | 型番が無く文書から特定できない | 通電で起動 (設定済み) | 2026-12-29 |
| TrueNAS | HPE ProLiant MicroServer Gen10 | American Megatrends 5.12 (2018-06-26) | Chipset の `Restore On Power Loss` (二次情報。HPE の文書では未確認) | Power On (設定済み) | 2026-12-29 |

n100・akishima・OPNsense・TrueNAS は設定済み (2026-12-29 に運用者が確認)。項目名の出典: akishima は Dell の
OptiPlex 3010 Owner's Manual の Power Management の表。TrueNAS は AstLinux の MicroServer Gen10 の文書と
ServeTheHome のレビュー (research.md のとおり、`Last State` では起動しなかった報告がある)。
n100 と OPNsense はメーカー・型番が SMBIOS に無く、BIOS の版数からも機種を特定できない。
電源断からの起動は全体の試験で確かめる。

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

## OPNsense の NUT (primary)

2026-12-21〜22 に `playbooks/opnsense.yml` で適用した。os-nut 1.9_1 (NUT 2.8.5_1)。

- `upsc ups@127.0.0.1` (商用電源・平常の負荷): `ups.status: OL`、`battery.charge: 100`、`battery.runtime: 1800`、
  `battery.runtime.low: 900` (宣言の仮の値)、`driver.flag.ignorelb: enabled`、`ups.firmware: UPS 08.8 / ID=18`、
  `ups.mfr.date: 2014/06/18`。instcmd は `shutdown.reboot` があり、`shutdown.return` が無い (research の見込みどおり)。
- upsd の待受は `127.0.0.1`・`192.168.1.1`・`192.168.10.1` の 3493/tcp。
- 接続元の制限: `GET VAR ups ups.status` が n100・hp-z440・akishima・k3s-agent-z440・console-pi から読め、
  k3s-server・k3s-agent-minipc・k3s-agent-akishima・pbs からは届かない。
- 2 回目の適用は `changed=0`。
- 自動の戻し: 閾値を 901 にした宣言を `opnsense_commit_force_fail=true` で適用し、予約の発火で戻した。戻した後の
  `/usr/local/etc/nut/` の 5 ファイル (nut.conf・ups.conf・upsd.conf・upsd.users・upsmon.conf) が、戻した
  `config.xml` から作り直した内容と一致し、閾値は 900 に戻った。発火した予約が残す複写は、原因 (意図した失敗) と
  `config.xml` の一致を確かめてから消した。戻しの `rc.reload_all` で WAN の PPPoE が切れ直し、グローバル IP が変わる。
- UPS は os-nut の導入より前から USB に繋がっていたので、devd の規則 (`nut-usb.conf`) が動かず、ドライバが
  `No matching HID UPS found` で起動しなかった。`stage_nut` が、nut のグループで開けない UPS の USB デバイスを
  見つけたら devd を再起動して規則を読ませ、規則と同じ権限を付ける。

## secondary の接続

2026-12-22 に適用した。

- Proxmox 3 台 (`playbooks/nut_client.yml`、nut-client 2.8.1): `upsc ups@192.168.1.1 ups.status` が `OL`、
  `nut-monitor` が active、`upsmon.conf` は 640 root:nut、2 回目の適用は `changed=0`。
  起動のたびに `nut-common-tmpfiles.conf` が無いという `systemd-tmpfiles` の警告が出る (Debian の nut-client
  単体の導入で起きる。監視は動く)。
- TrueNAS (`terraform-truenas/ups.tf`): apply の後の `terraform plan` は差分 0。
- OPNsense の `upsc -c ups@127.0.0.1` に 192.168.1.2・.3・.4・.10 と 127.0.0.1 の 5 つが接続している。
- Gatus の `ups-on-battery`・`ups-shutdown`・`ups-nut-comm` は 15 秒間隔で成功している。

## 停止フックの分岐の確認

2026-12-22 に OPNsense 上で、印のパスを一時ディレクトリへ差し替えてフックを直接実行した (OPNsense は止めていない)。
フックは `/usr/local/etc/rc.syshook.d/stop/50-ups-wait-secondaries` に root:wheel 0755 で置かれている。

| 分岐 | 指定 | 結果 |
| --- | --- | --- |
| killpower の印なし | — | 0 秒で 0 を返す。完了の印を作らない |
| 完了の印あり | — | 0 秒で 0 を返す |
| 全台が応えない | 宛先は未使用の 2 アドレス、間隔 2・猶予 3・上限 40 | 9 秒で返り、完了の印を作り、syslog に `waited 9s aborted=no` |
| 1 台が応え続ける | 宛先は hp-z440 と未使用の 1 アドレス、上限 12 | 12 秒で打ち切り、syslog に `waited 12s aborted=yes` |

```sh
t=$(mktemp -d); touch $t/kp
UPS_WAIT_KILLPOWER=$t/kp UPS_WAIT_DONE=$t/done UPS_WAIT_TARGETS="192.168.1.250 192.168.1.251" \
  UPS_WAIT_INTERVAL=2 UPS_WAIT_GRACE=3 UPS_WAIT_MAX=40 /usr/local/etc/rc.syshook.d/stop/50-ups-wait-secondaries
```

`rc.syshook stop` の中での順序 (`05-beep` の後、`80-freebsd` の前) は、全体の試験で確かめる。
`/var/run` は起動のたびに空になる (`/usr/local/etc/rc.subr.d/var`) ので、完了の印は次の停電に持ち越されない。

## 通知の確認

- `ups-nut-comm`: 2026-12-22 08:51 に OPNsense で `upsdrvctl stop ups` を実行し、15 秒後に発報 (TRIGGERED の送信)、
  driver を戻した 08:53 の次の検査で解消 (RESOLVED の送信)。この間、Proxmox の secondary は
  `Driver not connected` を記録したが、最後の状態が `OL` なので止まらなかった。
- `ups-on-battery`: 2026-12-29 01:06:57 (JST) に商用電源を 30 秒抜いた。OPNsense の upsmon が `on battery`、
  Gatus が 8 秒後の検査 (01:07:05) で発報 (TRIGGERED の送信)、01:07:32 に `on line power`、01:07:35 の検査で解消
  (RESOLVED の送信)。Proxmox の secondary は `on line power` を記録し、止まらなかった (n100 の起動時刻は変わらず)。
  戻した直後の値は `OL CHRG`、電池残量 98 %、残り時間 1500 秒。`/etc/killpower` は作られていない。

## 閾値と待ち時間

2026-12-22 に決めた。

読んだ値 (OPNsense の `upsc`、商用電源・5 台の平常の負荷): `battery.runtime` 1800 秒、`battery.charge` 100%。

| 値 | 決めた値 | 根拠 |
| --- | --- | --- |
| TrueNAS の待ち (`truenas_shutdown_delay_seconds`) | 240 秒 | Proxmox の停止の上限 (試算 210 秒、実測の最長 196 秒) を上回る |
| 停止フックの猶予 (`ups_wait_grace_seconds`) | 30 秒 | Proxmox は ICMP に応えなくなってから約 10 秒で止まり終わる |
| 停止フックの上限 (`ups_wait_max_seconds`) | 480 秒 | TrueNAS の待ち 240 + 停止 150 (仮) + 猶予 30 = 420 秒を上回る |
| 閾値 (`override.battery.runtime.low`) | 900 秒 | FSD から停止の開始まで 20 + 上限 480 + OPNsense のサービスの停止 60 + UPS が出力を切るまで 90 = 650 秒を上回る。満充電の `battery.runtime` の半分 (900 秒) を超えない |

- TrueNAS の停止の所要は未実測。`truenas_admin` では journal を読めない (sudo にパスワードが要る)。全体の試験で、
  停止フックが待った秒数と TrueNAS が ICMP に応えなくなった時刻から測り、上限に収まることを確かめる。
- 閾値は満充電の残り時間のちょうど半分なので、電池が劣化して `battery.runtime` が短くなると、停電の直後に全台が止まる
  構成になる。`battery.runtime` は Home Assistant の統計で推移を見る。
- `opnsense` の preflight が「閾値 > 停止フックの上限 + 170」を検査する。

## UPS の出力断

2026-12-22 に `opnsense_rc_conf_local` へ `nut_upsshut="YES"` を足して適用した (commit の段で tailscaled が 1 回再起動した)。
nut の rc スクリプト (`/usr/local/etc/rc.d/nut`) の停止後処理は、`upsdrvctl stop` が成功し、`nut_upsshut` が YES で、
`upsmon -K` が成り立つ (POWERDOWNFLAG の `/etc/killpower` がある) ときだけ `upsdrvctl shutdown` を送る。
`/etc/killpower` は FSD による停止でだけ作られるので、普段の停止・再起動では UPS の出力は切れない。
適用の後、`/etc/killpower` は無い。preflight の閾値の検査 (900 > 650) が通り、その後の `--check` は差分 0。

## Home Assistant の UPS 統計

2026-12-24 に登録した。

- 連携: Network UPS Tools、エントリ `192.168.1.1:3493`、利用者とパスワードは空。デバイス `ups` (Smart-UPS 750) の
  エンティティは 14 個ですべて sensor (button・switch は無い)。
- `sensor.ups_battery_runtime` は既定で無効なので有効にした。`sensor.ups_battery_charge`・`sensor.ups_status`・
  `sensor.ups_status_data` は既定で有効。登録の時点の値 (電池残量 100 %、残り時間 1800 s、`OL`) は `upsc` と一致した。
- ヘルパー: テンプレートセンサー `sensor.ups_runtime` (表示名 `UPS 残り時間`)、状態は
  `{{ states('sensor.ups_battery_runtime') }}`、単位 `s`、`device_class: duration`、`state_class: measurement`。
- ダッシュボード `/dashboard-ups/ups`: 履歴グラフのカード 1 枚に `sensor.ups_status`・`sensor.ups_battery_charge`・
  `sensor.ups_runtime`。
- 登録から 1 時間後、`recorder/list_statistic_ids` に `sensor.ups_battery_charge` と `sensor.ups_runtime` が出て、
  1 時間ごとの統計 (mean・min・max) が作られている。
- 残り時間は平常の負荷でも 1500〜1900 s の間で揺れる (原因は未確認)。
