# 手動操作の記録

本 spec (`opnsense-iac`) の外で運用者が手で行った操作の記録。時刻は JST。

## OPNsense の版の更新 (タスク 2.1)

### 経路

実施者は運用者。OPNsense の Web UI (System: Firmware) で行った。実施日は 2026-12-09 22:33 から 2026-12-10 00:51。

| 段 | 経路 | 種別 | 更新ボタンの実行 (監査ログ) | 更新後の版 |
|---|---|---|---|---|
| 0 | os-adguardhome-maxit 1.16 → 1.18 | プラグインの更新 | 2026-12-09 22:34:08 `firmware.update` | OPNsense 25.7.11_9 のまま |
| 1 | 25.7.11_9 → 26.1.2 | 大版 | 2026-12-09 23:29:31 `firmware.upgrade` | 26.1.2 (ABI 26.1) |
| 2 | 26.1.2 → 26.1.11 | 小版 | 2026-12-10 00:00:04 `firmware.update` | 26.1.11_10 (FreeBSD 14.3-RELEASE-p16) |
| 3 | 26.1.11 → 26.7.7 | 大版 | 2026-12-10 00:11:19 `firmware.upgrade` | 26.7.7 (ABI 26.7) |
| 4 | 26.7.7 → 26.7.11 | 小版 | 2026-12-10 00:43:51 `firmware.update` | 26.7.11 (FreeBSD 15.1-RELEASE-p8) |

- 26.7 の大版は 26.7.7 に上がり、続けて小版で 26.7.11 に上がった。26.7.11 は 2026-12-10 時点で最新の版である
- 段 1 と段 3 の大版では、`/usr/local/etc/pkg/repos/mimugmail.conf` の `enabled` を一時的に `no` にして「更新を確認」を押し、大版のアップグレードが表示されてから `yes` に戻して実行ボタンを押した。mimugmail の repo が有効なままだと、openjdk17 の衝突で graphite2 の更新 1 件だけが出て大版が表示されない
  - 段 1: 23:02 ごろ `no` にし、23:28 に `yes` に戻した (控えと `cmp` で同一を確認)
  - 段 3: 00:10 ごろの時点で `enabled: no` になっていた。00:11 に `yes` に戻した
- 現在の `opnsense-version` は `OPNsense 26.7.11 (amd64)`、`uname -r` は `15.1-RELEASE-p8`

### 各段の後の確認

| 段 | 確認の時刻と手段 | 版 | サービスの稼働 | DNS の応答 |
|---|---|---|---|---|
| 1 | 23:41 ごろ。Web UI の API (`/api/core/firmware/info`、`/api/core/service/search`) と作業機からの `dig` | `26.1.2 / 26.1`。os-adguardhome-maxit 1.18、os-sensei 2.7.4、os-tailscale 1.3 | サービス 24 個がすべて起動、停止 0 個 | `dig @192.168.20.1 cloudflare.com A` が `104.16.132.229` ほかを返す。`doubleclick.net` は `0.0.0.0` (AdGuard Home のフィルタが有効) |
| 2 | 00:08 ごろ。console-pi 経由の SSH (OPNsense のシェル) | `opnsense-version` が `OPNsense 26.1.11_10 (amd64)`、`uname -r` が `14.3-RELEASE-p16`、起動時刻 00:05:31。os-tailscale は 1.3 → 1.4 に更新 | AdGuardHome が起動して 53 番を 12 か所で待ち受け。dhcpd、tailscaled、lighttpd、eastpect (Zenarmor)、configd、sshd が起動 | 作業機から `192.168.20.1` に問い合わせて `cloudflare.com` に正しい応答 |
| 3 | 00:26 ごろ。Web UI の API と作業機からの `dig` (console-pi への SSH が切られていたため OPNsense のシェルでは未確認) | `26.7.7 / 26.7 / amd64`。os-sensei 2.7.4、os-sensei-agent 2.7.3、elasticsearch8 8.11.3、openjdk17 17.0.10 (いずれも SunnyValley)、os-adguardhome-maxit 1.18、os-tailscale 1.4 | サービス 24 個がすべて起動、停止 0 個 | `cloudflare.com` に正しい応答、`doubleclick.net` は `0.0.0.0` |
| 4 | 00:52 ごろ。console-pi 経由の SSH | `opnsense-version` が `OPNsense 26.7.11 (amd64)`、`uname -r` が `15.1-RELEASE-p8`、起動時刻 00:49:26。os-adguardhome-maxit 1.22、os-sensei 2.7.4、os-sensei-agent 2.7.3、os-tailscale 1.4。ABI の不一致は 0 件 | AdGuardHome が起動して 53 番を 12 か所で待ち受け。dhcpd、tailscaled、lighttpd、eastpect、configd が起動 | `cloudflare.com` に正しい応答、`doubleclick.net` は `0.0.0.0` |

