# Gap Analysis: opnsense-iac

要件 (未承認の初版、7 要件 / 34 受入基準) と既存資産との差分を整理する。読んだのは次の 3 つ。

- `origin/main` のコードベースと steering
- 2026-11-29 の OPNsense 読み取り調査の結果 (要件の Introduction と同じもの)
- 一次情報: Ansible Galaxy / GitHub `O-X-L/ansible-opnsense`、`opnsense/core`、`opnsense/plugins`、docs.opnsense.org、Proxmox VE と `bpg/proxmox` のドキュメント

設計判断は行わない。選択肢と、設計フェーズへ持ち越す調査項目までを示す。一次情報で確かめていない事項には「要調査」と付ける。

## 1. 現状の把握

### 1.1 OPNsense に関わる既存資産

| 資産 | 位置 | 現状 |
| --- | --- | --- |
| OPNsense の API 資格情報の変数 | `ansible/inventory/group_vars/all/main.yml` (`opnsense_api_key` / `opnsense_api_secret` ← `OPNSENSE_API_KEY` / `OPNSENSE_API_SECRET`)、`group_vars/all/vault.yml.example` | 宣言だけがある。消費者として挙げられている `playbooks/wol.yml` は存在しない (`admin-plane-rebuild` の 5.1〜5.3 は見送り)。実機の API キーも 0 件 |
| Console 側の到達手段 | `group_vars/console/main.yml` の `console_proxy_targets` (`opnsense-admin` → `https://192.168.10.1:443`、`tls_insecure: true`) と `web_terminal_targets` (`opnsense-terminal` → `192.168.10.1:2222`) | Web UI はブラウザ用に Caddy で中継している。SSH は ttyd 用の鍵 (`CONSOLE_WEB_TERMINAL_SSH_PRIVATE_KEY`、console-pi 上の `/etc/web-terminal/id_ed25519`) で接続できる |
| OPNsense の外形監視 | `gatus_endpoints` の `opnsense` (`https://192.168.10.1/`) と `kanidm-ldaps-dns` (host override の解決) | Gatus から Discord へ通知する |
| 証明書の期限監視 | `host_health_cert_checks` の `opnsense-admin` (`192.168.10.1:443`) | 実装済み |
| host override に依存する宣言 | `vps_proxy/defaults/main.yml:132`、`mailserver/defaults/main.yml:82-89`、`terraform/cloudflare_dns.tf:112` | ldaps.kanidm の解決を担う host override を「コード管理外」としてコメントで参照している |
| Tailscale まわりの手作業設定 | steering `tech.md` の Tailscale 節 | `/etc/rc.conf.local` の `TS_DEBUG_NETSTACK_SUBNETS=0` と、送信元 `100.64.0.0/10` の pass 規則。これは legacy 規則 29 件の 1 つで、`(tailscale0:network)` が `/32` にしか展開されない罠も記録済み |
| 構成図 | `README.md` の mermaid | UPS (APC Smart-UPS 750) の USB は OPNsense に、電源は ONU / OPNsense / L2 スイッチ / hp-z440 / n100 / 管理用 PC に繋がる。console-pi は図に無い |

OPNsense はインベントリに無く、Ansible / Terraform のどちらにも OPNsense を対象とする role / module / collection は無い。

### 1.2 再利用候補になる既存の仕組み

| 仕組み | 位置 | 本 spec との関係 |
| --- | --- | --- |
| Infisical からの供給 | 右辺だけ `lookup('env', ...)` にする規約 (`structure.md`)、`infisical run` 経由の適用 (`tech.md`) | API 資格情報と NUT の監視用パスワードはこの形に乗る。既存キー `OPNSENSE_API_KEY` / `OPNSENSE_API_SECRET` の名前をそのまま使える |
| collection の宣言 | `ansible/collections/requirements.yml` (バージョン範囲で宣言)、`ansible.cfg` の `collections_path = ./collections` | `oxlorg.opnsense` は未宣言 |
| Python 依存 | `pyproject.toml` (`ansible>=10.7.0` 等)、`uv.lock` | `oxlorg.opnsense` が要る `httpx` は未宣言。SOCKS 経由で使う場合は SOCKS 対応の追加依存も要る (要調査: httpx の extras 名) |
| 通知: systemd の失敗 | `roles/systemd_failure_notify` (`notify-failure@.service` → `PORTFOLIO_DISCORD_WEBHOOK_URL`)。本文は `[INFRA]` 接頭辞、journal は載せない | Linux ホストで NUT の事象を通知する受け口にできる。対象ユニットに `OnFailure=` を足すだけで使える |
| 通知: 外形監視 | `roles/gatus` (console-pi、custom alert → 同じ Discord webhook) | HTTP / DNS / TCP の外形は見られる。NUT プロトコルの値 (`ups.status`) を解釈する手段は確認できていない (要調査) |
| 通知: 資源監視 | `roles/beszel_hub` / `beszel_agent` / `beszel_alerts` | 対象は Linux の x86_64 / aarch64 だけ。FreeBSD の OPNsense には agent を置いていない。UPS の状態を扱う機能があるかは要調査 |
| 閾値監視 | `roles/host_health` (systemd timer + `OnFailure`) | 「定期検査 → 失敗で通知」の型。NUT クライアントとの通信断の検査をこの型で足せる |
| 退避: 取り寄せ型 | `roles/mail_backup` (pbs が SSH で取り寄せる。強制コマンド付きの鍵、検証、世代保持、`OnFailure` 通知) | `config.xml` の定期退避に使える型。ただし退避先の pbs は OPNsense の内側にある |
| 退避: PBS | `roles/pbs`、`host_vars/pbs/main.yml` | ゲスト単位の vzdump。OPNsense は物理機なので対象外 |
| Proxmox ノードへの適用 | `playbooks/proxmox_unattended_upgrades.yml` (`hosts: proxmox_nodes`)、`roles/proxmox_backup` (API) | NUT クライアントの role は無い。`proxmox_nodes` グループと root 接続の前例は使える |
| 宣言と実機の乖離の検出 | `scripts/check_*_drift.py` + pytest。CI は `check_host_address_drift.py` だけを実行 | 要件 3.4 (差分の表示) を Ansible の `--check --diff` 以外で満たす場合の前例 |
| 管理経路を失わない適用の前例 | `roles/console_firewall` (validate によるドライラン、`async` + `wait_for_connection`)、`vps_proxy` の host firewall | 要件 4.1 の考え方の前例。ただし Linux の iptables の話で、OPNsense には流用できない |
| known_hosts の更新 | `playbooks/refresh_known_hosts.yml` (`hosts: target_hosts`、制御機から `ssh-keyscan <ansible_host>`) | ポート指定も踏み台も扱わない。OPNsense (`192.168.10.1:2222`、作業機から直接届かない) には使えない |

