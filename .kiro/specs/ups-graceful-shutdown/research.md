# Research & Design Decisions

## Summary
- **Feature**: `ups-graceful-shutdown`
- **Discovery Scope**: Complex Integration (OPNsense・Proxmox 2 台・TrueNAS・UPS 本体・Gatus)
- **Key Findings**:
  - NUT の primary/secondary は os-nut 1.9_1・Debian 13 の nut-client 2.8.1・TrueNAS 25.10.8 の UPS サービスの標準機能で組める。ただし primary が secondary を待つ `HOSTSYNC` は os-nut で 15 秒に固定で、secondary の upsmon の切断しか待たない。secondary の停止の完了は待たない。
  - OPNsense の停止の途中、nut の停止 (`80-freebsd`) より前に、`/usr/local/etc/rc.syshook.d/stop/` のフックがファイル名順に同期実行される。この時点ではネットワーク・pf・upsd・driver は生きているので、ここで secondary の停止の完了を待てる。
  - この UPS (`Smart-UPS 750 FW:UPS 08.8 / ID=18`) は `load.on.delay` を持たない見込みで、NUT 2.8.5 の停止処理は `shutdown.return` ではなく `shutdown.reboot` (HID の DelayBeforeReboot=10) を送る見込み。商用電源がある状態でこれを受けた APC の動作には、一次情報が無い。

## Research Log

### os-nut 1.9_1 のテンプレートと設定項目
- **Sources**: opnsense/plugins タグ 26.7.11 (`79dbe8caaa04`) の `sysutils/nut`、NUT v2.8.5 の `server/user.c` と `clients/upsmon.c`
- **Findings**:
  - `general.listen` はカンマ区切りで、`upsd.conf` に 1 アドレスあたり 1 行の `LISTEN <addr> 3493` を出す。出力は standalone モードのときだけ。
  - `upsd.users` は `[admin]` (`actions=set`、`instcmds=all`) と `[monuser]` (`upsmon master`) の固定 2 名。secondary 用の利用者は作れない。primary の権限は `login`・`master`・`fsd` の 3 つ。secondary に要るのは `login` だけなので、secondary は monuser の資格情報で `secondary` として接続できる (ソース上の根拠のみ、未実測)。
  - `usbhid.args` はカンマ区切りで、`ups.conf` に 1 要素あたり 1 行を出す。`ignorelb`、`override.*`、`offdelay`、`ondelay` を渡せる。値の中にカンマは書けない。
  - `upsmon.conf` に出るのは `MONITOR … monuser … master`、`SHUTDOWNCMD "/usr/local/etc/rc.halt"`、`POWERDOWNFLAG /etc/killpower` だけ。`HOSTSYNC` は既定の 15 秒で、`FINALDELAY` は 5 秒。
  - `rc.conf.d` の出力に `nut_upsshut` は無い。
- **Implications**: 待受は `127.0.0.1,192.168.10.1,192.168.1.1` にする。secondary は monuser を共有する。接続元はフィルタ規則で絞る。UPS の出力断にはプラグインの外の手当てが要る。

### OPNsense の停止経路と UPS の出力断
- **Sources**: opnsense/core タグ 26.7.11 (`92892df20aa2`) の `rc.halt`・`rc.syshook`・`rc.freebsd`、ports の `sysutils/nut/files/nut.in` (2.8.5_1)、実機の `/etc/rc.subr` と `/etc/rc.shutdown`
- **Findings**:
  - 停止の流れは `rc.halt` → `rc.syshook stop` → `/sbin/shutdown -op now`。stop のフックは `05-beep` → `80-freebsd` (`rc.freebsd stop`。rc.d のサービスを逆順に止める) → `99-config` の順。
  - nut の rc スクリプトの停止後処理は、`nut_upsshut=YES` で、かつ `upsmon -K` (`/etc/killpower` の有無) が真のときに `upsdrvctl shutdown` を行う。
  - `load_rc_config` は `/etc/rc.conf.local` の後に `/etc/rc.conf.d/nut` を読む。os-nut の rc.conf.d は `nut_upsshut` を設定しないので、`rc.conf.local` に書いた `nut_upsshut="YES"` は上書きされずに効く。
  - init が `/etc/rc.shutdown` を経て `rc.syshook stop` をもう一度呼ぶ。2 回目は init の `kern.init_shutdown_timeout` (120 秒) の監視下で走る (推測)。
- **Implications**: `nut_upsshut="YES"` は、opnsense-iac が宣言する `rc.conf.local` に 1 行足す形で入れる。

