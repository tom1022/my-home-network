# Research & Design Decisions: opnsense-iac

---
**Purpose**: 設計判断の根拠となった調査の記録。`design.md` は本書を読まなくても成立するように書き、ここには出典と比較の詳細を残す。

**調査日**: 2026-12-08 (UTC)、実機の追加の読み取りは 2026-12-10
---

## Summary
- **Feature**: `opnsense-iac`
- **Discovery Scope**: Complex Integration (full discovery)
- **Key Findings**:
  - OPNsense は運用者が Web UI (System: Firmware) で 25.7.11_9 → 26.1.2 → 26.1.11 → 26.7.7 → 26.7.11 と手動で更新し、2026-12-10 時点で 26.7.11 (FreeBSD 15.1-RELEASE-p8)。これより新しい版は無い。版の更新は本 spec の部品にせず、経路と各段の確認を manual-operations に記録する。
  - mimugmail の repo (AdGuard Home のプラグイン) は SunnyValley の repo (Zenarmor) と同じ名前のパッケージを配るため、有効にしておくと pkg が実在しない更新を出し続け、Web UI の大版の更新の案内も隠れる。mimugmail の repo は常に `enabled: no` にし、AdGuard Home は `pkg upgrade -r mimugmail os-adguardhome-maxit` で入れる。
  - 26.7 で savepoint API は代わりなしに撤去された。ただし 26.1 の実装は「ロックファイルを 60 秒待ち、消されなければ前の版に戻して filter reload」という単純な仕組みであり、同じ形を SSH 経由の時限処理で作り直せる。設定の戻し方は OPNsense 自身のコンソールの復元 (`restore.sh`) と同じ `cp` + `rc.reload_all` を使う。
  - `oxlorg.opnsense` は 26.7 対応の正式リリースが無い。`latest` ブランチには 26.7 対応の修正 (savepoint の撤去、`nat_source` の破壊的変更への追従、`nat_destination` の追加) が入っており、外部の利用者が 26.7.7 で全 181 件の結合テストを通したと報告している。コミット固定で使う。
  - os-tailscale プラグインの「Disable SNAT」は `tailscaled_env="TS_DEBUG_NETSTACK_SUBNETS=0"` だけを出力する。`/etc/rc.conf.local` の唯一の中身と同じ効果を GUI 設定で表せる。

## 調査の制約

- 実機の事実は 2026-11-29 の読み取り結果 (要件の Introduction、`gap-analysis.md`、および次節) と、2026-12-09 の追加の読み取り (GUI 証明書の SAN、pkg の repo、outbound NAT のモード、コンソールの設定)、2026-12-10 の読み取り (更新後の版・プラグイン・規則の件数・pkg の repo・DNS の構成) を使った。collection と 26.7.11 の挙動は 2026-12-09 に使い捨ての VM で実測した (design.md の Open Questions)。
- 2026-11-29 の表は更新前 (25.7.11_9) の値で、版とプラグインの版は 2026-12-10 の表が現在の値。

## 2026-11-29 の実機の読み取り結果 (設計で使った値)

| 事項 | 値 |
| --- | --- |
| シリアルコンソール | console-pi に接続。console-pi の `lsusb` に FTDI FT232R `0403:6001`、`/dev/serial/by-id/usb-FTDI_FT232R_USB_UART_A5069RR4-if00-port0 -> ttyUSB0`。OPNsense 側は `uart0: console (115200,n,8,1)` |
| `/boot/loader.conf.local` | `console="comconsole,vidconsole"`、`comconsole_speed="115200"` の 2 行 |
| ファイルシステム | UFS。`/` は NVMe 上 223G 中 102G 使用、swap 8G。ZFS は使っていない |
| 導入済みの os- プラグイン | os-adguardhome-maxit 1.16、os-c-icap 1.9、os-clamav 1.8.1、os-ddclient 1.28、os-node_exporter 1.2、os-sensei 2.5.1、os-sensei-agent 2.7.3、os-sensei-updater 2.0、os-squid 1.4、os-sunnyvalley 1.5_1、os-tailscale 1.3、os-wol 2.5_3 (全 12 件。CPU マイクロコードのプラグインは無い) |
| pkg の repo | OPNsense (25.7/latest)、SunnyValley、mimugmail (`opn-repo.routerperformance.net`) |
| インタフェース | lan=igc1 `192.168.99.1/24`、opt1=pppoe1 (igc0 の VLAN 7)、opt5=lagg0 (igc2+igc3)、opt4=DMZ VLAN10 `192.168.1.1/24`、opt3=Console VLAN20 `192.168.10.1/24`、opt2=Private VLAN30 `192.168.20.1/24`、opt6=IoT VLAN40 `192.168.40.1/24`、opt7=tailscale0 |
| `config.xml` | 232,426 バイト。`/conf/backup` は 100 件で 2026-03-07〜2026-11-29 (月 2〜43 件)。最終更新者は Zenarmor |

## 2026-12-10 の実機の読み取り結果 (設計で使った値)