### 1.3 規約と制約

- `target_hosts` に入れたホストには `ssh_authorized_keys`・`beszel_agent`・`refresh_known_hosts` などの Linux 前提の play が当たる。OPNsense を載せるなら `target_hosts` の外の独立したグループにする必要がある。
- インベントリのホスト名は kebab-case、role / playbook は snake_case (`structure.md`)。
- `site.yml` は日常適用の入口。適用時期の違うもの (`k3s.yml` 等) は意図して入れていない。OPNsense の適用をどちらに置くかは設計で決める。
- 公開リポジトリなので、`config.xml` の実体 (パスワードハッシュ・鍵・PPPoE 資格情報を含む) はリポジトリに置けない。
- 退避の暗号化は「原本と同じ場所の退避は暗号化しない、宅外だけ暗号化する」という既存の方針がある。要件 7.2 の書き方と一致する。

## 2. 一次情報で確かめた外部の事実

### 2.1 `oxlorg.opnsense` collection

| 事項 | 内容 | 出典 |
| --- | --- | --- |
| リリース | Galaxy の最新は **26.1.11**。GitHub のタグは `26.1.11`、`25.7.8`、`25.7.7`、`25.7.3`、`1.2.x`。既定ブランチ `latest` に未リリースの変更が積まれている (最終コミット 2026-12-05) | Galaxy API、`gh api repos/O-X-L/ansible-opnsense/tags` |
| 版の対応 | 「Currently, these modules have no multi-version support!」「each release of the collection is only compatible with the same OPNsense version!」 | README、`ansible-opnsense.oxl.app/usage/2_basic.html` |
| 実行場所 | `connection: local`。モジュールは制御機で動き、`firewall` (アドレス) と `api_port` で API に接続する | 同上 |
| プロキシ | 環境変数 `HTTPS_PROXY` を読み、`http` か `sock` で始まる値だけを使う (`httpx.Client` に渡す) | `plugins/module_utils/base/api.py` @26.1.11 |
| 証明書 | `ssl_verify` と `ssl_ca_file` がある。`firewall` の値は証明書の CN / SAN に含まれている必要がある | `plugins/module_utils/defaults/main.py` @26.1.11 |
| `rule` | MVC の filter 規則が対象 (`API_MOD=firewall`、`API_CONT=filter`、`filter.rules.rule`)。照合は `match_fields` で行い、一意な `description` が推奨されている。インタフェースは `opt1` 形式の内部名で指定する。legacy 規則は扱えない | `plugins/module_utils/main/rule.py` @26.1.11、モジュール文書 |
| `rule_purge` | 25.7.8 にはあるが、26.1.11 と `latest` には無い | モジュール一覧の比較 |
| `savepoint` | 26.1.11 では `create` / `apply` / `revert` / `cancel_rollback` (controller は `filter` / `source_nat` / `one_to_one`)。`latest` では常に失敗するモジュールに置き換わり、「OPNsense 26.7 dropped the firewall savepoint API ... without a replacement」と案内される | `plugins/modules/savepoint.py` @26.1.11 / @latest |
| NAT | `nat_source` と `nat_one_to_one` は 26.1.11 にある。**`nat_destination` (port forward) は `latest` にだけあり、26.1.11 には無い** | モジュール一覧の比較 |
| `alias` / `unbound_host` / `package` | 26.1.11 にある (stable) | 同上 |
| `nut` | 26.1.11 にある。引数は `mode` (`standalone` / `netclient`)、`name`、`listen`、`admin_password`、`monitor_password`、ドライバごとの `*_enable` / `*_args` (`usbhid` を含む) | `plugins/modules/nut.py` @26.1.11 |
| `tunable` | `latest` にだけある (2026-12-05 追加) | コミット履歴 |
| `snapshot` | 26.1.11 にある (用途の詳細は未読、要調査) | モジュール一覧 |