### 停止フックでの待ち合わせ
- **Sources**: core 26.7.11 の `src/etc/rc.syshook` (冒頭のコメントが、利用者が `50-…` を置くことを想定している)、plugins の `net/haproxy/src/etc/rc.syshook.d/stop/50-haproxy` (stop に置く前例)、実機の `/usr/local/etc/rc.syshook.d/`、opnsense-update の `flush_temporary()` と `clean_base()`
- **Findings**:
  - 実行はファイル名順の同期実行。フックごとの時間制限は無い。失敗しても後続のフックは走る。
  - `rc.reboot`、GUI からの停止、ファームウェアの更新の後の再起動でも同じフックが走る。
  - 手置きのファイルは pkg の更新と opnsense-update の削除の対象にならない (pkg が消すのは自分の plist に載ったものだけ。ファイル名が `.pkgsave` で終わらない限り消えない)。
  - フックの時点でも DMZ (`vlan0.1.10`) は生きていて、OPNsense から 192.168.1.2 と .3 への ICMP は通る (平常時の実測)。
  - upsmon の親は `system(rc.halt)` の中でブロックし、子は終了済み。待っている間に FSD のやり直しやタイムアウトは起きない。`/etc/killpower` は `rc.halt` の前に作られる。
- **Implications**: フックは `/etc/killpower` があるときだけ待つ。上限時間を自分で持ち、2 回目の実行ではすぐ返る。

### UPS 本体 (APC Smart-UPS 750) の出力断
- **Sources**: NUT v2.8.5 の `drivers/usbhid-ups.c` (1051-1071 行、1248-1275 行、1626-1630 行) と `drivers/apc-hid.c` (444-461 行)、nut-ddl の SMT750I (FW 09.8 / ID=18) と SMT3000RMI2U (FW 08.8 / ID=18) のダンプ、NUT issue #1261 (SMT750I の HID 記述子)、USB HID Power Device 1.1 §4.1.4、apcupsd の USB ドライバのコメント、SMT の取扱説明書 990-3534F
- **Findings**:
  - `upsdrv_shutdown()` は `shutdown.return` → `shutdown.reboot` → `load.off.delay` → `shutdown.stayoff` の順に試し、最初に成功したもので止まる。
  - SMT は DelayBeforeStartup を持たないので、`shutdown.return` は失敗する見込み。次の `shutdown.reboot` が DelayBeforeReboot=10 を書いて成功扱いになる見込み (実機の HID 記述子で、DelayBeforeStartup が無く、DelayBeforeReboot があることを確認済み)。
  - HID の規格では、DelayBeforeReboot は「出力を切り、指定の秒数の後に出力を入れる。起動するときに商用電源が無ければ、電源が戻るまで起動しない」。apcupsd の作者らは「Smart-UPS は 90 秒未満を 90 秒に切り上げるようだ」と書いている。
  - 商用電源がある状態で DelayBeforeReboot を受けた APC の動作を示す一次情報は無い。
  - 実機の情報: `iProduct <Smart-UPS 750 FW:UPS 08.8 / ID=18>`、`bcdDevice 0x0106`。
- **Implications**: 要件 3.2 (停止の途中で電気が戻った場合) は、実機の試験でしか確定できない。試験の手順と、合格しなかったときの代わりの手段を design に書く。

### ignorelb と override
- **Sources**: NUT v2.8.5 の `drivers/dstate.c` (1835-1901 行)、`drivers/main.c` (425-434 行、3039-3060 行)、`docs/man/ups.conf.txt`
- **Findings**: `ignorelb` を付けると、装置が出す LB を捨て、`battery.charge < battery.charge.low` か `battery.runtime < battery.runtime.low` のどちらかで LB を付ける。`override.*` は NUT の内部の値だけを書き換え、UPS 本体には書かない。SMT の `battery.charge.low` は既定 10 (ダンプ)。
- **Implications**: 停止を始める条件は `override.battery.runtime.low` で決める。charge は UPS の既定の 10% のまま、最後の歯止めとして残す。