| 事項 | 値 |
| --- | --- |
| 版 | OPNsense 26.7.11、FreeBSD 15.1-RELEASE-p8。運用者が Web UI (System: Firmware) で 25.7.11_9 → 26.1.2 → 26.1.11 → 26.7.7 → 26.7.11 と更新した |
| 導入済みの os- プラグイン | os-adguardhome-maxit 1.22 (mimugmail)、os-c-icap、os-clamav、os-ddclient、os-isc-dhcp (OPNsense の repo)、os-node_exporter、os-sensei 2.7.4、os-sensei-agent 2.7.3、os-sensei-updater 2.0 (SunnyValley)、os-squid、os-sunnyvalley、os-tailscale 1.4、os-wol (全 13 件)。os-nut は未導入 |
| 規則 | legacy のフィルタ規則 29 件、legacy の outbound NAT 1 件、MVC 規則 0 件。インタフェースを 1 つだけ持つ floating の legacy 規則は 0 件。`nat/outbound/mode` は `hybrid` |
| pkg の repo | OPNsense と SunnyValley (`os-sunnyvalley` が作る) が有効。mimugmail (`/usr/local/etc/pkg/repos/mimugmail.conf`、手置き、url `https://opn-repo.routerperformance.net/repo/${ABI}`) は `enabled: no` |
| DNS | AdGuard Home が全セグメントの 53 番で応答し、Unbound は 5353 番で待ち受ける (クライアント → AdGuard Home 53 → Unbound 5353) |
| AdGuard Home の設定 | `/usr/local/AdGuardHome/AdGuardHome.yaml` (`config.xml` の外、mode 0600、AdGuard Home の管理者のパスワードハッシュを含む) |

## Research Log

### 26.1・26.7 の変更点 (移行と権限に関わるもの)
- **Context**: 要件 2.1〜2.3。版の更新は運用者が Web UI で済ませた (2026-12-10 の表)。ここには移行と適用に効く変更点だけを残す。
- **Sources Consulted**: `docs.opnsense.org/releases/CE_26.1.html`、`CE_26.7.html`
- **Findings**:
  - 26.1: ISC-DHCP はプラグイン (`os-isc-dhcp`) に移った。Port Forwarding は「Destination NAT」に改名。
  - 26.7: legacy 規則の画面は `os-firewall-legacy` に移り、更新では導入されない。**規則はプラグインの有無に関わらず動き続け、移行補助で移せる。** 26.7.5 で outbound NAT の画面も legacy プラグインへ移った (規則は動き続ける)。
  - 26.7 で利用者管理の権限 `page-system-groupmanager` と `page-system-usermanager-addprivs` が統合された。
- **Implications**: 規則の移行は 26.7.11 で 1 回だけ行う。

### mimugmail の repo と pkg の幻の更新
- **Context**: 要件 3.1 (プラグインの一覧)。AdGuard Home (`os-adguardhome-maxit`) は mimugmail の repo にだけある。
- **Sources Consulted**: 実機の `/usr/local/etc/pkg/repos/*.conf` と pkg 2.8.4 の挙動 (2026-12-10 の実測)、pkg-upgrade(8)。
- **Findings**:
  - mimugmail の repo は `openjdk17`・`jna`・`elasticsearch8` を、SunnyValley の repo (Zenarmor) と同じ名前で配る。
  - mimugmail を有効にしておくと、pkg 2.8.4 は「new package graphite2」を出し続け、autoremove がそれを消す。この幻の更新が Web UI の大版の更新の案内も隠す。graphite2 を手で入れても、幻が freetype2・harfbuzz・png に移るだけだった (実測)。
  - pkg-upgrade(8) の `-r` は指定した repo から「irrespective of the configured enabled status」で取得する。`pkg upgrade -r mimugmail os-adguardhome-maxit` が `enabled: no` のまま動くことを dry-run で確かめた。
  - FreeBSD の ABI が変わる将来の大版の更新の後は、同じコマンドを実行して新しい ABI 用のものを入れる。
- **Implications**: `mimugmail.conf` を `enabled: no` の宣言として `stage_files` で配る。`opnsense_plugins` の `os-adguardhome-maxit` は有無の確認だけにし、ファームウェアの API では入れない。導入と更新は manual-operations に記録した `pkg upgrade -r mimugmail os-adguardhome-maxit` で行う。

### AdGuard Home と Unbound の DNS の構成
- **Context**: 要件 3.1 (host override)、5.1 (控え)。
- **Sources Consulted**: 実機の読み取り (2026-12-10)。
- **Findings**:
  - クライアント → AdGuard Home 53 → Unbound 5353。host override は Unbound の設定で、53 番の答えは AdGuard Home のキャッシュを経る。
  - AdGuard Home の設定は `config.xml` の外の `/usr/local/AdGuardHome/AdGuardHome.yaml` (mode 0600) にあり、AdGuard Home の管理者のパスワードハッシュを含む。`api/core/backup/download/this` には入らない。
- **Implications**: 適用直後の host override の確認は 5353 番の Unbound に直接問い合わせ、53 番を経る確認は AdGuard Home のキャッシュの TTL の後に行う。`AdGuardHome.yaml` は SSH で取り寄せて `config.xml` と同じに扱う。