### 2.2 OPNsense 本体

| 事項 | 内容 | 出典 |
| --- | --- | --- |
| 26.1 (2026-01-28) | 「Introduce a new consistent rules GUI using MVC/API (formerly known as "Automation")」。**MVC 規則の API は 26.1 で新設されたものではなく、従来の "Automation" 規則が新しい規則画面に昇格した**。移行ページあり。Port Forwarding は "Destination NAT" に改名。26.1.11 で outbound NAT → source NAT の移行ページを追加。ISC-DHCP はプラグインへ移り、更新時は自動で導入される | docs.opnsense.org `releases/CE_26.1.html` |
| 26.7 (2026-07-15) | 規則は MVC/API が既定。legacy 規則の画面は `os-firewall-legacy` プラグインへ移った (「All rules will continue to work regardless of the plugin being installed or not」)。26.7.5 で outbound NAT の画面も legacy プラグインへ移った。最新は 26.7.11 (2026-12-08) | `releases/CE_26.7.html` |
| savepoint の撤去 | `opnsense/core` PR #10411「Firewall: Rules: Remove safepoint actions」(2026-06-18 マージ) で `savepoint` / `revert` / `cancelRollback` と `apply` の rollback が無くなった | GitHub `opnsense/core#10411` |
| 移行補助の不具合報告 | 26.7.1 で、legacy 規則 47 件を検出したのに CSV が 0 バイトになった報告がある | `opnsense/core#10595` (中身は未精読) |
| 構成の退避 API | `core/backup` に `backups`、`download` (`$host`, `$backup`)、`diff`、`revert_backup`、`delete_backup`、`providers` がある | `development/api/core/core.html` |
| 外部への退避 | Nextcloud、Git (変更履歴)、SFTP (`os-sftp-backup`。任意の Encrypt Password あり) が文書化されている | `manual/backups.html`、`manual/sftp-backup.html` |

### 2.3 `os-nut` プラグイン (opnsense/plugins の `sysutils/nut`、PLUGIN_VERSION 1.9 rev 1。リポジトリにある 1.9_1 と一致)

| 事項 | 内容 |
| --- | --- |
| モード | `standalone` と `netclient` の 2 つだけ。`standalone` で `listen` に非 loopback のアドレスを入れると `upsd.conf` の `LISTEN <addr> 3493` になり、ネットワーク越しに参照を受けられる |
| 利用者 | `upsd.users` の生成元は `admin` (`actions=set`, `instcmds=all`) と `monuser` (`upsmon master`) の 2 つに固定されている。**遠隔のクライアント向けの secondary 権限の利用者を GUI / API から足す手段は無い。**クライアントが `monuser` で接続すると primary と同じ権限・同じパスワードを共有する |
| `upsmon.conf` | `MONITOR ... monuser ... master`、`SHUTDOWNCMD "/usr/local/etc/rc.halt"`、`POWERDOWNFLAG /etc/killpower` だけが出力される。**`NOTIFYCMD` / `NOTIFYFLAG` / `FINALDELAY` / `HOSTSYNC` を設定する手段は無い** |
| `ups.conf` | `usbhid` を有効にすると `driver=usbhid-ups` に `usbhid.args` の各行を足す。`override.battery.charge.low` などのドライバ引数はここから渡せる (NUT 側でこの機種に効くかは要調査) |
| 接続元の制限 | テンプレートに接続元を絞る設定は無い。制限するならフィルタ規則で行う |

### 2.4 Proxmox VE / Terraform

| 事項 | 内容 | 出典 |
| --- | --- | --- |
| ホスト停止時のゲスト | Start/Shutdown order の逆順で停止する。Shutdown timeout は既定 180 秒で、過ぎると強制停止。順序は同一ホスト内でしか効かない (クラスタ全体では効かない) | `pve-docs/qm.1.html` "Automatic Start and Shutdown of Virtual Machines" |
| 起動時の自動起動 | `bpg/proxmox` v0.111.1 (lock 済みの版) の VM `on_boot`、LXC `start_on_boot` はどちらも既定 `true`。`terraform/modules/{vm,container}` はこれらも `startup` も指定していない | provider の docs @v0.111.1、`terraform/modules/*/main.tf` |

## 3. 要件と資産の対応

凡例: **既存** = 既存資産で賄える / **Missing** = 新規に要る / **Unknown** = 要調査 / **Constraint** = 既存の制約や外部事実が条件を付ける

### 要件 1: 作業機からの適用経路と資格情報