- 段 1 と段 3 の後、console-pi への SSH が `kex_exchange_identification: read: Connection reset by peer` で切られ、OPNsense のシェルでは確認できなかった (tailnet の経路は生きていた)。段 1 の SSH 不通は 2026-12-09 23:55 ごろの console-pi の再起動で解消した。段 3 の不通は 00:52 の確認までに解消した
- 段 4 の後も、mimugmail repo が有効なため `pkg upgrade -n` は graphite2 の更新 1 件 (1.3.15_2) を示す。26.7.11 の動作には影響しない

### 事前の `config.xml` の退避 (OPNsense の外)

| 段 | 退避 |
|---|---|
| 0 | 無し (プラグインの更新) |
| 1 | 有り。作業機 (OPNsense の外) のダウンロードフォルダの `config-OPNsense.internal-20261209232637.xml` (232,442 バイト、更新日時 2026-12-09 23:26:37)。更新ボタンの実行 23:29:31 の 3 分前 |
| 2 | 無し (運用者に退避した覚えが無く、作業機にもこの段の直前のファイルが無い) |
| 3 | 無し (同上) |
| 4 | 無し (同上) |

OPNsense 内の `/conf/backup/` は各段で自動的に世代が増えるが、OPNsense の外ではない。

## 適用経路の用意 (タスク 2.2、2.3)

2026-12-20 に実施。

### Web GUI の証明書 (2.2)

- System: Trust: Certificates で自己署名の証明書「webgui OPNsense.internal」を作った。CN `OPNsense.internal`、SAN `DNS:OPNsense.internal`・`IP:192.168.1.1`・`IP:192.168.10.1`、RSA-2048、SHA256、有効期間 397 日、種別はサーバー証明書。
- System: Settings: Administration の SSL Certificate をこの証明書に切り替えた。切り替え前は「Web GUI TLS certificate」(2026-10-01 で期限切れ)。
- 証明書 (公開情報) は `ansible/inventory/group_vars/all/main.yml` の `opnsense_webgui_cert_pem` に置いた。
- 確認: 作業機からこの証明書を CA として `https://192.168.1.1/` が検証付きで 200 を返す。切り替え後も Gatus の `opnsense` は成功、Caddy の `opnsense-admin` は証明書を検証しない設定のため影響なし。
- 戻し方: Administration の SSL Certificate を「Web GUI TLS certificate」に切り替える。

### API 用の利用者とキー、root の接続鍵 (2.3)

- 利用者 `iac` (design の 12 権限、admins には入れない) と `config-backup` (`page-diagnostics-configurationhistory` のみ) を作った。パスワードはどちらも無作為な値のまま使わない。
- root の Authorized keys (`config.xml` の `authorizedkeys`) に作業機の接続鍵 (`ANSIBLE_SSH_PRIVATE_KEY` の公開鍵、注記 `opnsense-iac`) を足した。API `POST /api/auth/user/set/<uuid>` で保存した。`/root/.ssh/authorized_keys` への反映 (`auth sync user`) は送る値に `name` が含まれるときだけ走るため、`name` を付けて保存する。
- API キーは root の SSH で OPNsense 上の PHP (`OPNsense\Auth\User` の `apikeys->add()`、Web UI のキー発行と同じ処理) から発行した。キーは OPNsense 上の 0600 の一時ファイルから作業機へ移し、`infisical secrets set --file` で `OPNSENSE_API_KEY`・`OPNSENSE_API_SECRET`・`OPNSENSE_CONFIG_BACKUP_API_KEY`・`OPNSENSE_CONFIG_BACKUP_API_SECRET` として登録した。一時ファイルは OPNsense 側・作業機側とも削除した。値はどこにも表示していない。
- 確認:
  - Infisical に 4 つのキーが名前で揃っている
  - `iac` のキーで `GET /api/core/firmware/status` が 200
  - `config-backup` のキーで `GET /api/core/backup/download/this` が 200、`GET /api/core/firmware/status` が 403
  - 作業機から `192.168.1.1:2222` に root で鍵の SSH が通る