### legacy 規則から MVC 規則への移行補助
- **Context**: 要件 2.3 / 2.4。
- **Sources Consulted**: `opnsense/core` タグ 26.7.11 の `Firewall/Api/MigrationController.php`、`FilterController.php`、`FilterBaseController.php`、`models/OPNsense/Firewall/{Filter,DNat}.xml`、`service/conf/actions.d/actions_filter.conf`、CE_26.1 / CE_26.7 のリリースノート。
- **Findings**:
  - 移行補助の API: `firewall/migration/download_rules` (legacy 規則を MVC 形式の CSV で出力)、`count_rules`、`flush` (legacy 規則 `filter.rule` を config から削除)。outbound NAT も同じ形 (`download_outbound` / `count_outbound` / `flush_outbound`)。取り込みは `firewall/filter/upload_rules` (CSV)。**変換と取り込みと legacy の削除が別の呼び出しであり、取り込みの後・削除の前に「両方がある」状態を挟める。**
  - CSV の区切りは 26.1.2 で既定がセミコロンに変わり、取り込みはどちらも受ける。26.7.10 で「generate a fallback UUID when empty during export in migration assistant」が入った (26.7.1 の 0 バイト CSV の報告 `#10595` 以降の修正の流れ)。
  - 26.1 の注意:「Single interface from the floating interface will not be considered "floating" in priorities」。floating 規則の評価順が変わりうる。
  - Port Forward (Destination NAT) のモデルは `<mount>/nat/rule+</mount>` で、**legacy の格納場所をそのまま MVC で扱う。移行は要らない。** 「Firewall rule associations are no longer supported」(関連付けで作られた規則は残る)。
  - outbound NAT → source NAT は 26.1.11 で移行ページ、26.7.4 で案内の帯、26.7.5 で outbound の画面が legacy プラグインへ。source NAT はモードが manual か hybrid でないと効かない (26.1.11 の注記)。
  - 26.7.3 で「use new "rlabel" from pfctl for persistent rule identification across reloads」。`pfctl -sr` の出力にラベル・識別子が載る。
- **Implications**:
  - pf の効果の比較は `pfctl -sr` / `pfctl -sn` の出力から `label "…"`、`ridentifier N`、`rlabel "…"` を除いて行単位で正規化し、**インタフェースごとの順序付きの並びと floating 規則の並びが一致すること**を合格条件にする。pf は quick 規則を上から評価するので、同じインタフェースに当たる規則の相対順序だけが効果を決める。
  - 移行は 26.7.11 に上げた後に 1 回だけ行う。26.7 では legacy 規則はプラグイン無しでも動き続けるので、更新と移行を分けられる。

### 26.7 で savepoint が無くなった後の自動の戻し
- **Context**: 要件 4.1。
- **Sources Consulted**: `opnsense/core#10411`、26.1.11 の `FilterBaseController.php` と `scripts/filter/rollback_timer.php`、26.7.11 の `FilterBaseController::applyAction`、`Core/Api/BackupController.php`、`scripts/shell/restore.sh`、`library/OPNsense/Core/Config.php`、`O-X-L/ansible-opnsense` の `plugins/modules/savepoint.py` @latest。
- **Findings**:
  - 26.1 の savepoint: `apply/{revision}` が `filter rollback_timer` を背景で起動し、ロックファイルを **60 秒** 待つ。`cancelRollback` がロックファイルを消さなければ Filter モデルを前の版に戻して `filter reload` する。
  - 26.7.11 の `firewall/filter/apply` は `configd filter reload skip_alias` だけを行う。
  - OPNsense のコンソールの復元 (`restore.sh`) は `cp /conf/backup/<選んだ版> /conf/config.xml` の後に `rc.reload_all` (または再起動) を行う。API の `core/backup/revert_backup` は `Config::restoreBackup` で config を差し替えるだけでサービスを再起動しない (文書にも「no services will be restarted」とある)。
  - collection の `latest` は savepoint モジュールを「常に失敗する」実装に置き換えた。
- **Implications**: 適用の直前に現行の `config.xml` を OPNsense 上に複写し、FreeBSD の `daemon(8)` で「一定秒数の後に複写を `/conf/config.xml` へ戻して `rc.reload_all`」を起動しておき、作業機から新しい接続で管理経路を確かめられたらその処理を止める。26.1 の仕組みと同じ「確認が来なければ戻す」形で、OPNsense に新しいファイルを常駐させない。