| AC | 対応 | 内容 |
| --- | --- | --- |
| 1.1 | Missing / Constraint | OPNsense はインベントリに無い。`target_hosts` の外に新グループが要る (1.3 節)。API は `connection: local` で作業機から叩くため、作業機 → 192.168.10.1:443 の経路を console-pi 経由で作る必要がある (選択肢は 4.1 節)。SSH は ProxyJump で成立しうるが、`refresh_known_hosts.yml` はそのままでは使えない |
| 1.2 | 既存 (変数) / Missing (実体) | 変数とキー名は宣言済み (`OPNSENSE_API_KEY` / `OPNSENSE_API_SECRET`)。root 以外の利用者・特権グループ・API キーの発行は実機で 0 件。最初の 1 件は API が無い状態から作るので、手作業 (Web UI) か SSH 経由になる (要調査: 発行を宣言に含められるか。collection には `user` / `group` / `privilege` モジュールがあるが、最初のキーは API で作れない) |
| 1.3 | Constraint | 作業機 + tailnet + console-pi + Infisical (SaaS) で閉じ、Gitea / NetBox / k3s を通らない。Infisical は外部 SaaS で、OPNsense が落ちても作業機から届く (作業機自身の回線による) |
| 1.4 | Constraint | 方針どおり、Console セグメントを tailnet に広告せずに console-pi で中継する。console-pi の待受を tailnet に開かない場合 (`console_inbound_allow` は今 22/tcp だけ) は SSH 越しの中継になる |
| 1.5 | Missing | 区間ごとの事前の疎通確認 (tailnet → console-pi、console-pi → API、API の認証) を最初に置く仕組みが要る。前例は `console_firewall` の検査型 |

### 要件 2: 26.x 系への更新と規則の MVC 形式への移行

| AC | 対応 | 内容 |
| --- | --- | --- |
| 2.1 | Constraint / Unknown | 要件の前提「MVC 規則の API は 26.1 で追加」は 2.2 節の一次情報と合わない (Automation 規則の API は 25.7 にもある。collection 25.7.8 に `rule` がある)。26.1 か 26.7 かで条件が変わる (4.2 節)。25.7 から 26.7 へ直接上がれるか、26.1 を経由する必要があるかは要調査 |
| 2.2 | 既存 (確認先) / Missing (手順) | 確認先として使えるもの: Gatus の `opnsense` / `kanidm-ldaps-dns`、`admin-plane-rebuild` の manual-operations §6・§7・§16 に記録された到達性検証の観点。外部への退避は `core/backup/download` で取れる。更新後の疎通確認の一覧は未整備 |
| 2.3 | Missing / Unknown | 移行前後の pf の効果の比較手段が無い。`pfctl -sr` の比較は SSH で取れるが、移行補助は規則を MVC 側へ作り直すので、ラベルや並びが変わる (比較の正規化の仕方は要調査)。floating 規則・インタフェースグループ・自動生成の規則の扱いも要調査 |
| 2.4 | Missing | 29 件中 25 件は説明が空欄。`rule` モジュールは `match_fields` に説明を使うことを推奨しており、一意な説明の付与は宣言化の前提になる |
| 2.5 | 既存 (API) / Missing (手順) | `core/backup/revert_backup` と OPNsense 内の `/conf/backup` がある。ただし版の更新そのものは `config.xml` を戻しても元に戻らない。版を戻す手段 (再インストール + 構成の復元) は要調査 |

### 要件 3: 設定の宣言化

| AC | 対応 | 内容 |
| --- | --- | --- |
| 3.1 規則 | Constraint | `rule` / `rule_multi` は MVC 規則だけを扱う。移行 (要件 2) が先に要る |
| 3.1 NAT | Constraint | port forward 4 件 (すべて無効) を宣言する `nat_destination` は **リリース済みの collection に無い** (`latest` だけ)。outbound hybrid 1 件を `nat_source` で扱うには source NAT への移行が要る (26.1.11 で移行ページ、26.7.5 で outbound 画面は legacy 側へ) |
| 3.1 エイリアス / host override / プラグイン | 既存 (外部) | `alias`、`unbound_host`、`package` で扱える。host override は 7 件 (Unbound 5353。53 は AdGuard Home)。宣言化すると、1.1 節のコメント (「コード管理外」) 3 箇所の記述と食い違う |
| 3.2 | Missing / Unknown | GUI 管理外の 2 ファイルは SSH で配る (ansible の `copy` / `template`)。OPNsense 上の Python のパスと、Ansible がそのまま動くかは要調査。`/boot/loader.conf.local` の中身 (シリアルコンソール) は、Web UI の System > Settings > Administration の Console 設定で代わりに表せるかもしれない (要調査)。`/etc/rc.conf.local` を `os-tailscale` の設定項目で表せるかも要調査 |
| 3.3 | Constraint | モジュールは照合 (`match_fields`) の結果で冪等になる。照合に使う項目を変えると新しい規則とみなされる。`package` / `nut` の冪等性は要調査 |
| 3.4 | 既存 (外部) / Unknown | `nut` などは `supports_check_mode=True`。全モジュールの `--check --diff` 対応は要調査。前例として `scripts/check_*_drift.py` 型の独立した差分検出もある |
| 3.5 | Constraint | API のモジュールは MVC モデルの該当部分だけを読むので、Zenarmor による `config.xml` の書き換え (cron、netmap 系 tunable) は差分に出ない見込み。tunable を宣言の対象に含める場合 (`tunable` は `latest` だけ) と、`config.xml` 全体を比べる場合 (退避の比較など) は差分に出る |
| 3.6 | 既存 | Infisical と `lookup('env')` の規約で満たせる |