### secondary (Proxmox・TrueNAS)
- **Sources**: 実機 (hp-z440・n100 の `pveversion`、`journalctl`、`/usr/share/perl5/PVE/API2/Nodes.pm`)、Debian の nut 2.8.1-5+deb13u1 の packaging、NUT v2.8.1 / v2.8.5 の `docs/man/upsmon*.txt`、truenas/middleware TS-25.10.8、terraform-provider-truenas v1.9.3
- **Findings**:
  - Proxmox は 9.3.1、Debian 13 で、nut-client の候補は 2.8.1。unit は `nut-monitor.service`。`pve-guests.service` の停止は stopall で、各ゲストの timeout は既定 180 秒で、過ぎると強制停止する。HA は 0 件。corosync は `two_node` と `WaitForAll`。
  - 過去の停止の実測 (logind の開始から journal の停止まで): hp-z440 は 109〜111 秒 (2026-11-25 は VM 152 が 180 秒の上限に当たって 196 秒)、n100 は 107〜108 秒。律速は k3s の VM (92〜96 秒)。
  - DEADTIME: 最後に OB だった UPS と通信を失うと、DEADTIME (既定 15 秒) の後に critical とみなし、secondary は停止する (v2.8.1 と v2.8.5 で同じ文言)。
  - TrueNAS の UPS サービスは `mode` (`MASTER`/`SLAVE`)、`remotehost`、`shutdown` (`LOWBATT`/`BATT`)、`shutdowncmd` (検査なし、255 文字以内、そのまま `SHUTDOWNCMD "…"` になる) を持つ。terraform の `truenas_ups_config` と `truenas_service` で宣言できる。
  - 稼働中の NAS (VM 201) の NFS を、n100 の gitea と k3s が使っている。
- **Implications**: Proxmox ノードには新しい role で nut-client を入れる。TrueNAS は `shutdowncmd` に固定の待ち時間を入れ、Proxmox の停止の後に止まるようにする。

### 復電後の起動 (BIOS)
- **Sources**: 実機の DMI (hp-z440 の `dmidecode` と `hp-bioscfg` の sysfs、OPNsense の `kenv`)、HP Z440 Maintenance and Service Guide 748721-001、HPE MicroServer Gen10 User Guide 872677-004、HPE Community と ServeTheHome
- **Findings**:
  - hp-z440 の `Power state after power loss` は今 `Previous State` (選択肢は `Power On;Power Off;Previous State`)。
  - OPNsense の N150 機と n100 は DMI が `Default string` で、メーカー・型番が分からない (BIOS は AMI Aptio)。
  - Gen10 の項目は `Restore On Power Loss` (二次情報)。`Last State` にしても停電の後に起動しなかったという報告がある。
- **Implications**: 4 台とも「Power On」相当に揃え、manual-operations に記録する。hp-z440 以外は現地で BIOS 画面を見る。

## Architecture Pattern Evaluation

| Option | Description | Strengths | Risks / Limitations |
| --- | --- | --- | --- |
| A. NUT の標準の primary/secondary と、OPNsense の停止フックでの待ち合わせ | 残り時間の閾値で primary が FSD を立て、secondary が止まる。OPNsense は停止フックで secondary の停止の完了を待ってから UPS の出力を切る | 製品の標準の連動をそのまま使う。追加は stop フック 1 本と TrueNAS の停止コマンド 1 行だけ | 停止フックはプラグインの外の手置き。生死の判定は ICMP |
| B. secondary の `SHUTDOWNEXIT no` + systemd の順序 | secondary の upsmon をゲストの停止の後まで接続させ続ける | 待ち合わせを NUT の中で閉じられる | primary の HOSTSYNC が 15 秒に固定のため成り立たない |
| C. upssched のタイマーで段階的に止める | 電池給電から N 秒後に各台が止まる | 閾値と無関係に早く止められる | os-nut は upssched を使えない。FSD が立たず、UPS の出力が切られないので、停止の途中で電気が戻ると起動しない |

A を採る。

## Design Decisions

### Decision: 停止の開始は残り時間の閾値で primary が決める
- **Context**: 2.1、3.2
- **Alternatives Considered**: 1. 残り時間の閾値 (`ignorelb` + `override.battery.runtime.low`)、2. 電池給電からの経過時間 (upssched)
- **Selected Approach**: 1
- **Rationale**: FSD は一度立つと取り消せない (NUT の設計)。全台を止め切ってから UPS の出力を一度切るので、停止の途中で電気が戻っても全台が起動し直せる。2 は os-nut で作れず、FSD も立たない。
- **Trade-offs**: 短い停電でも、閾値を下回れば全台が止まる。容量が小さいので、閾値は高めになる。

### Decision: secondary の停止の完了は OPNsense の停止フックで待つ
- **Context**: 2.3。HOSTSYNC は 15 秒に固定で、secondary の upsmon の切断しか待たない
- **Selected Approach**: `/usr/local/etc/rc.syshook.d/stop/50-ups-wait-secondaries` を置く。`/etc/killpower` があるときだけ、宣言した secondary の全台が ICMP に応えなくなるまで待つ。全台が応えなくなった後に猶予を置き、上限の時間で打ち切る。2 回目の実行ではすぐ返る。
- **Rationale**: core が利用者のフックを想定していて、stop に置く前例もある。待っている間もネットワークと upsd は生きている。
- **Trade-offs**: Proxmox は journal が止まる約 10 秒前にネットワークを落とすので、ICMP が止まった時点では OS の停止が終わっていない。この差を猶予で吸収する。