### 適用手段: oxlorg.opnsense と Terraform と直接の API 呼び出し
- **Context**: 要件 3.1〜3.5、4.3。ユーザーの決定「terraform を使う場合は import しない」。
- **Sources Consulted**: `O-X-L/ansible-opnsense` (タグ、`latest` の `README.md`、`galaxy.yml`、`plugins/modules/*`、`plugins/module_utils/base/{api,logic}.py`、`main/rule.py`)、Issue #488 / #446 / #466 / #506、`browningluke/terraform-provider-opnsense` (リリース、`docs/resources`、README)。
- **Findings (oxlorg.opnsense)**:
  - Galaxy の最新は 26.1.11 (2026-07-04)。README:「each release of the collection is only compatible with the same OPNsense version」。`latest` の `galaxy.yml` は `version: 26.1.11` のままだが、26.7 向けの修正が積まれている (`#477` savepoint の撤去、`#478` service の 26.7 対応、`nat_source` の 26.7 の破壊的変更 `#433/#446` の解決)。Issue #488 では利用者が 26.1.11 と 26.7.7 の実機で結合テストを流し、修正の取り込み後に 26.7.7 で 181/181 が通ったと報告している (保守者は内容を精査していない旨を返答)。
  - `latest` の先頭は `c7907a15f115915f65ca5db592b6208ba8baa1b1` (2026-12-05)。Issue #466「nat_source: fails on OPNsense 26.1 … static_port … only exists since 26.7」が開いたままであり、`latest` が 26.7 を前提にしていることを示す。
  - 本設計で使うモジュールはすべて `latest` にあり、`supports_check_mode=True`: `rule`、`alias`、`nat_destination` (`latest` のみ)、`nat_source`、`unbound_host`、`package`、`nut`、`user`、`privilege`、`group`、`list`、`reload`。
  - 差分: 基底クラスが `diff.before` / `diff.after` を返す。変更の判定は宣言した項目だけを文字列比較する (`_base_update`)。**宣言に無いオブジェクトは削除しない** (`state: absent` を明示した場合だけ削除)。`rule_purge` は 26.1.11 以降に無い。
  - 照合は `match_fields` (規則は一意な `description` を推奨)。各モジュールは `reload` 引数を持ち、`false` にすると書き込みだけ行い反映しない。
  - HTTP クライアント: `httpx` を `http2=True` で使う (`h2` が要る)。プロキシは環境変数 `HTTPS_PROXY` が `http` か `sock` で始まる場合だけ使う。証明書は `ssl_verify` (既定 true) と `ssl_ca_file`。`firewall` の値が証明書の CN / SAN に含まれている必要がある。
- **Findings (Terraform)**:
  - `browningluke/opnsense` は v0.26.0 (2026-07-31) で v1.0 未満 (スキーマ非安定)。資源は filter / NAT / alias / unbound の override 等はあるが、**プラグインの導入、NUT、OPNsense 上のファイル、利用者・権限は無い**。26.7 への言及は見つからない。
  - import を使わない前提では、既存のエイリアス 1 件・host override 7 件・移行後の規則を Terraform に作らせるには、実機の既存物を先に消して作り直す必要がある (同名のエイリアスは作れない、規則は重複する)。
- **Implications**: Ansible + `oxlorg.opnsense` (`latest` をコミット固定) を採る。Terraform は採らない (理由は Design Decisions)。

### 作業機から OPNsense への到達方式
- **Context**: 要件 1.1、1.3、1.4。
- **Sources Consulted**: 2026-12-10 の実機の pf 規則 (`pfctl -sr`)、作業機からの到達の実測、collection の `base/api.py`。
- **Findings**:
  - 作業機から `192.168.10.1` (Console) には届かない。`192.168.1.1` (DMZ) の 443 と 2222 には tailnet 経由で届く。
  - 届くのは `tailscale0` の規則 `pass in quick on tailscale0 inet from 100.64.0.0/10 to 192.168.1.0/24` が自分宛ての遮断より上にあるため。tailnet 全体が OPNsense の管理の待ち受けに届く。
  - collection は `firewall: 192.168.1.1` へ直接接続する。証明書の SAN に `IP:192.168.1.1` を入れれば名前の照合が成り立つ。
- **Implications**: API も SSH も作業機から tailnet 経由で `192.168.1.1` へ直接つなぐ。console-pi は管理経路にしない。

### API の資格情報と権限
- **Context**: 要件 1.2。
- **Sources Consulted**: 26.7.11 の `models/OPNsense/*/ACL/ACL.xml` (core と `sysutils/nut`)、`Auth/Api/UserController.php`。
- **Findings**:
  - 必要な権限 (26.7 の ACL のキー): `page-filter-api` (`api/firewall/filter/*`)、`page-filter-snat-api` (`api/firewall/source_nat/*`)、`page-firewall-nat-portforward-edit` (`api/firewall/d_nat/*`)、`page-firewall-alias-edit` (`api/firewall/alias/*`)、`page-services-unbound` (`api/unbound/*`)、`page-system-firmware-manualupdate` (`api/core/firmware/*`、プラグインの導入)、`page-nut` (`api/nut/*`)、`page-system-usermanager` (`api/auth/user|group|priv/*`)。
  - `api/auth/user/add_api_key/{username}` で API キーを作れるが、最初のキーは API が無い状態からは作れない。シェルからキーを作るスクリプトは core に無い。
  - ファームウェアの権限はパッケージを任意に入れられ、利用者管理の権限は自分に任意の権限を足せる。**この 2 つを持つ利用者は実質的に管理者と同等。**
  - config の控えの取得 (`api/core/backup/download/this`) は `page-diagnostics-configurationhistory` (`api/core/backup/*`)。この権限は `revert_backup` と `delete_backup` も含む。
- **Implications**: 適用用の利用者は root ではない専用の利用者にするが、権限は管理者と同等になることを記録する。控えの取得は別の利用者 (configurationhistory のみ) に分ける。最初の 1 回 (適用用の利用者と鍵の作成) は Web UI の手作業にする。