- 戻し方: System: Access: Users で各利用者の API キーを削除する。root の Authorized keys から注記 `opnsense-iac` の行を消して保存する。

## 適用経路と控えの導入 (タスク 8)

2026-12-20 に実施。

- console-pi に `web_terminal` (picocom の追加) と `opnsense_config_backup` を適用した。適用で service は起動しない (timer `*-*-* 03:40:00` のみ)。
- 表示された控え専用の公開鍵 (注記 `opnsense-config-backup`) を、`restrict,command="cat /usr/local/AdGuardHome/AdGuardHome.yaml"` を付けて root の Authorized keys (`config.xml` の `authorizedkeys`) に足した。root の SSH で OPNsense 上の PHP (`OPNsense\Auth\User` のモデルを読み、`authorizedkeys` に 1 行足して検証・保存) から保存し、`configctl auth sync user root` で `/root/.ssh/authorized_keys` に反映した。
- 確認:
  - console-pi で `systemctl start opnsense-config-backup.service` を実行すると、`config.xml` と `AdGuardHome.yaml` の世代が `/var/backups/opnsense-config/` に 0600 でできた。同じ内容での 2 回目は世代が増えなかった
  - 控え専用の鍵では、別のコマンドを指定しても `AdGuardHome.yaml` の内容だけが返り、端末の割り当て (`PTY allocation request failed`) とポート転送 (`administratively prohibited`) は拒まれた
  - 作業機から `playbooks/opnsense.yml --check --diff` の事前確認が通った
- 戻し方: root の Authorized keys から注記 `opnsense-config-backup` の行を消して保存し、`configctl auth sync user root` を実行する。console-pi では `opnsense-config-backup.timer` を止める。

## legacy 規則と outbound NAT の MVC への移行 (タスク 9.2)

2026-12-20 に実施。`playbooks/opnsense_migrate.yml` を export 1 回、apply 2 回で実行した。

- 件数: legacy の規則 29 件、outbound NAT 1 件を MVC へ移した。
- 説明: 空だった規則 26 件と outbound 1 件に付けた。形式は `<インタフェース名> <pass|block> <送信元>→<宛先>[:ポート] [プロトコル]`。既存の説明の 2 件 (規則 131 と 141 が同じ文言) は 141 (block 側) だけ末尾の趣旨を表す文言へ変えて重複を避けた。
- 1 回目の apply は pf の規則の正規化比較で不一致になり、取り込み前へ戻った (`config.xml` のハッシュが取り込み前と一致、legacy 29・1 件のまま、`iac` に `page-all` なし)。原因は pf が無名テーブルに付ける名前 (`<__automatic_<16 進>_<数>>`) が規則の読み込みのたびに変わること。比較のとき名前をテーブルの中身に置き換える形へ直し、使い捨て VM で成功・不一致・戻しを確かめてから 2 回目を実行した。
- 実行前に console-pi で `opnsense-config-backup.service` を実行して控えを取った。
- 結果 (2 回目、所要 約 2 分 40 秒。疎通の確認の基準の取得 28.7 秒、比較 28.1 秒と 26.2 秒):
  - pf の規則 (`-sr`) と NAT (`-sn`) の正規化比較が一致
  - 疎通の確認の比較が全項目一致
  - `config.xml` の `<filter>` の `<rule>` と `<nat><outbound><rule>` が 0 件
  - `iac` に `page-all` なし (API で読み直し)
- 戻し方: 取り込み前の複写は成功時には消える。console-pi の `/var/backups/opnsense-config/` の移行前の世代を Web UI の System: Configuration: Backups で復元する。