### Decision: TrueNAS は固定の待ち時間の後に止める
- **Context**: 2.4
- **Selected Approach**: `shutdowncmd` を `sleep <待ち時間>; /sbin/shutdown -P now` にする。待ち時間は Proxmox の停止の最大の実測 (196 秒) を上回る値にする。
- **Rationale**: スクリプトのファイルを TrueNAS に置かずに済み、terraform の 1 項目で宣言できる。TrueNAS は独自のスクリプトを推奨していない。
- **Trade-offs**: Proxmox が早く止まっても、TrueNAS は待ち時間いっぱい待つ。
- **確認済み**: middleware TS-25.10.8 の `upsmon.conf.mako` は値をそのまま `SHUTDOWNCMD "…"` に書く。NUT の upsmon は `system()` で実行する (v2.8.0 と v2.8.1 のソース)。

### Decision: UPS の出力断は `nut_upsshut="YES"` で入れる
- **Context**: 3.1、3.2
- **Selected Approach**: opnsense-iac が宣言する `/etc/rc.conf.local` に 1 行足す。
- **Follow-up**: この UPS が `shutdown.reboot` を受けたときの実際の動作を、実機の試験 (design の Testing Strategy) で確定させる。

### Decision: UPS の統計は Home Assistant の標準の NUT 連携で取る
- **Context**: 6.1〜6.4。追加の費用をかけないことが運用者の条件
- **Alternatives Considered**:
  1. Beszel — 0.19.0 に NUT の対応は無い。上流の PR #2404 は未マージ
  2. `apc_modbus` ドライバで電力を読む — USB には改造した libmodbus と NUT の自前のビルドが要り、UPS への書き込みに対応しないので出力断 (3.1、3.2) が成り立たない
  3. 専用の exporter と時系列データベース — 既存の仕組みに無いワークロードが増える
- **Selected Approach**: 稼働中の Home Assistant 2026.3.2 に標準の NUT 連携を足す
- **Rationale**: 新しいワークロードも費用も要らず、記録とグラフが標準の機能で揃う
- **Trade-offs**: 連携の登録は Git の宣言に入らない。停電中は hp-z440 と一緒に止まる
- **Findings**: 実機 (FW 08.8 / ID=18) の HID 記述子を OPNsense の `usbconfig` で読んだ。`PercentLoad`・`ActivePower`・`ApparentPower`・`Current` は無く、残量と残り時間はある。同型の nut-ddl のダンプとも一致する。NUT 連携の `battery.runtime` は既定で無効、`state_class` なし。取得の間隔は 60 秒

## Risks & Mitigations
- 商用電源がある状態で UPS が出力を入れ直さない → 実機の試験で確かめる。合格しなければ代わりの手段 (design の Open Questions) を選ぶまで、要件 3.2 は満たされない
- Gen10 の `Restore On Power Loss` が効かない報告 → 試験で起動を確かめる
- secondary が monuser (FSD の権限付き) を共有する → 3493/tcp を 5 つの接続元に絞る
- 停止フックが待ちすぎて電池が尽きる → フックに上限の時間を持たせ、閾値は上限の時間の合計から決める

## References
- [NUT v2.8.5](https://github.com/networkupstools/nut/tree/v2.8.5) — usbhid-ups・apc-hid・upsmon・docs/config-notes.txt・FAQ
- [opnsense/core 26.7.11](https://github.com/opnsense/core/tree/26.7.11) — rc.halt・rc.syshook・rc.freebsd
- [opnsense/plugins 26.7.11 sysutils/nut](https://github.com/opnsense/plugins/tree/26.7.11/sysutils/nut) — os-nut 1.9_1
- [truenas/middleware TS-25.10.8](https://github.com/truenas/middleware/tree/TS-25.10.8) — UPS サービス
- [terraform-provider-truenas v1.9.3](https://github.com/truenas/terraform-provider-truenas/tree/v1.9.3) — `truenas_ups_config`
- [Debian nut 2.8.1-5+deb13u1](https://sources.debian.org/src/nut/2.8.1-5+deb13u1/debian/) — nut-client の unit
- [nut-ddl APC Smart-UPS 750](https://github.com/networkupstools/nut-ddl/blob/master/APC/APC__Smart-UPS_750__usbhid-ups__2.8.0__01.dev)
- [NUT issue #1261](https://github.com/networkupstools/nut/issues/1261) — SMT750I の HID 記述子
- [Schneider FAQ000240317](https://www.se.com/jp/ja/faqs/FAQ000240317) — SMT750J の負荷別の稼働時間 (200W で 22 分)