### 要件 4: 適用時の安全

| AC | 対応 | 内容 |
| --- | --- | --- |
| 4.1 | Constraint (重大) | 自動で戻す仕組みとして使えるのは 26.1 までの savepoint API (`savepoint` モジュール 26.1.11)。**26.7 では API ごと撤去されていて、代わりは無い**。26.7 を選ぶ場合は自前の仕組みが要る (例: 適用前に退避の版を記録し、一定時間内に解除されなければ OPNsense 上で `revert_backup` 相当を実行する時限ジョブ。実現手段は要調査) |
| 4.2 | Unknown | モジュールは 1 件ずつ API に書き、`reload` で反映する。途中で失敗したときに、書き込み済みで未反映の変更をどう扱うか (破棄するか) は要調査 |
| 4.3 | 既存 (外部) / Constraint | モジュールは宣言に無いものを消さない (`state: absent` を明示した場合だけ消す)。全体を消す `rule_purge` は 26.1.11 から無い。`alias_purge` は残っている |

### 要件 5: UPS 連動の停止

| AC | 対応 | 内容 |
| --- | --- | --- |
| 5.1 | 既存 (外部) | `os-nut` 1.9_1 (未導入) + `nut` モジュール (`usbhid_enable`)。UPS `051d:0003` は `usbhid-ups` の対象 (実機での認識は要確認) |
| 5.2 | Constraint | `listen` で待受アドレス (DMZ の 192.168.1.1) は絞れるが、接続元を絞る設定は os-nut に無い。フィルタ規則で 3493/tcp の送信元を限定する必要があり、要件 3 (MVC 規則) が先に要る。クライアントは `monuser` (primary 権限) を共有する (2.3 節) |
| 5.3 | Constraint / Unknown | 閾値は UPS の LB (low battery) で判断する。`usbhid.args` 経由の `override.battery.charge.low` / `override.battery.runtime.low` で決められる見込み (要調査)。OPNsense を最後に止めるのは NUT の primary の標準の挙動 (secondary の切断を待ってから停止する) に頼れる見込みだが、待ち時間 (`HOSTSYNC`) は os-nut で変えられない |
| 5.4 | 既存 (PVE) / Missing | PVE はホスト停止時にゲストを逆順で止める (既定 180 秒)。NUT クライアントの role は無い (Debian 13 の `nut-client` を新規に導入する)。ホストをまたぐ依存 (nas の NFS は hp-z440 上、利用側の gitea・k3s は n100 上にもある) は PVE の順序指定では表せない |
| 5.5 | Missing | 実測が要る。UPS の残り時間 (負荷は README の 6 機器)、各ホストの停止所要時間 (ゲストの数 × 最大 180 秒) |
| 5.6 | 既存 (一部) / Missing | Terraform 管理下のゲストは `on_boot` 既定 `true`。Terraform 管理外のゲスト (105 / 108 / 110 等) の設定は未確認。物理機 (n100、hp-z440、OPNsense の N150 機、console-pi) の「通電で起動」は BIOS 設定で、手作業の記録になる。NUT の `POWERDOWNFLAG` による UPS の出力断と復電後の再投入が `/usr/local/etc/rc.halt` の経路で行われるかは要調査 |
| 5.7 | Missing | 停止対象の一覧の宣言は無い。既存の型は `beszel_systems` / `pbs_backup_targets` のような group_vars の一覧 |

### 要件 6: 電源イベントの通知

| AC | 対応 | 内容 |
| --- | --- | --- |
| 6.1 | Constraint | OPNsense 側の `upsmon` は `NOTIFYCMD` を持てない (2.3 節)。通知の担い手は NUT クライアント側 (Linux の `upsmon` の `NOTIFYCMD` / `upssched`) か、別の監視主体になる |
| 6.2 | Missing / Constraint | クライアント側の `upsmon` は、サーバーとの通信断 (`COMMBAD` / `NOCOMM`) を自分で検知できる。サーバーと UPS の間の断 (ドライバの data stale) がクライアントの `COMMBAD` として現れるかは NUT の仕様として要確認 |
| 6.3 | 既存 | 通知先は `PORTFOLIO_DISCORD_WEBHOOK_URL` (`systemd_failure_notify` / `gatus` / `beszel_hub` が共有)。停電中は ONU と OPNsense が UPS で動いている間だけ届く |

### 要件 7: 全滅時の復旧