### `/etc/rc.conf.local` と `/boot/loader.conf.local`
- **Context**: 要件 3.2。
- **Sources Consulted**: 26.7.11 の `etc/inc/system.inc` (`system_login_configure`)、`etc/rc.loader`、`etc/rc.loader.d/00-banner`、`opnsense/plugins` 26.7.11 と 25.7.11 の `security/tailscale` (rc.conf.d テンプレート、`Settings.xml`、`forms/settings.xml`)、`opnsense/plugins` 26.7.11 の `security/tailscale/src/opnsense/service/conf/actions.d/actions_tailscale.conf`、FreeBSD ports の `sysutils/nut/files/nut.in`。
- **Findings**:
  - `/boot/loader.conf` は `rc.loader` が毎回作り直す。`00-banner` は「please use /boot/loader.conf.local as it is not rewritten」と案内する。GUI の Console 設定 (primary/secondary console、serial speed、USB serial) は `console`、`comconsole_speed`、`boot_serial`、`boot_multicons` を `/boot/loader.conf` に書く。それ以外の loader 変数 (UART のポート指定等) は GUI では表せない。
  - os-tailscale (25.7 の 1.3、26.7 の 1.4) の `disableSNAT` (GUI 表記「Disable SNAT」、advanced) は `/etc/rc.conf.d/tailscaled` に `tailscaled_env="TS_DEBUG_NETSTACK_SUBNETS=0"` を出すだけで、他の引数は変えない。
  - 実機の `/boot/loader.conf.local` は `console="comconsole,vidconsole"` と `comconsole_speed="115200"` の 2 行。**これは GUI の Console 設定 (primary=Serial、secondary=VGA、serial speed=115200) が `system_login_configure` で `/boot/loader.conf` に書く値と同じ** (GUI はこのほか `boot_multicons`・`boot_serial` も書く)。`loader.conf.local` は `loader.conf` の後に読まれるので、現状は GUI の値をこのファイルが上書きしている。
  - os-tailscale (26.7.11 のタグ) の configd の action `restart` は `/usr/local/etc/rc.d/tailscaled restart` を実行する。`configctl tailscale restart` で呼べる。`/etc/rc.conf.local` の環境変数は tailscaled の起動時にしか読まれないので、変えたら再起動が要る。
- **Implications**: 要件 3.2 は 2 ファイルの内容を宣言して適用すると定めているので、SSH でファイルとして配る。2 ファイルとも GUI 設定 (os-tailscale の Disable SNAT、System の Console 設定) で同じ効果を出せることを報告に挙げる。

### `config.xml` の控え
- **Context**: 要件 5.1 / 5.2。
- **Sources Consulted**: 26.7.11 の `Core/Api/BackupController.php`、`manual/backups.html`、console-pi の実機の構成、`roles/mail_backup`。
- **Findings**:
  - `GET api/core/backup/download/this` が `/conf/backup` の最新の世代を返す。
  - console-pi の root は USB 接続の 2.5 インチ HDD (465.8G)。boot 区画 (microSD) は読み取り専用で運用している。
  - pbs から OPNsense の API に届かせるには DMZ に OPNsense の管理 API を開くことになる。console-pi は既に 192.168.10.1:443 へ届く。
  - OPNsense が止まると作業機・console-pi・pbs はいずれも経路を失う (どれも OPNsense を経由する)。宅内の控えは物理的な操作でしか取り出せない。
  - 実機の `config.xml` は 232,426 バイト。`/conf/backup` の 100 件は 2026-03-07〜2026-11-29 に分布し (月 2〜43 件)、最終更新者は Zenarmor。日次で取り寄せて同じ内容を積まない方式なら、1 日 1 世代以下・約 230KB になる。
- **Implications**: 宅内の控えは console-pi が API で取り寄せて HDD に置く (暗号化しない)。宅外への保存は本 spec の範囲外とする。

## Architecture Pattern Evaluation

| Option | Description | Strengths | Risks / Limitations | Notes |
| --- | --- | --- | --- | --- |
| A: Ansible + oxlorg.opnsense (`latest` 固定) | 宣言を group_vars に置き、API は collection、ファイル・時限処理は SSH | 1 つの道具で規則・NAT・エイリアス・Unbound・プラグイン・ファイル・利用者を扱える。`--check --diff` で差分表示。宣言外を消さない | collection の 26.7 対応がリリースされていない | 採用 |
| B: Terraform (browningluke/opnsense) + Ansible | 規則等を Terraform、プラグイン・ファイルを Ansible | plan による差分表示 | import 禁止の下では既存物を消して作り直す必要がある。プラグイン・ファイル・利用者が無く道具が 2 つに割れる。v1.0 未満 | 不採用 |
| C: ansible.builtin.uri で API を直接 | collection を使わず API を直に叩く | 外部依存が無い | 冪等性・差分・照合を自前で書くことになる | 不採用 (製品が備えるものを書き直さない) |

## Design Decisions

### Decision: 適用手段は Ansible + oxlorg.opnsense (`latest` のコミット固定)
- **Context**: 要件 3.1〜3.5、4.3。Terraform を使う場合は import 禁止。
- **Alternatives Considered**:
  1. Terraform — 上表 B
  2. 直接の API 呼び出し — 上表 C