## Private・IoT の DHCP の dnsmasq への切り替え (タスク 10)

2026-12-20 に実施。`playbooks/opnsense.yml` を複写を残す指定 (`opnsense_keep_preapply=true`) で適用し、確認の後に複写を消して、別の実行で `os-isc-dhcp` を外した。

- 範囲 (実機の ISC DHCP の値): Private (opt2) は `192.168.20.2`〜`192.168.20.254` (ISC は `192.168.20.1` から。自身のアドレスと重なるため `.2` から)、IoT (opt6) は `192.168.40.3`〜`192.168.40.254`。オプションは各セグメントでゲートウェイ (3) と DNS サーバー (6) にそのセグメントの OPNsense のアドレス。静的割当は無い。dnsmasq に残っていた説明の空の範囲 (`192.168.30.2`〜`192.168.30.254`) は `state: absent` で消した。リース時間は dnsmasq の既定 86400 秒。
- 1 回目の適用は失敗し、複写から戻した。dnsmasq が `failed to bind DHCP server socket: Address already in use` で起動に失敗し、dhcpd が動き続けた。原因は 2 つ: (1) dnsmasq の反映 (手順 3) が ISC の無効化 (手順 3a) より前で、dhcpd が 67/udp を握っていた。(2) 全インタフェースで ISC を無効にすると dhcpd サービスが登録されず、`configctl dhcpd restart` は何もしない。戻した後、`config.xml` が複写と一致し dhcpd が動いていることを確かめた。
- 修正: ISC の無効化の後続処理を `configctl plugins configure dhcp` (無効のとき pid ファイルで dhcpd を止める) に変え、dnsmasq の反映を手順 3a の後へ移して dhcpd が止まったことを確かめてから反映する。使い捨て VM で、適用で dnsmasq が 67/udp を待ち受け dhcpd が止まること、2 回目 `changed=0` を確かめた。
- 2 回目の適用 (本番): dnsmasq が 67/udp を待ち受け dhcpd が止まり、`opnsense_verify.yml` の `dhcp-private`・`dhcp-iot` が `listening` になった。
- リース更新の確認: 移行直後、Private の端末が更新要求 (REQUEST) を送り続けたが応答が無かった。dnsmasq は `dhcp_authoritative: false` だと自分のリースに無い端末の更新に応答しない (ISC dhcpd は authoritative)。`dhcp_authoritative: true` を宣言して適用した後、端末が同じアドレスでリースを取り直した (dnsmasq のリースファイルに Private の端末のリースが出た)。IoT は端末が無いため、リースの実測はしていない。
- `os-isc-dhcp` は別の実行で `state: absent` にして外した。外れたこと (`pkg info -e os-isc-dhcp` が非 0)、dhcpd が動いていないこと、dnsmasq が 67/udp で動き続けることを確かめた。
- 戻し方: dnsmasq を戻すときは console-pi の `/var/backups/opnsense-config/` の移行前の世代 (`config.xml`) を Web UI の System: Configuration: Backups で復元し、`os-isc-dhcp` を System: Firmware: Plugins で入れ直して DHCP: ISC DHCPv4 の Private・IoT を有効にする。

## 本番での受け入れの確認 (タスク 12.1、12.2)

2026-12-21 に実施。

- 12.1 冪等性: `playbooks/opnsense.yml` を 2 回続けて適用した。どちらも `changed=0` (複写・予約・反映は行われない)。
- 12.1 Zenarmor の周期: 実機の `nobody` の crontab に `* * * * * configctl zenarmor periodicals` があり、周期は 1 分 (design の記述と一致)。最後の適用の終了から 2 分以上後に `--check --diff` を実行し、差分 0 (`changed=0`)。適用の前後で `/conf/config.xml` のハッシュと更新時刻は変わらず、Zenarmor が宣言する区分を書き換えていないことも確かめた。
- 12.2 自動の戻し: 実行前に console-pi で `opnsense-config-backup.service` を実行して控えを取った。`interface: opt3` の無効の pass 規則 1 件 (`enabled: false`) を宣言に一時追加し、`opnsense_commit_force_fail=true` で適用した。
  - 手順 3〜3b の所要は 3.9 秒 (120 秒の待ち時間に収まる)。確認の開始から失敗までは約 10 秒。
  - 確認の失敗の後、予約が 120 秒で発火し (`…fired`)、戻しの完了 (`…done`、`…failed` なし) まで 181 秒 (`rc.reload_all` とテンプレートの作り直し、Zenarmor の周期を待つ 65 秒の比較を含む)。
  - 戻した後の `/conf/config.xml` のハッシュが適用前と一致。`core/backup/download/this` (利用者 `config-backup`) の SHA-256 が `/conf/config.xml` と一致 (HTTP 200)。規則 1 件は消えた。
  - 発火した予約は適用前の複写 `/tmp/opnsense-iac-preapply/` を残す。preflight は複写が残っていると止まる設計のため、戻しの原因 (意図した失敗) とハッシュの一致を確かめてから、この複写を消した。その後の `--check --diff` は preflight を通り、差分 0。
  - 一時追加した宣言は実行後に取り除いた (リポジトリに差分なし)。