| AC | 対応 | 内容 |
| --- | --- | --- |
| 7.1 | Missing | `config.xml` の外部の控えは無い。取得手段は API (`core/backup/download`)、SSH、OPNsense からの送り出し (`os-sftp-backup` 等)。置き場所の候補は 4.3 節 |
| 7.2 | Constraint | 宅外の複製先は `backup-durability-and-alerting` の要件 2 (既存の外部の記憶領域、上限 4 TB、提供元が読めない形) の対象で、まだ実装されていない |
| 7.3 | Missing | 手順書が無い。`admin-plane-rebuild` の manual-operations は OPNsense 側の構成の記録を持たない |
| 7.4 / 7.5 | Constraint / Unknown | USB シリアルケーブルの接続先の記録がリポジトリ内で食い違っている (5 節 D-1)。復旧手順は、ケーブルを繋いだ機器を物理的に操作できることを前提にする |

## 4. 実装の方針の選択肢

### 4.1 適用経路 (要件 1)

| 案 | 仕組み | 利点 | 欠点 |
| --- | --- | --- | --- |
| P-1: SSH の SOCKS 中継 | 作業機で `ssh -D` (console-pi へ) を張り、`HTTPS_PROXY=socks5h://...` で collection を動かす。SSH は ProxyJump | collection の `HTTPS_PROXY` 対応 (2.1 節) をそのまま使える。`firewall: 192.168.10.1` のままで証明書の CN / SAN 照合が成り立つ。console-pi の構成を変えない | 作業機に SOCKS 対応の Python 依存が要る (要調査)。中継の張り外しを playbook の外か前段で管理することになる |
| P-2: SSH のポート転送 | `ssh -L <local>:192.168.10.1:443` で転送し、`firewall: 127.0.0.1` + `api_port` で接続する | 追加の依存が無い | 証明書の名前が合わないため、`ssl_verify` を切るか、証明書に名前を足す必要がある。転送の張り外しは P-1 と同じ |
| P-3: console-pi 上で実行 | API のタスクを `delegate_to: console-pi` で動かす (`connection: local` を使わない) | 作業機の経路が既存の SSH だけで済む | console-pi に `httpx` と collection の実行環境を足す。console-pi の構成は `admin-plane-rebuild` の宣言が正なので差分が要る。モジュールが委譲先で動くかは要調査 |
| P-4: 既存の Caddy の中継を使う | `opnsense-admin` (Caddy 8081) を API にも使う | 既に動いている | tailnet からの個別サービス公開は撤去済み (manual-operations §13)。外部経路の `osr.fickledev.com` は Cloudflare Access を通るので、API クライアントには向かず、Cloudflare への依存も増える |

SSH 側は ProxyJump (`ansible_ssh_common_args` または `ansible_ssh_extra_args`) で共通に成り立つ。OPNsense 側の SSH の利用者 (root のままか) と、作業機の鍵 (`ANSIBLE_SSH_PRIVATE_KEY`) を OPNsense の `authorizedkeys` に載せる方法 (Web UI の利用者設定と `~/.ssh/authorized_keys` のどちらを正とするか) は要調査。

### 4.2 版と移行の順序 (要件 2・3・4)