- **Selected Approach**: `ansible/collections/requirements.yml` に git の参照 `https://github.com/O-X-L/ansible-opnsense.git` をコミット `c7907a15f115915f65ca5db592b6208ba8baa1b1` で固定する。Python 依存に `httpx[http2]` を足す。
- **Rationale**: 必要なモジュールがすべてあり、check mode と diff を返し、宣言外を消さない。26.7 対応の修正がこのコミットに入っている。
- **Trade-offs**: リリース前のコードを使う。26.7.11 に対する動作は 2026-12-09 に使い捨ての VM で実測した (照合の指定などの条件付き。design.md の Open Questions)。
- **Follow-up**: collection に 26.7 系の正式なタグが出たらそれへ切り替える。

### Decision: Terraform を採らない
- **Context**: ユーザー原文「terraformを使う場合はすべての設定を再現できるようにするためにimportはしないこと」。
- **Selected Approach**: 採らない。
- **Rationale**: (1) provider にプラグインの導入・ファイル・利用者が無く、要件 3.1 / 3.2 を Terraform だけでは満たせない。Ansible と 2 系統の宣言に割れる。(2) import しない場合、既存のエイリアス・host override・移行後の規則と同名・同内容のものを Terraform が作ろうとして衝突する。避けるには実機の既存物を先に消す必要があり、要件 4.3 (宣言外を消さない) と管理経路の安全 (要件 4) に反する。(3) provider は v1.0 未満でスキーマが安定していない。
- **Trade-offs**: plan の可読性は失うが、`--check --diff` で同等の差分表示を得る。

### Decision: 到達は tailnet 経由の `192.168.1.1` への直接接続
- **Context**: 要件 1.1、1.3、1.4。
- **Alternatives Considered**: console-pi を踏み台にした SOCKS と ProxyJump (経路が 2 段になり、console-pi の障害が管理経路の障害になる)。
- **Selected Approach**: インベントリの `ansible_host: 192.168.1.1`、SSH は 2222 番。API の `firewall` も `192.168.1.1`。
- **Rationale**: 既存の `tailscale0` の規則で既に届く。作業機の追加依存が無く、確認も 1 段で済む。
- **Trade-offs**: tailnet 全体が OPNsense の管理の待ち受けに届く (design.md の Security Considerations)。

### Decision: 自動の戻しは SSH の時限処理で作る
- **Context**: 要件 4.1、4.2。26.7 で savepoint が撤去された。
- **Selected Approach**: 26.1 の savepoint と同じ「確認が無ければ戻す」形。詳細は design.md の `opnsense` role の Commit。戻しの待ち時間は 120 秒 (26.1 の 60 秒に、tailscaled の再起動を待つ 30 秒と新しい接続での確認の分を足した値)。
- **Trade-offs**: 戻しは config 全体 (適用前の `config.xml`) の差し戻しになり、待ち時間中に Zenarmor が書いた変更も巻き戻る。Zenarmor は次の周期で書き直す。

### Decision: 規則の移行は 26.7.11 で 1 回だけ行う
- **Context**: 要件 2.1、2.3。
- **Selected Approach**: 更新済みの 26.7.11 で移行補助を使う。取り込みの前に `opnsense_verify` の基準を取り、apply の後に比べる。
- **Rationale**: 26.7 では legacy 規則がプラグイン無しで動き続ける。移行を 1 回にすると、pf の比較も 1 回で済み、固定コミットの collection が前提にする 26.7 の API だけを相手にできる。
- **Trade-offs**: 26.7 に上がってから移行までの間、legacy 規則は GUI で編集できない (`os-firewall-legacy` を入れない限り)。