## Destination NAT の説明の書き換え (タスク 11.1)

2026-12-21 に実施。Destination NAT 4 件 (すべて無効) は説明が同一で、説明を照合キーにする宣言と対応づけられなかった。そのため、実機の説明の末尾に送信元のセグメント名を付けて区別した。

- 実行前に console-pi で `opnsense-config-backup.service` を実行し、4 件の値を `GET /api/firewall/d_nat/get_rule/<uuid>` で控えた。
- `POST /api/firewall/d_nat/set_rule/<uuid>` に `{"rule": {"descr": "…"}}` だけを送った。sequence 100・200・300・400 の順に、末尾が `(lan)`・`(opt2)`・`(opt3)`・`(opt4)` になる。前後の値を比べ、変わったのは `descr` だけだった。規則は無効なので、反映 (`apply`) は行っていない。
- `opnsense_dnat_rules` に 4 件を宣言し、`--check --diff` で OPNsense の差分 0、未分類の区分 0 件、宣言外の規則・エイリアス・host override・ルート 0 件を確かめた。続く適用でも OPNsense の変更は 0 件だった。
- 戻すときは、同じ API で `descr` を「トラフィックをプロキシにリダイレクト」に戻し、宣言を `[]` にする。

## OPNsense の版の更新 26.7.11 → 26.7.11p3 (spec mgmt-ui-public-certs)

実施日は 2026-12-21。os-acme-client の導入が「Installation out of date. The update to opnsense-26.7.11p3 is required.」で拒否されたため、firmware の API で行った。

| 項目 | 内容 |
|---|---|
| 経路 | `POST /api/core/firmware/check` で更新情報を取得 (12:52) し、`POST /api/core/firmware/update` で適用。`pkg` は更新に使っていない |
| 種別 | 小版。大版・base・kernel の更新と再起動は無し (`needs_reboot` は 0) |
| 更新の内容 | 22 件: opnsense 26.7.11p3、opnsense-update 26.7.11_3、os-sensei 2.7.5 (Zenarmor)、suricata 8.0.9、unbound 1.26.3、vectorscan 5.4.14_1、php85 一式 16 件 (8.5.13_1 → 8.5.14)。削除は 0 件 |
| 更新前の備え | OPNsense 上の `/root/pkg-pre-26.7.11p3/` に更新前の版を `pkg create` で控えた。config.xml を作業機に控えた |

### 更新後の確認

- `opnsense-version` が `OPNsense 26.7.11p3 (amd64)`。`firmware check` の後の状態は `none` (更新 0 件)
- サービスの一覧が更新前と同一。unbound・AdGuardHome・tailscaled・eastpect・lighttpd が起動
- 経路表が更新前と同一。Web GUI は HTTP 200
- Unbound (`@192.168.1.1`)、console-pi と作業機 (tailnet) からの名前解決が更新前と同じ
- console-pi から外部サイトへの HTTPS が更新前と同じ結果 (主要 5 サイトで HTTP ステータスが一致)
- Zenarmor の例外 DB (`exceptions.db`) のハッシュが更新前と一致し、Cloudflare の whitelist が残っている
- 更新で稼働中の unbound の pid は変わらない。新しい版の unbound は次の再起動から使われる