| 案 | 内容 | 利点 | 欠点 |
| --- | --- | --- | --- |
| V-1: 26.1 系で止める | 26.1.x に上げ、collection 26.1.11 を使う | リリース済みの collection と savepoint (要件 4.1) が揃う | 26.7 が出ているので 26.1 系の保守期限は要調査。`nat_destination` が無い。後で 26.7 に上げると savepoint を失い、collection の更新も必要になる |
| V-2: 26.7 系まで上げる | 26.7.x に上げる | MVC が既定で、上流の向きと一致する | 対応する collection のリリースが無い (`latest` ブランチを固定して使うことになる)。savepoint が無いので要件 4.1 は自前で作る。移行補助の不具合報告 (#10595) がある |
| V-3: 25.7 のまま MVC 規則だけ先に足す | 25.7 で Automation 規則 (collection 25.7.8) を使い、legacy 規則は残す | 更新の危険を後回しにできる | legacy と MVC が並び、要件 2.4 / 3.1 を満たさない。要件 2.1 とも合わない |

### 4.3 `config.xml` の控えの置き場所 (要件 7.1 / 7.2)

| 案 | 置き場所 | OPNsense が落ちたときの取り出し | 備考 |
| --- | --- | --- | --- |
| B-1 | 作業機 (適用のたびに API で取得) | 可 | 適用のときしか取れず「定期的」を満たさない。他の案の補助になる |
| B-2 | console-pi (systemd timer で取得。`mail_backup` の型) | console-pi を物理的に操作すれば可。要件 7.4 によりネットワーク越しには使えない | console-pi の構成に差分が足される。root fs は書けるが、boot 区画は読み取り専用 |
| B-3 | pbs (`mail_backup` の型で取得 → `zfs-pool`) | hp-z440 を物理的に操作すれば可 | pbs から 192.168.1.1:2222 (または API) へ届くかは未確認。原本と同じ宅内なので暗号化しない方針に当たる |
| B-4 | OPNsense から送り出す (`os-sftp-backup` の Encrypt Password、Git 等) | 送り先しだい | プラグインが増える。宅外へ送る場合は暗号化できる。`backup-durability-and-alerting` の宅外の複製先が未確定 |
| B-5 | 宅外 (`backup-durability-and-alerting` 要件 2 の複製先) | 作業機の外部回線から可 | 未実装の spec に依存する。暗号化が要る |

`config.xml` には Zenarmor の書き換えが混ざるので、世代間の比較で差分の雑音になる (要件 3.5 は宣言との差分の話なので直接は当たらない)。

### 4.4 NUT の構成と通知 (要件 5・6)

| 案 | 内容 | 利点 | 欠点 |
| --- | --- | --- | --- |
| N-1: os-nut を primary、Linux の各ホストを `upsmon` の secondary | 合意済みの方針どおり。Proxmox ノードに新規 role (`nut-client` + `NOTIFYCMD` → 既存の Discord 通知) を置く | 既存の通知経路に乗る。通信断もクライアント側で検知できる | 全クライアントが `monuser` (primary 権限) を共有する。OPNsense 自身の事象 (UPS との通信断) は通知されない可能性がある |
| N-2: N-1 + 監視だけのクライアントを console-pi に置く | console-pi で `upsmon` (停止しない設定) または `upsc` の定期検査 (`host_health` 型) を動かし、通知を一本化する | 通知の担い手が 1 か所にまとまる。console-pi には既に Gatus と通知がある | console-pi が UPS の給電を受けているかが未確認。Console セグメント (192.168.10.1) で待ち受ける場合は `listen` と規則が増える |
| N-3: os-nut の生成物に頼らない | OPNsense 上の `upsd.users` / `upsmon.conf` を SSH で上書きして secondary 利用者や `NOTIFYCMD` を足す | NUT の機能を全部使える | テンプレートの再生成 (GUI 保存や更新) で消える。要件 3.2 の「GUI 管理外の 2 ファイル」の外にさらに手を広げることになる |

### 4.5 全体の構成

- **Option A (既存を拡張)**: `group_vars/all` の `opnsense_api_*`、`systemd_failure_notify`、`host_health`、`mail_backup` の型を拡張し、OPNsense を新グループで足す。NUT クライアントは `proxmox_unattended_upgrades` と同じ `proxmox_nodes` への play に相乗りする。
  - ✅ 新規ファイルが少なく、通知・退避の型を再利用できる
  - ❌ 既存 role の責務が広がる (`mail_backup` は mailbox 専用の名前と変数を持つ)
- **Option B (新規)**: `roles/opnsense_*` (API 適用・SSH 側のファイル・退避) と `roles/nut_client` を新設し、`playbooks/opnsense.yml` / `playbooks/nut.yml` を独立した入口にする。
  - ✅ OPNsense 固有の経路 (中継、`connection: local`) を他と混ぜずに済む。`site.yml` に入れるかを分けて決められる
  - ❌ 退避の取得・検証・世代保持を `mail_backup` と並べて実装することになる
- **Option C (折衷)**: OPNsense の適用と NUT クライアントは新規の role にし、通知 (`systemd_failure_notify`)・閾値検査 (`host_health`)・known_hosts は既存を拡張する。段階は「経路と資格情報 → 版の更新と移行 → 宣言化 → NUT → 退避と復旧手順」とする。
  - ✅ 要件 2 の危険な段階を独立させられる
  - ❌ 段階間の前提 (MVC 移行が済むまで 3493/tcp の規則を宣言できない等) を設計で明示する必要がある

## 5. 要件の文言と既存の記録・外部事実の食い違い

| ID | 箇所 | 食い違い |
| --- | --- | --- |
| D-1 | Introduction「USB シリアルケーブルは `console-pi` に接続されている」、要件 7.5 | `admin-plane-rebuild` の manual-operations §3 と design.md は「USB シリアルコンソール (FTDI FT232R) は移設せず `akishima` に残る。引き継ぎ先は `admin-plane-cutover` が決める」と記録している。README の図も管理用 PC と OPNsense を USB Console で結んでいる。移設したならリポジトリ側の記録が古い |
| D-2 | Introduction「MVC 形式の規則の画面と API は 26.1 で追加された」 | 26.1 のリリースノートは「new consistent rules GUI using MVC/API (formerly known as "Automation")」と書いている。API は 25.7 にもあり (collection 25.7.8 に `rule` がある)、26.1 で加わったのは新しい画面と移行補助 |
| D-3 | 要件 4.1 (一定時間内に自動で戻す) | 26.7 で savepoint / rollback の API は代わりなしに撤去された (`opnsense/core#10411`)。26.1 系なら使える |
| D-4 | 要件 2.1 (26.x 系) と Project Description (oxlorg.opnsense を使う) | collection のリリースは 26.1.11 までで、26.7 系に対応するリリースが無い。collection は OPNsense と同じ版にしか対応しない |
| D-5 | 要件 3.1 (NAT の port forward) | `nat_destination` はリリース済みの collection に無い (`latest` ブランチだけ) |
| D-6 | 要件 5.2 (各ホストからのみ参照を受け付ける)・要件 6.1 | os-nut には接続元の制限も、secondary 利用者も、`NOTIFYCMD` も無い。5.2 はフィルタ規則で、6.1 はクライアント側で満たすことになる |
| D-7 | `group_vars/all/main.yml` の `opnsense_api_*` | 消費者を `playbooks/wol.yml` (`admin-plane-rebuild` 5.2) としているが、そのタスクは見送られていて playbook も存在しない |
| D-8 | `vps_proxy` / `mailserver` / `terraform/cloudflare_dns.tf` のコメント | host override を「コード管理外」と書いている。要件 3.1 を実装すると記述が事実と合わなくなる |
| D-9 | 要件 5.3 の停止対象・要件 5.6 | README の図では UPS の給電先は ONU / OPNsense / スイッチ / hp-z440 / n100 / 管理用 PC で、console-pi は含まれない。console-pi の給電元は未確認 |

## 6. 規模と危険度

- **規模: L (1〜2 週間)**: 版の更新と規則 29 件の移行、新しい collection と中継経路、NUT のサーバーとクライアントの両側、退避と復旧手順の実機確認、という独立した 4 系統がある。
- **危険度: High**: OPNsense が唯一の境界で、規則の移行と更新を誤ると全セグメントと管理経路を同時に失う。26.7 では自動で戻す API が無く、collection の版の対応もリリースされていない。

## 7. 設計フェーズへの推奨

- 最初に決めること: 版 (V-1 / V-2) と要件 4.1 の実現方法の組。どちらを選ぶかで collection の版、`nat_destination` の有無、自動で戻す仕組みを自前で作るかが連動して決まる。
- 経路は P-1 / P-2 / P-3 の比較で決める。P-4 は前提 (tailnet 公開の撤去) と合わない。
- NUT は合意済みの「OPNsense を primary」を前提に、通知の担い手を N-1 / N-2 から選ぶ。N-3 は要件 3.2 の範囲を広げる。
- D-1 (シリアルケーブルの所在) は、要件 7 の手順の前提なので設計の前に確定させる。

### 持ち越す調査項目 (Research Needed)

| ID | 項目 |
| --- | --- |
| R-1 | 25.7.11 → 26.7.x へ直接上がれるか (26.1 の経由が要るか)、26.1 系の保守期限 |
| R-2 | 26.7 系に対応する `oxlorg.opnsense` のリリース予定と、`latest` ブランチを固定して使う場合の互換性 |
| R-3 | 26.7 で自動で戻す仕組みの実現手段 (OPNsense 上の時限ジョブ + `core/backup/revert_backup` 等)。26.1 の savepoint の時限 (既定の秒数) |
| R-4 | 移行補助の挙動 (floating・インタフェースグループ・説明の扱い、#10595 の修正状況)、および pf の効果を前後で比べる正規化の方法 |
| R-5 | outbound hybrid 1 件の source NAT への移行と、`nat_source` での表現 |
| R-6 | 最初の API キーの発行方法。root 以外の利用者に与える最小の特権の組 |
| R-7 | SOCKS 経由の `httpx` に要る依存 (P-1)、`ssl_ca_file` に使う証明書 (自己署名の CN / SAN) |
| R-8 | OPNsense 上の Ansible 実行の前提 (Python のパス、`ansible_python_interpreter`)、SSH の利用者と `authorizedkeys` の正 |
| R-9 | `/boot/loader.conf.local` のシリアルコンソール設定が Web UI の Console 設定で表せるか。`/etc/rc.conf.local` を `os-tailscale` の項目で表せるか |
| R-10 | `usbhid-ups` の `override.battery.*` がこの UPS に効くか。`POWERDOWNFLAG` が OPNsense の停止経路で UPS の出力断まで行うか |
| R-11 | NUT の primary が secondary を待つ時間 (`HOSTSYNC` 既定値) と、サーバーと UPS の間の断をクライアントが検知できるか |
| R-12 | 各物理機の BIOS の「通電で起動」設定、Terraform 管理外のゲストの `onboot`、ホストをまたぐ停止順序 (NFS 依存) |
| R-13 | UPS の給電先の実態 (console-pi を含むか) と、実負荷での残り時間 |
| R-14 | Gatus / Beszel で NUT の値を扱えるか (N-2 の代わりになるか) |
| R-15 | pbs (DMZ) から OPNsense の SSH / API に届くか (B-3) |
| R-16 | `config.xml` の大きさと、Zenarmor の書き換えの頻度 (退避の世代数と比較の雑音) |

## 出典

- Ansible Galaxy `oxlorg/opnsense` (最新 26.1.11)
- GitHub `O-X-L/ansible-opnsense`: README、タグ、`plugins/modules/{nut,savepoint,rule}.py` と `plugins/module_utils/base/api.py` (@26.1.11 と @latest)
- `ansible-opnsense.oxl.app` の usage / modules (rule, savepoint)
- docs.opnsense.org: `releases/CE_26.1.html`、`releases/CE_26.7.html`、`manual/backups.html`、`manual/sftp-backup.html`、`development/api/core/core.html`
- GitHub `opnsense/core#10411`、`opnsense/core#10595`
- GitHub `opnsense/plugins` `sysutils/nut` (Makefile、`Nut.xml`、`service/templates/OPNsense/Nut/*`)
- Proxmox VE `pve-docs/qm.1.html`
- GitHub `bpg/terraform-provider-proxmox` docs @v0.111.1