## Risks & Mitigations
- collection の未リリース版が 26.7.11 の API と合わない — 初回は check mode で全件の差分が 0 であることを確かめてから適用する。合わない項目は適用前に止まる。
- 移行補助が規則を取りこぼす (#10595 の類) — 取り込みの後・legacy の削除の前に、件数と pf の正規化比較で一致を確かめる。不一致なら削除しない。apply の後の `opnsense_verify` の比較が失敗したら取り込み前の `config.xml` へ戻す。
- mimugmail の repo を有効にすると pkg の幻の更新が戻る — `mimugmail.conf` を `enabled: no` の宣言として配り、AdGuard Home は `-r` で入れる。
- 自動の戻しが Zenarmor の書き換えと衝突する — 戻しは待ち時間中の書き換えを巻き戻すだけで、Zenarmor は自身の周期で書き直す。

## References
- [CE 26.1 release notes](https://docs.opnsense.org/releases/CE_26.1.html) / [CE 26.7 release notes](https://docs.opnsense.org/releases/CE_26.7.html) — 移行と権限に関わる変更点
- [opnsense/core 26.7.11](https://github.com/opnsense/core/tree/26.7.11) — Migration / Filter / DNat / Backup / ACL / restore.sh / system.inc
- [opnsense/core#10411](https://github.com/opnsense/core/pull/10411) — savepoint の撤去
- [opnsense/core 26.1.11 rollback_timer.php](https://github.com/opnsense/core/blob/26.1.11/src/opnsense/scripts/filter/rollback_timer.php) — 旧 savepoint の挙動
- [opnsense/plugins 26.7.11](https://github.com/opnsense/plugins/tree/26.7.11) — `security/tailscale` (`actions_tailscale.conf` の `restart`)
- [O-X-L/ansible-opnsense](https://github.com/O-X-L/ansible-opnsense) — README、`latest` の c7907a15、Issue #488 / #466
- [browningluke/terraform-provider-opnsense](https://github.com/browningluke/terraform-provider-opnsense) — v0.26.0、資源一覧
- [mimugmail repo FreeBSD:15](https://opn-repo.routerperformance.net/repo/FreeBSD:15:amd64/) — `os-adguardhome-maxit 1.22`
- [pkg-upgrade(8)](https://man.freebsd.org/cgi/man.cgi?query=pkg-upgrade&sektion=8) — `-r` は repo の有効・無効に関わらず取得する

### pf の状態の削除と SSH の制御用の接続 (使い捨て VM、26.7.11 / FreeBSD 15.1)
- `pfctl -k <ip>` は送信元が `<ip>` の状態を消す (6 件)。`pfctl -k 0.0.0.0/0 -k <ip>` は宛先が `<ip>` の状態を消す。`pfctl -K <ip>` は状態ではなく source tracking の項目を消す (`pfctl.8`)。
- VM では、SSH のセッションの中で自分の送信元の状態を消してもセッションは切れなかった (状態 0 件のまま通信が続いた)。本番の Console VLAN 経由で同じになるかは未検証。
- `daemon -f /bin/sh -c 'sleep 2; pfctl -k …'` は即座に戻り、その後の新しい接続 (`ControlPath=none`) と、Ansible の `pause` → `meta: reset_connection` → 次のタスクはどちらも成功した。切れる場合にも切れない場合にも成り立つので、design はこの形を採る。

### root の Authorized keys のオプション (使い捨て VM、26.7.11)
- `POST /api/auth/user/set/<root の uuid>` で `restrict,command="cat /usr/local/AdGuardHome/AdGuardHome.yaml" <公開鍵>` を足すと、`/root/.ssh/authorized_keys` に接頭辞が一字一句そのまま書かれた。`rc.reload_all` で作り直した後も残る。
- その鍵での `id; ls /` はファイルの中身だけを返し、ポート転送・PTY・`scp` の別ファイル取得・`sftp` は失敗した。
- 保存の直後は `authorized_keys` がまだ古く、`configctl auth sync user root` の後に更新された (反映の時機はソース未確認)。design では、登録の後に `configctl auth sync user root` を実行し、控えの即時実行で取得できることを確かめる。

### `daemon(8)` の予約の取り消しと掛け直し (使い捨て VM、26.7.11 / FreeBSD 15.1)
- `daemon -f -p <pid ファイル> /bin/sh -c '…'` で掛けた予約を `kill $(cat <pid ファイル>)` で止めると、死ぬのは `sh` だけだった。孫の `sleep` が出力のパイプを開いたまま残るので、監視役の `daemon` も pid ファイルのロックを持ったまま生き残る。直後に同じ pid ファイルで掛け直すと `daemon: process already running` で失敗した (終了コード 3)。この状態で古い子の pid ファイルに `pgrep -F` を使うとエラーを返した (終了コード 3)。
- 監視役の pid (`-P` で書かせたファイル) だけを kill しても、同じく掛け直しに失敗した。
- `/usr/sbin/daemon -f -p /var/run/opnsense-iac-rollback.pid -P /var/run/opnsense-iac-rollback.sup.pid /bin/sh -c '<本体>'` で掛け、`kill -TERM -- -$(cat /var/run/opnsense-iac-rollback.sup.pid)` で監視役のプロセスグループ全体 (`daemon`・`sh`・`sleep`) に送ると、プロセスは 1 つも残らず、2 つの pid ファイルは消え、本体は実行されなかった。同じ pid ファイルですぐに掛け直せて、`pgrep -F /var/run/opnsense-iac-rollback.sup.pid` が新しい pid を返した。
- 取り消さない予約は待ち時間どおりに発火した。予約は掛けた SSH のセッションが終わった後も残った。
- design はこの掛け方と取り消し方を採り、生存の判定は `pgrep -F /var/run/opnsense-iac-rollback.sup.pid` で行う。
- 発火の目印と TERM の無視 (2026-12-10、使い捨て VM、FreeBSD 15.1-RELEASE GENERIC amd64): 本体を `sleep 5; touch <fired>; trap "" TERM; sleep 20; touch <done>` の形にし、取り消しを `pgrep -qF <sup.pid> && [ ! -e <fired> ] && kill -TERM -- -$(cat <sup.pid>)` で行った。発火前 (2 秒後) は TERM が送られ、プロセスと 2 つの pid ファイルが消え、目印は作られなかった。発火後 (8 秒後) は TERM が送られず、本体が最後まで走って `<done>` ができた。発火後にプロセスグループへ直接 TERM を送っても `daemon`・`sh`・`sleep` は 1 つも死なず、`<done>` ができ、`daemon` は子の終了とともに pid ファイルを消して終わった (`sleep` が生き残った理由が `daemon` の中継か無視の継承かは切り分けていない)。取り消しの後、同じ pid ファイルですぐに掛け直せた。
- design は予約の本体に発火の目印と `trap "" TERM` を入れ、取り消しと掛け直しは目印が無いときだけ行う。

### Tailscale の反映と戻し、dnsmasq と Unbound 全般のモジュール (使い捨て VM、26.7.11、2026-12-10)
- `/api/tailscale/service/reconfigure` は同期で tailscaled を止めて起動し直す (応答まで約 11 秒、PID が変わる)。tailnet 経由で呼ぶと呼び出し自体が切れるため、反映は切り離した `configctl template reload OPNsense/Tailscale; configctl tailscale restart` で行う。
- 広告するルートは `tailscaled_up_args` (`tailscale up` の引数) だけに入り、tailscaled のプロセス引数には出ない。設定 API は `settings/set` ではなく `addSubnet`・`setSubnet/<uuid>`。
- `rc.reload_all` (`/usr/local/etc/rc.reload_all`) と `configctl tailscale restart` は `/etc/rc.conf.d/tailscaled` を作り直さない。予約の本体からテンプレートの作り直しを抜くと、`config.xml` は戻っても `--advertise-routes` は適用後の値のまま残った。作り直しを入れると適用前と完全に一致した。
- `/etc/rc.conf.d/` を生成するテンプレート (os-tailscale と os-node_exporter の導入後): Captiveportal、Dnsmasq、Hostdiscovery (`hostwatch`)、IDS、IPFW、Kea、Monit、Netflow、NodeExporter、Nut、Shaper、Syslog、Tailscale。このうち本 spec が宣言するのは Tailscale・NodeExporter・Hostdiscovery・Dnsmasq。
- 固定コミットの `dnsmasq_general`・`dnsmasq_range`・`dnsmasq_option`・`unbound_general` は、check の差分 → 適用 → 2 回目 `changed=0` → check の差分 0 を満たした。
- `dnsmasq_general` と `unbound_general` は、指定しない項目をモジュールの既定値に戻す (`port` や `dhcp_fqdn`、`dns64_prefix` が変わった)。宣言は全項目を書く。
- `interface` には表示名を渡す (`lan` は `Provided interface 'lan' was not found!`、`LAN` は通る)。
- `dnsmasq_range` は `description` だけで照合する。同じ説明なら更新し、別の説明なら追加する。説明が空の範囲が複数あると、`description: ''` は一覧の先頭の範囲を上書きまたは削除する。1 件だけならその 1 件を正しく扱う。
- `port: 0` は `dnsmasq.conf` に `port=0` として出力され、dnsmasq は 67/udp と 547/udp だけを待ち受けた。
- `raw` の set は、同じ値でも毎回 `changed` になる。

### ACL の無い API と config.xml の区分 (26.7.11、2026-12-10)
- `api/firewall/migration/*` と `api/tailscale/authentication/*` は、26.7.11 の core と導入済みのプラグインの `ACL.xml` のどのパターンにも当たらず、`page-all` を持つ利用者でしか呼べない。移行補助は P2 の間だけ `iac` に `page-all` を足して呼ぶ。Tailscale の `loginServer` は Config 経由で扱う。
- Tailscale の広告するルートは `Settings.xml` の `subnets/subnet4` (ArrayField: `subnet`、`description`) で、`searchSubnet`・`addSubnet`・`setSubnet/<uuid>`・`delSubnet` で扱う (`page-tailscale-config` の `api/tailscale/settings/*` に含まれる)。`preAuthKey` と `loginServer` は `Authentication.xml` (`//OPNsense/tailscale/authentication`)。
- 実機の `config.xml` の区分名と子要素の数 (値は読んでいない): `OPNsense/Firewall` の `Category/categories`・`Lvtemplate/templates` は 0 件。`ifgroups`・`staticroutes`・`wireless`・`wol`・`openvpn`・`dhcpdv6`・`syslog`・`OPNsense/DHCRelay`・`OPNsense/radvd` は子要素 0 件。`system/firmware` は `mirror`・`flavour`・`type`・`subscription` が空で、`plugins` (導入済みのプラグインの一覧) と `reboot` を持つ。

### DHCP の実機の状態 (26.7.11、2026-12-14、読み取りのみ)
- `config.xml` の `dhcpd` には `opt2` と `opt6` の 2 区分だけがあり、どちらも `enable=1`。LAN・Console・DMZ に ISC DHCP の設定は無い。67/udp を待ち受けているのは dhcpd だけ。`os-isc-dhcp` を外しても他のセグメントの DHCP は止まらない。
- ISC DHCP の範囲: opt2 は `192.168.20.1`〜`192.168.20.254` (始まりが OPNsense 自身のアドレスと重なる)、opt6 は `192.168.40.3`〜`192.168.40.254`。
- dnsmasq は `enable=0`、`interface=opt2`。範囲は opt2 の `192.168.30.2`〜`192.168.30.254` (説明は空。サブネットが違う古い範囲) の 1 件だけ。
- インタフェースの表示名: opt2 は `Private`、opt6 は `IoT` (lan は `LAN`、opt3 は `Console`、opt4 は `DMZ`)。
