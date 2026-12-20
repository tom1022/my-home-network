# Design Document: opnsense-iac

## Overview

**Purpose**: OPNsense の設定をリポジトリの宣言から作業機で適用できる状態にする。

**Users**: ホームラボの運用者 1 人。作業機から playbook を実行して OPNsense に適用する。

**Impact**: OPNsense を Ansible のインベントリに載せる。OPNsense は運用者が Web UI (System: Firmware) で 26.7.11 (FreeBSD 15.1-RELEASE-p8) まで更新済みで、その経路と各段の確認を `manual-operations.md` に記録する。legacy 規則 29 件と outbound NAT 1 件を MVC 形式へ移す。フィルタ規則・NAT・エイリアス・Unbound の全般設定と host override・Tailscale・node_exporter・Hostwatch の設定・DHCP (Private・IoT、dnsmasq)・システムの設定・プラグインの一覧・OPNsense 上の 3 ファイル (Web UI 管理外の 2 ファイルと mimugmail の repo 設定)・API 用の利用者を `group_vars/opnsense` で宣言し、`config.xml` の全区分を「宣言する区分」と「宣言しない区分 (理由付き)」に分けて持つ。Private・IoT の DHCP は ISC DHCP から dnsmasq へ移し、`os-isc-dhcp` を外す。ISC DHCP と `<system>` には設定用の API が無いため、システムの設定は自前の PHP スクリプトを Ansible から実行して宣言どおりにする。console-pi に `config.xml` と `AdGuardHome.yaml` の定期の控えを足す。

### Goals
- 作業機から tailnet を経由して、OPNsense の宣言を `--check --diff` で差分表示し、適用できる (1.1, 3.1〜3.4)
- 適用後に管理経路を確かめられなければ 120 秒で適用前の設定へ自動で戻る (4.1)
- 手動で行った 26.7.11 までの更新の経路と各段の確認を `manual-operations.md` に記録する (2.1, 2.2)
- legacy 規則の移行の前後で疎通の確認を基準と比べ、1 つでも失敗したら移行前の設定へ戻す (2.3, 2.5)
- Unbound の全般設定・Tailscale・node_exporter・Hostwatch・DHCP (dnsmasq)・システムの設定を宣言から適用し、`config.xml` の全区分の分類にない区分が実機に現れたら差分確認で報告する (3.1, 3.7, 3.8)

### Non-Goals
- UPS の監視・連動停止・電源の事象の通知 (別 spec `ups-graceful-shutdown`)
- インタフェース・VLAN・LAGG・PPPoE の割り当ての宣言化
- Zenarmor・squid・ClamAV・c-icap・AdGuard Home の設定内容の宣言化 (導入の有無だけ扱う)
- DHCP の Kea への移行 (DHCP は dnsmasq で宣言する)
- OPNsense の版の更新の自動化 (更新は運用者が Web UI で行う)
- 26.7 の次の系列 (27.1) への追従

## Boundary Commitments

### This Spec Owns
- インベントリの `opnsense` グループと `group_vars/opnsense/main.yml` の宣言一式 (規則・NAT・エイリアス・Unbound の全般設定と host override・Tailscale・node_exporter・Hostwatch・DHCP (dnsmasq)・システムの設定・プラグイン・3 ファイル・API 用の利用者・`config.xml` の区分の分類)
- システムの設定を宣言どおりにする PHP スクリプト (`files/opnsense_system.php`) と、`config.xml` の区分の分類の検査 (`sections.yml`)
- Private・IoT の DHCP の ISC DHCP から dnsmasq への 1 回限りの切り替え (P2')
- OPNsense への適用経路 (tailnet から 192.168.1.1 へ直接)、区間ごとの事前確認、適用後の自動の戻し
- 手動で行った版の更新の経路と各段の確認の記録 (`manual-operations.md`)
- legacy 規則と outbound NAT の MVC 形式への 1 回限りの移行の手順と、その前後の pf の比較と疎通の確認の方法
- console-pi 上の `config.xml` と `AdGuardHome.yaml` の定期の控え (`opnsense_config_backup` role)

### Out of Boundary
- console-pi の既存の構成 (Caddy、ttyd、Gatus の既存の監視対象、cloudflared、ファイアウォール)。`ansible/` の既存の宣言 (`playbooks/console.yml`、`group_vars/console`、`host_vars/console-pi`) が正で、本 spec は上記の差分だけを足す
- Console セグメントを tailnet に広告するか、Private から Console への到達を開けるか (どちらも変えない)
- `config.xml` の宅外への保存
- UPS の監視・連動停止・電源の事象の通知。`ups-graceful-shutdown` が、本 spec の `group_vars/opnsense` の宣言と stage・commit の仕組みに NUT の分 (プラグイン、設定、upsd への到達を許す規則) を足す
- Zenarmor が `config.xml` に書く cron・tunable

### Allowed Dependencies
- tailnet (作業機から `192.168.1.1:443` と `:2222` への到達。tailscale0 の規則 `100.64.0.0/10 → 192.168.1.0/24` が通す)
- console-pi は控えの取得 (`192.168.10.1`) とシリアルの復旧経路でだけ使う
- Infisical (`infisical run` で環境変数として供給)
- `oxlorg.opnsense` (`latest` のコミット `c7907a15f115915f65ca5db592b6208ba8baa1b1`)、`httpx[http2]`
- 既存の `systemd_failure_notify` (console-pi)
- 依存の向き: 宣言 (group_vars) → role → OPNsense。OPNsense 側から作業機・console-pi へ何かを押し出す仕組みは作らない

### Revalidation Triggers
- OPNsense の小版・大版の更新 (collection の API の互換、移行補助、pf の出力形式)
- collection の固定コミットの変更
- console-pi の IP アドレス (`192.168.10.100`) や Console セグメントのアドレスの変更
- tailscale0 の規則 `100.64.0.0/10 → 192.168.1.0/24` の変更 (適用経路が通る規則)
- インタフェースの割り当ての変更 (規則の `interface` が内部名を参照するため)
- OPNsense の版の更新で `<system>` や DHCP に MVC の API ができた場合 (`opnsense_system.php` を API に置き換える)
- `Config` クラスの `lock()` / `save()` の挙動の変更
- Web GUI の証明書の作り直し・期限切れ (`opnsense_webgui_cert_pem` を差し替える。期限切れは既存の `host_health_cert_checks` の `opnsense-admin` が検知する)

## Architecture

### Existing Architecture Analysis
- OPNsense はインベントリに無く、設定はすべて Web UI の手作業。`group_vars/all/main.yml` に `opnsense_api_key` / `opnsense_api_secret` (← `OPNSENSE_API_KEY` / `OPNSENSE_API_SECRET`) だけが宣言されている。消費者として書かれた `playbooks/wol.yml` は存在しない。
- `target_hosts` には Linux 前提の play (`ssh_authorized_keys`、`beszel_agent`、`refresh_known_hosts`) が当たるため、OPNsense はその外の独立したグループにする。
- 外部の API を宣言で適用する前例は `beszel_alerts` (REST API で差分適用)、退避の前例は `mail_backup` (systemd timer で取り寄せ、検証、世代保持、`OnFailure` 通知)、管理経路を失わない適用の前例は `console_firewall` (検査してから挿す)。
- host override を宣言の外のものとして書いている箇所が 4 つある。「コード管理外」と書く `roles/mailserver/defaults/main.yml` と `terraform/cloudflare_dns.tf`、Gatus の `kanidm-ldaps-dns` の `description` に「手作業設定」と書く `group_vars/console/main.yml` (173 行目)、「OPNSense の host override だけが持つ」と書く `roles/vps_proxy/defaults/main.yml`。本 spec の実装で事実と合わなくなるので書き換える。
- DNS は AdGuard Home (`os-adguardhome-maxit`) が全セグメントの 53 番で応答し、Unbound はその後ろの 5353 番で待ち受ける (クライアント → AdGuard Home 53 → Unbound 5353)。host override は Unbound の設定である。AdGuard Home の設定は `config.xml` の外の `/usr/local/AdGuardHome/AdGuardHome.yaml` (mode 0600) にある。
- pkg の repo は OPNsense・SunnyValley (`os-sunnyvalley` が作る)・mimugmail (`/usr/local/etc/pkg/repos/mimugmail.conf`、手置き) の 3 つで、有効なのは OPNsense と SunnyValley の 2 つ。mimugmail は `enabled: no` に保ち、AdGuard Home の導入・更新の `pkg upgrade -r mimugmail os-adguardhome-maxit` でだけ使う (research.md「mimugmail の repo と pkg の幻の更新」)。

### Architecture Pattern & Boundary Map

```mermaid
graph LR
    subgraph Workstation
        Playbook[ansible playbook]
        Infisical[infisical run]
    end
    subgraph Tailnet
        ConsolePi[console-pi]
    end
    subgraph DmzSegment
        OpnApi[OPNsense REST API 443 192.168.1.1]
        OpnSsh[OPNsense SSH 2222 192.168.1.1]
    end
    subgraph ConsoleSegment
        OpnBackup[OPNsense 192.168.10.1]
    end

    Infisical --> Playbook
    Playbook -->|tailnet| OpnApi
    Playbook -->|tailnet| OpnSsh
    ConsolePi -->|backup| OpnBackup
```

**Architecture Integration**:
- Selected pattern: 宣言 (group_vars) を role が読み、API の操作は collection、ファイルと時限処理は SSH で行う。Terraform は使わない (Key Decisions)。
- Domain/feature boundaries: OPNsense 上の適用 (`opnsense`)、疎通の確認 (`opnsense_verify`)、控え (`opnsense_config_backup`、console-pi 上) の 3 つに分ける。
- Existing patterns preserved: 秘匿値は group_vars の右辺だけ `lookup('env', …)`、`vault.yml.example` は名前の一覧、role は snake_case、ホストは kebab-case、`OnFailure=notify-failure@%n.service` で通知、`refresh_known_hosts` と同じ「`ssh-keyscan` で得た鍵を作業機の `known_hosts` に記録する」考え方 (OPNsense の走査も作業機から `-p 2222` で行う)。
- New components rationale: OPNsense は Linux ではなく到達経路も特殊なため既存 role を拡張できない。退避の取り寄せは `mail_backup` と送り元・形式・認証が違うため別 role にする。
- Steering compliance: 公開リポジトリに秘匿値を置かない。単一の通知先 (Discord) に寄せる。宅内の控えは暗号化しない。

### Key Decisions
- **Terraform を採らない。** provider (`browningluke/opnsense` v0.26.0) にプラグインの導入・OPNsense 上のファイル・利用者が無く、要件 1.2 / 3.1 / 3.2 を満たすには Ansible も要る。import しない前提では既存のエイリアス・host override・移行後の規則と衝突し、実機の既存物を先に消す必要がある (4.3 と 4 章の安全に反する)。
- **collection は `latest` をコミット固定で使う。** 26.7 対応の正式リリースが無く、リリース版 26.1.11 は 26.7 の `nat_source` の変更に対応していない。
- **規則の移行は 26.7.11 で 1 回だけ行う。** 26.7 では legacy 規則がプラグイン無しでも動き続ける。
- **自動の戻しは SSH の時限処理で作る。** 26.1 の savepoint と同じ「確認が無ければ戻す」形。戻し方は OPNsense のコンソールの復元と同じ `cp` + `rc.reload_all`。

### Technology Stack

| Layer | Choice / Version | Role in Feature | Notes |
| --- | --- | --- | --- |
| Configuration Management | Ansible >= 10.7.0 (既存) | 宣言の適用 | 変更なし |
| Ansible collection | `oxlorg.opnsense` git `c7907a15f115915f65ca5db592b6208ba8baa1b1` (`latest`) | API 経由の適用 | 新規。`collections/requirements.yml` に git 参照で宣言 |
| Python | `httpx[http2]` | collection の HTTP クライアント | 新規。`pyproject.toml` / `uv.lock` |
| Target | OPNsense 26.7.11 (FreeBSD 15.1-RELEASE-p8)、Python `/usr/local/bin/python3` | 適用先 | core のスクリプトが `#!/usr/bin/env python3` を前提にする |
| Backup | systemd timer + curl + ssh (console-pi、Debian 系 arm64) | `config.xml` と `AdGuardHome.yaml` の取り寄せ | 新規 role |

## File Structure Plan

### Directory Structure
```
ansible/
├── inventory/
│   ├── group_vars/opnsense/
│   │   ├── main.yml              # OPNsense の宣言一式 (規則・NAT・エイリアス・Unbound・Tailscale・node_exporter・Hostwatch・DHCP・システム・プラグイン・3 ファイル・利用者・区分の分類・確認項目)
│   │   └── vault.yml.example     # OPNsense 固有の秘匿値の名前の一覧
├── playbooks/
│   ├── opnsense.yml              # 宣言の適用の入口 (site.yml に入れない)
│   ├── opnsense_migrate.yml      # P2 (legacy 規則と outbound NAT の移行) の入口
│   └── opnsense_verify.yml       # 疎通の確認だけを行う入口
└── roles/
    ├── opnsense/
    │   ├── defaults/main.yml
    │   ├── files/
    │   │   ├── opnsense_rollback.sh # 予約の戻しの本体 (戻し → 再読込み → テンプレートの作り直し → 65 秒後の比較とやり直し)
│   │   ├── opnsense_sections_compare.php # 宣言する区分を 2 つの config.xml で比べる
│   │   └── opnsense_system.php # システムの設定を宣言どおりにする PHP (Config クラス経由。commit 内で実行)
    │   └── tasks/
    │       ├── main.yml          # preflight → sections → stage → commit → report の順に include
    │       ├── preflight.yml     # 区間ごとの到達確認、known_hosts
    │       ├── sections.yml      # config.xml の区分の分類の検査 (宣言する区分にも宣言しない区分にも無い区分を警告)
    │       ├── stage_packages.yml
    │       ├── stage_accounts.yml
    │       ├── stage_files.yml   # rc.conf.local / loader.conf.local / mimugmail.conf
    │       ├── stage_firewall.yml # エイリアス・規則・DNAT・SNAT (reload: false)
    │       ├── stage_unbound.yml
    │       ├── stage_services.yml # Unbound 全般・Tailscale・node_exporter・Hostwatch (保存だけ。reload 相当はせず、commit で service reconfigure)
    │       ├── stage_dhcp.yml    # dnsmasq の general・range・option
    │       ├── apply_system.yml  # システムの設定 (commit の中で実行。opnsense_system.php)
    │       ├── commit.yml        # 戻しの予約 → 反映 → システムの設定の適用 → 管理経路の確認 → 予約の解除
    │       ├── restore.yml       # stage の失敗時に適用前の config.xml へ戻す
    │       ├── migrate.yml       # P2 の移行 (CSV の取得、予約の掛け外し、取り込みと削除、pf の比較、基準との比較、page-all の付与と always での剥奪)
    │       └── report.yml        # 宣言外の規則・エイリアス・host override の一覧 (削除しない)
    ├── opnsense_verify/
    │   ├── defaults/main.yml
    │   └── tasks/main.yml        # opnsense_verify_checks を実行し、基準と比べる
    └── opnsense_config_backup/   # console-pi 上。mail_backup と同じ構成
        ├── defaults/main.yml
        ├── handlers/main.yml
        ├── meta/main.yml         # systemd_failure_notify に依存
        ├── tasks/main.yml
        └── templates/
            ├── opnsense-config-backup.sh.j2
            ├── opnsense-config-backup.service.j2
            ├── opnsense-config-backup.timer.j2
            └── opnsense-config-backup.env.j2
.kiro/specs/opnsense-iac/
└── manual-operations.md          # bootstrap、手動の更新の経路と各段の確認、移行、AdGuard Home の導入・更新の記録
```

### Modified Files
- `ansible/inventory/inventory.yml` — `opnsense` グループとホスト `opnsense` を足す (`target_hosts` の外)
- `ansible/inventory/group_vars/all/main.yml` — `opnsense_api_*` のコメントの消費者を `playbooks/opnsense.yml` に直す。Web GUI の証明書 `opnsense_webgui_cert_pem` を足す (`opnsense` と console-pi の `opnsense_config_backup` の両方が使うため all に置く)
- `ansible/inventory/group_vars/all/vault.yml.example` — `vault_opnsense_api_*` のコメントを同様に直す
- `ansible/inventory/host_vars/console-pi/main.yml` — `opnsense_config_backup_api_key` / `_secret` の束縛
- `ansible/inventory/group_vars/console/main.yml` — `kanidm-ldaps-dns` の `description` の「手作業設定」を `group_vars/opnsense` の宣言を指す記述に直す
- `ansible/collections/requirements.yml` — `oxlorg.opnsense` の git 参照
- `ansible/playbooks/console.yml` — `opnsense_config_backup` role の play を `rpi_boot` の play の前に足す
- `ansible/roles/web_terminal/tasks/main.yml` — `picocom` を `ansible.builtin.apt` で入れる (各 role が自分の要るパッケージを `apt` で入れる既存の型。シリアルを開くのは web terminal の利用者のため、この role に置く)
- `pyproject.toml` / `uv.lock` — `httpx[http2]`
- `ansible/playbooks/site.yml` — 末尾のコメント (独立した入口の一覧) に `opnsense*.yml` を足す
- `ansible/roles/vps_proxy/defaults/main.yml`、`ansible/roles/mailserver/defaults/main.yml`、`terraform/cloudflare_dns.tf` — host override を宣言の外のものとして書いたコメントを `group_vars/opnsense` の宣言を指す記述に直す
- `.kiro/steering/tech.md` — Tailscale 節の手作業の記述と Host Access の表に OPNsense (`192.168.1.1`、`root`、tailnet 経由、SSH は 2222) を足す (実装後の事実として)

## System Flows

### 宣言の適用 (`playbooks/opnsense.yml`)

```mermaid
sequenceDiagram
    participant WS as Workstation
    participant OS as OPNsense SSH
    participant OA as OPNsense API
    WS->>OA: tcp 443
    WS->>OA: api auth
    WS->>OS: tcp 2222
    WS->>OA: list
    WS->>OS: copy config.xml and 3 files to preapply snapshot
    WS->>OS: arm rollback daemon -P sup.pid stage budget
    WS->>OA: stage writes with reload false
    WS->>OS: pgrep -F sup.pid and no fired then kill process group
    WS->>OS: rearm rollback daemon -P sup.pid 120s and pgrep -F
    WS->>OA: reload alias rule nat unbound
    WS->>OS: new ssh connection
    WS->>OA: new list
    WS->>OS: pgrep -qF sup.pid and no fired then kill process group
```

- 事前確認のどれかが失敗したら止まる。それまでに OPNsense へ書き込みは無い (1.4)。失敗の表示は区間名 (`workstation->opnsense:443`、`opnsense api auth`、`workstation->opnsense:2222`) にする。
- 複写の直後、stage の前に戻しを予約する (待ち時間は `opnsense_stage_rollback_seconds`、既定 900 秒)。stage の途中で作業機・tailnet のどれかが切れて `restore.yml` が届かなくても、予約が適用前の設定へ戻す。
- stage のどれかが失敗したら `restore.yml` が予約を取り消し、`opnsense_rollback.sh` で適用前の複写を `/conf/config.xml` と 3 ファイルに戻して稼働中の設定を読み直し、この実行で入れたプラグインを外して止まる (4.2)。stage は `reload: false` で書くが、stage 中の PPPoE の再接続などで `rc.newwanip` が走ると、その時点の `config.xml` が pf・Unbound・sshd・Web GUI に載るため、書き戻しだけでなく読み直しも行う。
- commit で予約した戻しは、管理経路の確認がすべて成功してから解除する。反映の途中や確認で失敗したら解除せずに失敗を報告し、120 秒後に OPNsense 自身が戻す (4.1)。
- 適用の実行でも、事前確認の後にまず stage 群を check mode で走らせて変更の有無を調べ、変更が無ければ複写・予約・反映を行わずに終わる (予約の掛け外しは常に変更になるため、これが無いと 2 回目の `changed=0` を満たせない)。
- check mode では事前確認だけを行い、複写・予約・反映を行わない。各モジュールが差分を返す (3.4)。例外として、`apply_system.yml` は `opnsense_system.php --check` を `check_mode: false` の `ansible.builtin.command` で実行して差分だけを得る (`command` は check mode では実行されないため)。

## Requirements Traceability

| Requirement | Summary | Components | Interfaces | Flows |
| --- | --- | --- | --- | --- |
| 1.1 | インベントリ、tailnet 経由で API と SSH に到達 | inventory、`opnsense` preflight | tailnet から 192.168.1.1 へ直接 | 宣言の適用 |
| 1.2 | root ではない専用の利用者、Infisical から供給 | `opnsense` stage_accounts、manual-operations (bootstrap) | `OPNSENSE_API_KEY` / `_SECRET` | — |
| 1.3 | Console を広告しない、Private→Console を開けない | `opnsense` preflight、`opnsense_tailscale_subnets` | 広告するルートを宣言し、preflight が Console (`192.168.10.0/24`) を含まないことを assert する。Private→Console も開けない。適用は tailnet → DMZ 側アドレス | 宣言の適用 |
| 1.4 | 到達できなければ無変更で失敗し区間を報告 | `opnsense` preflight | 区間名の付いた失敗 | 宣言の適用 |
| 2.1 | 最新の版に更新済みであることと経路の記録 | `.kiro/specs/opnsense-iac/manual-operations.md` (手動の更新の記録)、それを書く実装タスク | Web UI の System: Firmware (25.7.11_9 → 26.1.2 → 26.1.11 → 26.7.7 → 26.7.11) | — |
| 2.2 | 各段の後に確かめた項目と、段の前の退避の有無の記録 | `.kiro/specs/opnsense-iac/manual-operations.md` (各段の確認と退避の有無の記録)、それを書く実装タスク | — | — |
| 2.3 | 移行前後で pf の効果が同じ | `opnsense` migrate (`playbooks/opnsense_migrate.yml`) | `pfctl -sr` / `-sn` の正規化比較 | 移行 |
| 2.4 | 移行後の規則に一意の説明 | `group_vars/opnsense` の `opnsense_filter_rules`、`opnsense` の検査 | `description` の一意性の assert | — |
| 2.5 | 移行の後に疎通の確認が失敗したら移行前の設定へ戻す | `opnsense` migrate、`opnsense_verify`、`opnsense_config_backup` | 取り込みの前に基準を取り、apply の後に比べる。1 つでも失敗したら取り込み前の複写 (`/tmp/opnsense-iac-preapply/`) へ戻す | 移行 |
| 3.1 | 規則・NAT・エイリアス・Unbound・Tailscale・node_exporter・Hostwatch・DHCP・システム・プラグイン | `opnsense` stage_firewall / stage_unbound / stage_services / stage_dhcp / apply_system / stage_packages | collection の各モジュールと `raw`。システムは `files/opnsense_system.php` (Config クラス経由)。`os-adguardhome-maxit` は `pkg info -e` で有無だけを確かめる | 宣言の適用 |
| 3.2 | 2 ファイルの宣言と適用 | `opnsense` stage_files | SSH の `copy`。`rc.conf.local` が変わったことを記録し、tailscaled の再起動は commit で行う | 宣言の適用 |
| 3.3 | 冪等 | 全 stage | collection の比較、`copy` の比較 | — |
| 3.4 | 変更なしで差分表示 | `opnsense` (check mode)、report | `--check --diff`、`list` による実機の値と宣言の値の項目単位の対比、宣言外の一覧 | 宣言の適用 |
| 3.5 | Zenarmor の書き換えを差分にしない | `opnsense` (宣言した項目だけを比較) | — | — |
| 3.6 | 宣言にシークレットを書かない | group_vars、vault.yml.example | `lookup('env', …)` | — |
| 3.7 | `config.xml` の全区分の分類 | `group_vars/opnsense` の `opnsense_config_sections` | 宣言する区分と宣言しない区分 (理由付き) | — |
| 3.8 | 未分類の区分の報告 | `opnsense` sections / report | SSH で区分名だけを列挙して `opnsense_config_sections` と比べる。check mode でも適用でも警告 | 宣言の適用 |
| 4.1 | 管理経路を確かめられなければ自動で戻す | `opnsense` commit | 戻しの予約 (`daemon`)。確認は作業機の SSH・API と、console-pi からの新しい接続での外部 HTTPS | 宣言の適用 |
| 4.2 | 途中で失敗したら適用前の状態で止まる | `opnsense` restore | 適用前の複写の書き戻し | 宣言の適用 |
| 4.3 | 宣言外を削除しない | `opnsense` (absent を使わない)、report | — | — |
| 5.1 | OPNsense が止まっていても取り出せる場所へ定期的に | `opnsense_config_backup` | console-pi の HDD。`config.xml` と、`config.xml` の外にある AdGuard Home の設定 `AdGuardHome.yaml` | — |
| 5.2 | 宅外は暗号化 | 該当しない。本 spec は控えを宅外へ置かない (宅外への保存は範囲外) | — | — |

## Components and Interfaces

| Component | Domain | Intent | Req Coverage | Key Dependencies | Contracts |
| --- | --- | --- | --- | --- | --- |
| Inventory と宣言 | 構成データ | OPNsense の宣言の唯一の正 | 1.1, 2.4, 3.1, 3.2, 3.6 | Infisical (P0) | State |
| `opnsense` role | 適用 | 宣言を差分表示・適用し、失敗時に戻す | 1.1〜1.4, 3.1〜3.5, 4.1〜4.3 | tailnet (P0)、collection (P0) | Service, Batch |
| `opnsense_verify` role | 確認 | 疎通の確認項目を実行し基準と比べる | 2.5 | 各セグメントの到達先 (P1) | Batch |
| `opnsense_config_backup` role | 退避 | `config.xml` と `AdGuardHome.yaml` を console-pi へ定期取り寄せ | 2.5, 5.1 | OPNsense API (P0)、OPNsense SSH (P0)、`systemd_failure_notify` (P1) | Batch |
| manual-operations | 手順 | bootstrap・手動の更新の記録・移行の CSV への説明の書き込み・AdGuard Home の導入と更新 | 1.2, 2.1, 2.2 | 運用者 | — |

### 構成データ

#### Inventory と宣言

| Field | Detail |
| --- | --- |
| Intent | OPNsense を独立したグループで載せ、宣言を `group_vars/opnsense/main.yml` に集める |
| Requirements | 1.1, 2.4, 3.1, 3.2, 3.6 |

**Responsibilities & Constraints**
- インベントリのホスト `opnsense`: `ansible_host: 192.168.1.1`、`ansible_port: 2222`、`ansible_user: root`、`ansible_python_interpreter: /usr/local/bin/python3`。グループ `opnsense` は `target_hosts` に含めない。
- API の接続先は `opnsense_api_host: 192.168.1.1`、`opnsense_api_port: 443`。証明書は検証する (`ssl_verify: true`)。Web GUI の証明書は P0 で自己署名のものを作り直し、SAN を `IP:192.168.1.1`、`IP:192.168.10.1`、`DNS:OPNsense.internal` の 3 つにする (作り直す前の証明書の SAN は `DNS:OPNsense.internal` だけで、IP への検証が通らない。`192.168.1.1` は作業機の適用、`192.168.10.1` は console-pi の控えが使う)。証明書 (公開情報) は `group_vars/all/main.yml` の `opnsense_webgui_cert_pem` に置き、`opnsense` は作業機の一時ファイルに書いて `ssl_ca_file` で指し、`opnsense_config_backup` は console-pi に置いて curl の `--cacert` で指す。
- 秘匿値はすべて右辺だけ `lookup('env', …)`。新しいキーは次の 2 つ (`vault.yml.example` に名前だけ載せる)。

| 変数 | Infisical のキー | 消費者 |
| --- | --- | --- |
| `opnsense_api_key` / `opnsense_api_secret` (既存) | `OPNSENSE_API_KEY` / `OPNSENSE_API_SECRET` | `opnsense`、`opnsense_verify` (preflight の API の認証の確認) |
| `opnsense_config_backup_api_key` / `_secret` | `OPNSENSE_CONFIG_BACKUP_API_KEY` / `_SECRET` | `opnsense_config_backup` (host_vars/console-pi) |

**Contracts**: State [x]

##### State Management
- 宣言の型は Data Models の「宣言のスキーマ」。
- 規則の `description` は一意で、collection の照合キーに使う (2.4)。role は一意性と空でないことを assert する。
- host override は (`hostname`、`domain`、`record_type`) の組が一意で、`unbound_host` の照合キーに使う。role はこの組の一意性を assert する。

### 適用

#### `opnsense` role

| Field | Detail |
| --- | --- |
| Intent | 宣言を OPNsense へ差分表示・適用し、失敗時は適用前へ戻す |
| Requirements | 1.1〜1.4, 3.1〜3.5, 4.1〜4.3 |

**Responsibilities & Constraints**
- API の操作はすべて `oxlorg.opnsense` のモジュールを `connection: local` (play は `hosts: opnsense`、モジュールは `delegate_to: localhost`) で動かす。
- SSH の操作 (複写・ファイル・戻しの予約) は `opnsense` ホストへの通常の接続で行う。
- 宣言に無いものに `state: absent` を使わない。削除したいものは宣言に `state: absent` で明示する (4.3)。
- Zenarmor が書く cron・tunable は宣言しないので比較の対象に入らない (3.5)。`tunable` モジュールは使わない。

**Dependencies**
- Outbound: tailnet — 作業機から OPNsense (`192.168.1.1`) の 443 と 2222 への直接の到達 (P0)
- External: `oxlorg.opnsense` `c7907a15` — 各モジュール (P0)。`httpx[http2]` (P0)
- External: Infisical — 資格情報 (P0)

**Contracts**: Service [x] / Batch [x]

##### Service Interface (task ファイルの入出力)

| task ファイル | 入力 | 成功時の事後条件 | 失敗時 |
| --- | --- | --- | --- |
| `preflight.yml` | — | 宣言 `opnsense_tailscale_subnets` に `192.168.10.0/24` と、それを含む・それに含まれるルートが無い (assert。1.3)。3 区間に届き、`known_hosts` に `[192.168.1.1]:2222` がある。ホスト鍵は作業機から `ssh-keyscan -p 2222 192.168.1.1` で取り、インベントリの接続が使う作業機の `known_hosts` に `[192.168.1.1]:2222` の形で記録する。どの書き込みよりも前に、前回の実行の予約が残っていないこと (`pgrep -qF /var/run/opnsense-iac-rollback.sup.pid` が偽で、`…fired` があれば `…done` もある) と、適用前の複写 `/tmp/opnsense-iac-preapply/` が残っていないことを確かめる (残ったまま複写を取り直すと、生きている予約が上書きされた複写へ戻すため) | 区間名を付けて fail (予約・複写が残っているときは区間名 `opnsense rollback reservation`)。OPNsense へ書き込みは無い |
| `stage_packages.yml` | `opnsense_plugins` | 宣言の全プラグインが導入済み。この実行で新たに入れたものの一覧を記録する。`check_only: true` の要素 (`os-adguardhome-maxit`) は導入せず、他の導入より前に SSH の `pkg info -e os-adguardhome-maxit` で有無だけを確かめ、無ければ「`pkg upgrade -r mimugmail os-adguardhome-maxit` で導入する (manual-operations)」と表示して fail する。ファームウェアの API では入れない (mimugmail の repo は無効のため) | fail → `restore.yml` |
| `stage_accounts.yml` | `opnsense_api_users` | 宣言の利用者・権限が一致。権限は `user` の `privilege:` だけで付け、`privilege` モジュールは使わない (同じ利用者に併用すると互いに外し合い冪等にならない)。`password` は渡さない | fail → `restore.yml` |
| `stage_files.yml` | `opnsense_rc_conf_local`、`opnsense_loader_conf_local`、`opnsense_mimugmail_repo_conf` | 3 ファイル (`/etc/rc.conf.local`、`/boot/loader.conf.local`、`/usr/local/etc/pkg/repos/mimugmail.conf`) が宣言と一致 (mode 0644、root:wheel)。`rc.conf.local` が変わったことを記録する (再起動は commit で行う) | fail → `restore.yml` |
| `stage_firewall.yml` | `opnsense_aliases`、`opnsense_filter_rules`、`opnsense_dnat_rules`、`opnsense_snat_rules` | `config.xml` が宣言と一致、pf は未反映。`rule` は `match_fields: [description]`。`state: absent` の明示は規則・NAT を先、エイリアスを後に処理する (規則が参照するエイリアスの削除は 500 で失敗する) | fail → `restore.yml` |
| `stage_unbound.yml` | `opnsense_unbound_host_overrides` | 同上、Unbound は未反映。host override は 5353 番の Unbound の設定で、クライアントは 53 番の AdGuard Home を経て引く。`unbound_host` は `match_fields: [hostname, domain, record_type]` (宣言は名前と種別ごとに 1 件の前提。既定の `prio` を含めると、実機が A レコードの `prio` を空で返すため適用のたびに重複を作る) | fail → `restore.yml` |
| `sections.yml` | `opnsense_config_sections` | SSH で `config.xml` の最上位の区分と `OPNsense/*` の区分の名前を列挙し (値は読まない)、`opnsense_config_sections` の宣言する区分にも宣言しない区分にも無い区分を警告として表示する (3.8)。check mode でも通常の適用でも実行し、該当は `report.yml` の出力にも載せる。適用は止めない | 列挙に失敗したら fail (書き込みは無い) |
| `stage_services.yml` | `opnsense_unbound_general`、`opnsense_tailscale`、`opnsense_node_exporter`、`opnsense_hostwatch` | Unbound 全般は `oxlorg.opnsense.unbound_general`。Tailscale は `raw` で `/api/tailscale/settings/get\|set`、node_exporter は `/api/nodeexporter/general/get\|set`、Hostwatch は `/api/hostdiscovery/settings/get\|set` を呼ぶ。`raw` の get で実機の値を読み、宣言した項目だけを比べ、違うときだけ set する (`raw` の set は同じ値でも毎回 `changed` になることを実測したため、比較で冪等にする。check mode では set せず差分を表示)。Tailscale の広告するルート (`Settings.xml` の `subnets/subnet4`、ArrayField) は `settings/set` では扱えないため、`raw` で `/api/tailscale/settings/search_subnet` を読み、宣言 `opnsense_tailscale_subnets` (照合キー `subnet`) に無いものは `add_subnet`、値の違うものは `set_subnet/<uuid>` で合わせる。宣言外のルートは消さず `report.yml` に載せる (4.3)。`preAuthKey` と `loginServer` は `Authentication.xml` (`//OPNsense/tailscale/authentication`) にあり、`api/tailscale/authentication/*` は 26.7.11 の ACL のどの権限にも無い (`page-all` でしか呼べない) ため API では扱わない。`loginServer` は `opnsense_system.php` が Config 経由で扱い、`preAuthKey` は宣言しない (認証済みのノードで使わない。値はリポジトリにも Infisical にも置かない)。`reload` 相当 (service reconfigure) はここでは行わず commit で行う | fail → `restore.yml` |
| `stage_dhcp.yml` | `opnsense_dnsmasq` (general: `enabled`、`interfaces` `[Private, IoT]`、`port: 0` 等)、`opnsense_dhcp_ranges`、`opnsense_dhcp_options` | `oxlorg.opnsense` の `dnsmasq_general`・`dnsmasq_range`・`dnsmasq_option` で `config.xml` が宣言と一致。dnsmasq は未反映。照合キーは range も option も `description` (固定コミットの `dnsmasq_range`・`dnsmasq_option` は `FIELD_ID = 'description'` で照合し、`description` が必須。`match_fields` は無い)。role は宣言の `description` が一意で空でないことを assert する。`port: 0` は DNS 機能を止めるため (AdGuard Home の 53 番・Unbound の 5353 番と競合させない。使い捨て VM で `dnsmasq.conf` に `port=0` が出て、dnsmasq が 67/udp と 547/udp だけを待ち受けることを実測した)。`interface`・`interfaces` には識別子 (`opt2`) ではなく表示名を渡す (`lan` は `Provided interface 'lan' was not found!` で失敗し、`LAN` で通ることを実測した)。表示名は opt2 が `Private`、opt6 が `IoT` (2026-12-14 の実機)。`dnsmasq_general` は指定しない項目をモジュールの既定値に戻す (実測: `dhcp_fqdn` 等が変わり、`port` が既定の値に戻る) ので、general は全項目を宣言する | fail → `restore.yml` |
| `apply_system.yml` | `opnsense_system`、`opnsense_isc_dhcp_disabled_interfaces` (`[opt2, opt6]`) | commit の中で、手順 3 の反映の後・3b の前に実行する。`files/opnsense_system.php` を `ansible.builtin.copy` で `/tmp/opnsense-iac-preapply/` に置き、`ansible.builtin.command` (`argv: [/usr/local/bin/php, …/opnsense_system.php]`、`stdin` に宣言の JSON) で実行し、宣言 (`opnsense_system` と `opnsense_isc_dhcp_disabled_interfaces`) と実機を比べる。違う項目があるときだけ `Config::getInstance()->lock()` → 変更 → `save()` → `unlock()` し、変わった区分ごとに後続処理 (下記) を configd で呼ぶ。`webgui restart` と `openssh restart` は適用経路を切りうるので、3b と同じ `daemon -f` の切り離しにまとめる。3b が走らない実行 (Tailscale に変更が無い) では、この 2 つだけを `/usr/sbin/daemon -f /bin/sh -c 'sleep 2; …'` で切り離して起動し、10 秒待ってから `meta: reset_connection` する。保存と後続処理の後に `config.xml` を読み直して宣言どおりかを確かめ、違えば (Zenarmor の上書き等) fail する (予約が戻す)。check mode では commit の外で、スクリプトを `/tmp/opnsense-iac-check/` (複写とは別の場所) に置き、引数 `--check` を付けて `check_mode: false` で実行する。`--check` のときスクリプトは `lock()`・`save()`・configd を呼ばず、項目ごとの差分を JSON で返すだけにする (書き込まないことをスクリプト側で保証する)。その差分は `report.yml` が表示する。結果の `changed` は「保存したか」 (`--check` では「差分があるか」) | fail (予約が戻す) |
| `commit.yml` | `opnsense_rollback_seconds` (既定 `120`) | 反映済み、システムの設定を適用済み、管理経路を確認済み、予約は解除済み | 予約を解除せずに fail (OPNsense が戻す) |
| `restore.yml` | 適用前の複写、この実行で入れたプラグインの一覧 | 予約が取り消され (`pgrep -qF /var/run/opnsense-iac-rollback.sup.pid && [ ! -e /var/run/opnsense-iac-rollback.fired ] && kill -TERM -- -$(cat /var/run/opnsense-iac-rollback.sup.pid)`。`…fired` があれば TERM を送らず、`…done` ができるまで上限 600 秒待つ。600 秒で `…done` ができないか `…failed` があれば手動の復元手順を表示して fail)、`opnsense_rollback.sh` を同期で実行して (予約の本体と同じ書き戻し・世代の作成・`rc.reload_all`・テンプレートの作り直し・サービスの再起動・65 秒後の比較とやり直し。stage 中に外部の事象で稼働中の設定へ載った分も適用前から読み直すため) `/conf/config.xml` と 3 ファイルが適用前と一致し、65 秒待った後も `opnsense_sections_compare.php` で宣言する区分が適用前と一致し、同じ内容が `/conf/backup` の最新の世代にあり、この実行で入れたプラグインが外れ、新しい接続で preflight の 3 区間が通り、複写が消えている | fail (手動の復元手順を表示) |
| `report.yml` | 宣言と実機の一覧 | 宣言外の規則・エイリアス・host override を表示する。check mode では、`changed` になった宣言の要素ごとに、`list` で読んだ実機の値と宣言の値を項目単位で並べて表示する (collection の多くのモジュールは check mode で diff の本文を返さないため) | — |

- Preconditions: API キー・シークレットが空でない (assert)。宣言の権限 ID がすべて `/api/auth/priv/search` の一覧にある (無い ID は `privilege` の取得が 404 で失敗する)。outbound NAT のモードが `hybrid` (`/api/firewall/source_nat/get` の `snat_mode`。`automatic` では `nat_source` が失敗する。2026-12-10 の実測で `nat/outbound/mode` は `hybrid`)。適用用の利用者 `iac` の宣言の権限が、role が使う権限 (`page-filter-api`、`page-filter-snat-api`、`page-firewall-nat-portforward-edit`、`page-firewall-alias-edit`、`page-services-unbound`、`page-services-dnsresolver`、`page-tailscale-config`、`page-services-nodeexporter`、`page-hostdiscovery`、`page-services-dnsforwarder`、`page-system-firmware-manualupdate`、`page-system-usermanager`) をすべて含む (`stage_accounts` が `iac` 自身の権限を外して後の stage と次の実行が失敗するのを防ぐ。含まなければどの変更よりも前に fail する)。API の認証の失敗は再試行しない (下記の `sshlockout`)。
- Postconditions: 冪等。宣言と実機が一致していれば `changed=0` (3.3)。
- Invariants: stage の間は稼働中の pf・Unbound・tailscaled・dnsmasq を変えない。ただし外部の事象 (PPPoE の再接続などで走る `rc.newwanip` が `filter_configure_sync()` と `plugins_configure('newwanip')` を呼ぶ) があればその時点の `config.xml` が載るので、`restore.yml` は読み直しまで行う。例外はプラグインの導入で、`package` は即時に効き、予約の戻しはプラグインを外さない (外すのは `restore.yml`)。プラグインの削除 (`os-isc-dhcp`) は戻しで戻らないため、P2' の単独の実行に限る。stage の間も予約が生きている。
- `apply_system.yml` を stage ではなく commit で行う理由: `<system>` の保存は即座に効き、`reload: false` に当たる段階が無い。予約の後・管理経路の確認の前に置くことで、失敗しても予約が戻す。
- `opnsense_system.php` の書き込み経路: `OPNsense\Core\Config` の `lock()` (LOCK_EX を取り読み直す) → `object()` の変更 → `save()` (`/conf/backup` に世代を作り config_changed のイベントを起こす) → `unlock()`。前例は core の `src/opnsense/scripts/auth/add_user.php`。`write_config()` はロックも読み直しもせず、`config.xml` の直接の置き換えはロック・世代・イベントが抜けるので使わない。`save()` は呼ぶたびに `/conf/backup` に世代を作る (既定上限 100) ので、宣言と実機が一致するときは呼ばない。
- システムの設定の後続処理 (Web UI が保存後に呼ぶものに合わせる): 一般 (ホスト名・ドメイン・DNS サーバー・タイムゾーン) は configd の `service restart timezone`、`service restart hostname`、`dns reload`、`plugins configure dns`、`plugins configure dhcp`、`filter reload`。管理 (Web GUI・SSH・シリアルコンソール) は `filter reload`、`service restart login` (primaryconsole・serialspeed を loader と ttys に反映。loader 側は再起動後に効く)、`dns reload`、`plugins configure dns`、`plugins configure dhcp`、`openssh restart`、webgui の項目が変わったときだけ `webgui restart 3`。NTP サーバーは `service restart ntpd`。
- ISC DHCP の無効化 (`dhcpd/opt2/enable`・`dhcpd/opt6/enable` を外す) も同じ Config のロック経由で行い、`configctl plugins configure dhcp` の後続処理を呼ぶ。全インタフェースで `enable` を外すと dhcpd サービスが登録されなくなり、`configctl dhcpd restart` は何も起こさず dhcpd が動き続ける (本番と使い捨て VM で実測)。`plugins configure dhcp` は dhcpd が無効なとき pid ファイルで dhcpd を止める (実機の `dhcpd.inc` の `dhcpd_dhcp4_configure` で確認)。
- Zenarmor は `/usr/local/opnsense/mvc/app/library/OPNsense/Zenarmor/CLI.php` が Config クラス経由で毎分保存する。ファイルの書き込みは flock で直列になるが、Zenarmor が古い内容を読んだまま保存するとこちらの変更が上書きされうる。そのため保存後の読み直しで検出して fail にする。予約の戻し (`cp` はロックを取らない) も同じ競合を受けるため、`opnsense_rollback.sh` が 65 秒後に読み直して比べ、違えばやり直す。

##### Batch / Job Contract (commit)
- Trigger: 予約は stage の前、反映は stage の全成功の後。check mode ではどちらも実行しない (`apply_system.yml` の `--check` だけは commit の外で実行する)。
- 手順:
  1. preflight の後・stage の前に、SSH で `/conf/config.xml`・`/etc/rc.conf.local`・`/boot/loader.conf.local`・`/usr/local/etc/pkg/repos/mimugmail.conf` を `/tmp/opnsense-iac-preapply/` (mode 0700) へ `cp -p` し、`files/opnsense_rollback.sh` と `files/opnsense_sections_compare.php` を同じ場所に置く。同時に、console-pi の控えのサービスを起動して OPNsense の外の控えも取る (`opnsense_config_backup` の Batch)。ここで求めるのは `config.xml` の控えができたことだけで、控え専用の鍵が未登録のために `AdGuardHome.yaml` の取得だけが失敗しても止まらない。
  2. stage の前に、予約が生きていないことを確かめてから `rm -f /var/run/opnsense-iac-rollback.fired /var/run/opnsense-iac-rollback.done /var/run/opnsense-iac-rollback.failed` で古い目印を消し、SSH で `/usr/sbin/daemon -f -p /var/run/opnsense-iac-rollback.pid -P /var/run/opnsense-iac-rollback.sup.pid /bin/sh -c 'sleep {{ opnsense_stage_rollback_seconds }}; touch /var/run/opnsense-iac-rollback.fired; trap "" TERM; /bin/sh /tmp/opnsense-iac-preapply/opnsense_rollback.sh || touch /var/run/opnsense-iac-rollback.failed; touch /var/run/opnsense-iac-rollback.done'` を起動する (以下「予約」。発火したら目印 `…fired` を置き、以後 TERM を無視する。無視の設定は exec した子にも引き継がれる)。戻しの本体は手順 1 で複写と一緒に置く `files/opnsense_rollback.sh` で、次を行う: (i) `cp -p` で `config.xml` と 3 ファイルを戻し、`install -m 0640 /tmp/opnsense-iac-preapply/config.xml /conf/backup/config-$(date +%s).xml` で世代を作る、(ii) `/usr/local/etc/rc.reload_all`、(iii) `for t in Tailscale NodeExporter Hostdiscovery Dnsmasq; do configctl template reload OPNsense/$t; done`、(iv) `for v in tailscale node_exporter hostwatch dnsmasq; do configctl $v restart; done`、(v) 65 秒 (Zenarmor の保存の 1 周期) 待ってから、`files/opnsense_sections_compare.php` (複写と一緒に置く) で `/conf/config.xml` の宣言する区分 (`opnsense_config_sections` の `managed: true`) を複写と比べる。一致すれば 0 で終わり、違えば (i)〜(v) をやり直す (最大 3 回)。3 回とも一致しなければ 1 で終わり、予約は `…failed` を置く。`rc.reload_all` は `/etc/rc.conf.d/` を作り直さない (使い捨て VM で実測: テンプレートの作り直しを抜くと、`config.xml` は戻っても `/etc/rc.conf.d/tailscaled` の `--advertise-routes` は適用後の値のまま残った)。そのため、宣言する設定のうち `/etc/rc.conf.d/` を生成するテンプレート (`OPNsense/Tailscale`→`tailscaled`、`OPNsense/NodeExporter`→`node_exporter`、`OPNsense/Hostdiscovery`→`hostwatch`、`OPNsense/Dnsmasq`→`dnsmasq`) を作り直し、各サービスを configd の `restart` で再起動する。予約の本体は `cp` の直後に同じ内容を `/conf/backup/config-$(date +%s).xml` (0640) にも書く (`core/backup/download/this` は `/conf/config.xml` ではなく `/conf/backup` の最新の世代を返し、`cp` だけでは却下した設定が最新の世代として控えに残るため)。予約が生きているかは `pgrep -F /var/run/opnsense-iac-rollback.sup.pid` で判定する。取り消しと掛け直しは「生きている かつ `…fired` が無い」ときだけ `pgrep -qF /var/run/opnsense-iac-rollback.sup.pid && [ ! -e /var/run/opnsense-iac-rollback.fired ] && kill -TERM -- -$(cat /var/run/opnsense-iac-rollback.sup.pid)` で行い、監視役の `daemon` のプロセスグループ全体 (`daemon`・`sh`・`sleep`) に送る。予約を掛け直したときは毎回、直後に `pgrep -F /var/run/opnsense-iac-rollback.sup.pid` で新しい予約が生きていることを確かめ、生きていなければ fail する。stage の全成功の後、反映の直前に予約がまだ生きていることを確かめてから取り消し、同じ 2 つの pid ファイルを使う同じコマンドで待ち時間 `opnsense_rollback_seconds` の予約を掛け直す。`…fired` があれば (予約が既に発火していたら。stage が待ち時間を超えた) TERM を送らず、`…done` ができるまで (上限 600 秒) 待ってから `restore.yml` を実行して止まる。600 秒で `…done` ができないか `…failed` があれば、手動の復元手順を表示して fail (発火の後に stage が書いた分が、反映されないまま `/conf/config.xml` に残るため)。
  3. `oxlorg.opnsense.reload` で `alias`、`rule`、`nat_destination`、`nat_source`、`unbound` の順に反映する (変更のあった対象だけ)。続けて、変更のあった対象だけ Unbound 全般 (`unbound` の反映に含まれるときは省く)、node_exporter (`/api/nodeexporter/service/reconfigure`)、Hostwatch (`/api/hostdiscovery/service/reconfigure`) の service reconfigure を行う。Tailscale の `/api/tailscale/service/reconfigure` は使わない (os-tailscale の ServiceController は `reconfigureForceRestart()` を上書きしておらず、reconfigure は stop → `template reload OPNsense/Tailscale` → start を同期で行う。使い捨て VM で応答まで約 11 秒、tailscaled の PID が変わることを実測した。tailnet を経たこの API 呼び出し自体が途中で切れる)。Tailscale の反映は 3b で行う。
  3a. `apply_system.yml` でシステムの設定と ISC DHCP の無効化を適用する (保存したときだけ後続処理を呼ぶ)。続けて、dnsmasq に変更があるときだけ、dhcpd が止まったこと (`pgrep -x dhcpd` が 1 を返す) を最大 20 秒待って確かめ、`dnsmasq` を `oxlorg.opnsense.reload` で反映する。dnsmasq は 67/udp を `*` で待ち受けるため、dhcpd が動いている間は起動に失敗する (本番の実機ログ `failed to bind DHCP server socket: Address already in use`)。待ちが尽きたら fail する (予約が戻す)。
  3b. `rc.conf.local` または Tailscale の設定が変わったときだけ、`configctl template reload OPNsense/Tailscale` で `/etc/rc.conf.d/tailscaled` (起動引数と `tailscaled_env`) を作り直し、tailscaled を再起動する。`configctl tailscale restart` は os-tailscale の configd の action で、`/usr/local/etc/rc.d/tailscaled restart` を実行し、新しい環境変数を効かせる。再起動は適用経路 (tailnet) 自体を切るため、手順 4 の状態の消去と同じ `daemon -f` の切り離しにまとめる (`/usr/sbin/daemon -f /bin/sh -c 'sleep 2; /usr/local/sbin/configctl template reload OPNsense/Tailscale; /usr/local/sbin/configctl tailscale restart; /sbin/pfctl -k <WS>; /sbin/pfctl -k 0.0.0.0/0 -k <WS>'`)。このときは 5 秒ではなく 30 秒待ってから `meta: reset_connection` する。
  3c. 新しい接続で、予約を手順 2 の取り消しと掛け直しで掛け直す (待ち時間 `opnsense_rollback_seconds`)。手順 3〜3b に使った時間を確認の 120 秒から差し引かないため。接続を張り直せなければ掛け直せず、元の予約がそのまま戻す。
  4. 管理経路の確認: 確認の前に、作業機の tailnet のアドレス (実行時に作業機で `tailscale ip -4` で取得。以下 `<WS>`) を送信元とする状態と宛先とする状態 (`pfctl -k <WS>`、`pfctl -k 0.0.0.0/0 -k <WS>`) を消す (pf の reload は既存の状態を残す)。Ansible 自身の SSH もこの状態の 1 つなので、消す処理は `/usr/sbin/daemon -f /bin/sh -c 'sleep 2; /sbin/pfctl -k <WS>; /sbin/pfctl -k 0.0.0.0/0 -k <WS>'` で切り離して起動してすぐ戻り、5 秒待って `meta: reset_connection` で接続を張り直してから確認する。確認は必ず新しい接続で行う: (a) 作業機から `ControlPath=none` の新しい SSH で `opnsense` (192.168.1.1:2222) に入れる、(b) 新しい接続で `oxlorg.opnsense.list` (alias) が成功する、(c) 作業機から console-pi へ SSH し、console-pi から新しい接続で外部への HTTPS (`opnsense_verify_checks` の Console の外部 HTTPS の項目) が通る。(c) は新しい pf の状態と outbound NAT を通るため、既存の状態に隠れる WAN 側の規則・`nat_source` の誤りを検出する。状態を消した後に作業機の接続が戻らなければ、確認の失敗として予約に任せる。
  5. 3 つとも成功したら SSH で `pgrep -qF /var/run/opnsense-iac-rollback.sup.pid && [ ! -e /var/run/opnsense-iac-rollback.fired ] && kill -TERM -- -$(cat /var/run/opnsense-iac-rollback.sup.pid)` で予約を取り消し、複写を消す。`…fired` があれば TERM を送らず、`…done` ができるまで (上限 600 秒) 待ってから fail する。600 秒で `…done` ができないか `…failed` があれば、手動の復元手順を表示して fail。
- Idempotency & recovery: 予約は 1 本に限る。既存の予約の判定は pid ファイルの有無ではなく、`pgrep -F /var/run/opnsense-iac-rollback.sup.pid` で監視役の `daemon` が生きているかと、`…fired` が無いかで行う (発火後は戻しを実行中で、TERM を送らない)。取り消しは `kill -TERM -- -$(cat /var/run/opnsense-iac-rollback.sup.pid)` でプロセスグループ全体に送り、`sh` だけ・監視役だけの kill はしない (理由は research.md「`daemon(8)` の予約の取り消しと掛け直し」)。確認に失敗したら予約を残して fail し、OPNsense が 120 秒後に適用前の `config.xml`、全サービスの再読込み、`/etc/rc.conf.d/` の 4 つのテンプレートの作り直しへ戻る。戻しの後に再び preflight が通ることを確かめる手順を表示する。

**Implementation Notes**
- Validation: 初回は `--check --diff` で全件の差分が 0 であることを確かめてから適用する。適用直後の host override の確認は、OPNsense 上で 5353 番の Unbound へ直接問い合わせる (53 番の AdGuard Home は適用前の答えをキャッシュから返すことがある)。53 番を経る端から端までの確認は、AdGuard Home のキャッシュの TTL が切れた後に行う。`report.yml` の宣言外の一覧は `opnsense_unmanaged_ignore` (エイリアス名の一覧。OPNsense の組込みのエイリアス `bogons`・`bogonsv6`・`virusprot`・`sshlockout` 等を理由付きで載せる) を除外する。
- Risks: 戻しの `rc.reload_all` はインタフェースも再設定し、数秒の断がある。戻しは待ち時間中の Zenarmor の書き換えも巻き戻す。作業機が宅内にあり、その tailscale の UDP が OPNsense を経る場合、その下位の UDP の状態は消さない。作業機の宅内側の経路を塞ぐ規則は 120 秒の確認では検出されない。

### 確認

#### `opnsense_verify` role

| Field | Detail |
| --- | --- |
| Intent | 全セグメントの疎通・tailnet 経由の DMZ 到達・外部公開・管理経路を確かめ、基準と比べる |
| Requirements | 2.5 |

**Responsibilities & Constraints**
- 確認項目は `group_vars/opnsense` の `opnsense_verify_checks` に宣言する。各項目は「どこから (`from`: インベントリのホスト、または `opnsense`)」「何を (`tcp` / `https` / `dns` / `pf_states`)」「期待値」を持つ。
- 必須の項目:

| 区分 | from | 確認 |
| --- | --- | --- |
| 管理経路 | localhost | `opnsense` preflight の 3 区間。API の認証の確認は collection を使わず、`ansible.builtin.uri` を作業機 (localhost) から動かして `GET https://192.168.1.1/api/core/firmware/status` を呼ぶ (collection に依存せずに認証だけを確かめるため)。証明書は `opnsense_webgui_cert_pem` を作業機の一時ファイルに書いて `ca_path` で指して検証する |
| Console | console-pi | `192.168.10.1` での名前解決、外部への HTTPS、Gatus の全件が up (`http://127.0.0.1:8080/api/v1/endpoints/statuses`) |
| DMZ | n100 | `192.168.1.1` での名前解決、外部への HTTPS |
| tailnet → DMZ | vps | `hostvars['n100'].ansible_host` の 22 番への TCP |
| DMZ → tailnet | n100 | `100.109.6.7:22` への TCP (netstack の罠の方向) |
| 外部公開 | vps | 公開しているホスト名 (`terraform/cloudflare_dns.tf` の `vps_hosts` と `terraform/cloudflare_zero_trust.tf` の Console の公開名) への HTTPS の応答コード |
| LAN / Private / IoT | opnsense | その時点で DHCP を担うデーモン (P2' の前は ISC の `dhcpd`、後は dnsmasq。`opnsense_dnsmasq` の `enabled` で決める) が動いていて、opt2・opt6 で DHCP を待ち受けている (`sockstat -4l` の 67/udp)。`192.168.99.0/24` (lan、igc1)・`192.168.20.0/24` (opt2、VLAN30)・`192.168.40.0/24` (opt6、VLAN40) をそれぞれ送信元とする状態のうち、比較の時点で作られたもの (`pfctl -vss` の `age 時:分:秒` が apply からの経過時間より短いもの) の件数は記録するだけで、0 件でも失敗にしない (LAN には端末が無く、Private・IoT の端末の通信は断続的で、時間窓に通信がある保証が無いため。2026-12-20 の実機で確認)。pf の reload は既存の状態を残すので、古い状態は数えない |

- 名前解決の確認は `192.168.10.1` / `192.168.1.1` の 53 番 (AdGuard Home) へ問い合わせ、AdGuard Home が 5353 番の Unbound へ転送する経路 (クライアント → AdGuard Home 53 → Unbound 5353) ごと確かめる。
- 基準の取得 (`opnsense_verify_mode: baseline`) は結果を作業機の一時ディレクトリに保存し、比較 (`compare`) は同じ項目が同じ結果であることを確かめる。
- 基準は必須の項目がすべて成功したものに限る。基準の取得で必須の項目が 1 つでも失敗したら、変更の前で止まる。
- 基準の取得と比較は P2 (移行) の中で `playbooks/opnsense_migrate.yml` が `opnsense_verify` role を呼んで行う。基準は取り込みの前に取り、比較は apply の後に行う。比較が 1 つでも失敗したら、P2 の戻し (取り込み前の複写からの復元) を行う。

**Contracts**: Batch [x]

**Implementation Notes**
- Risks: 送信元の状態による確認は「通信が流れていること」の証拠であり、特定の端末からの到達を確かめるものではない。

### 退避

#### `opnsense_config_backup` role (console-pi)

| Field | Detail |
| --- | --- |
| Intent | `config.xml` と `AdGuardHome.yaml` を OPNsense の外 (console-pi の HDD) へ定期的に取り寄せる |
| Requirements | 2.5, 5.1 |

**Responsibilities & Constraints**
- `mail_backup` の destination 側と同じ形 (systemd の service + timer、`OnFailure=notify-failure@%n.service`、`.partial` に書いて検証後に改名、世代保持)。
- 取得: `GET https://192.168.10.1/api/core/backup/download/this`。資格情報は控え専用の利用者 (`page-diagnostics-configurationhistory` のみ) の API キー。`curl -K -` で標準入力から渡し、引数に載せない (`systemd_failure_notify` と同じ理由)。証明書は `opnsense` と同じ証明書ファイルで検証する。
- AdGuard Home の設定の取得: `config.xml` の外にある `/usr/local/AdGuardHome/AdGuardHome.yaml` を SSH (`192.168.10.1:2222`) で取り寄せる。このファイルは AdGuard Home の管理者のパスワードハッシュを含むので、`config.xml` と同じ扱い (同じ置き場所・権限 0600・世代の数) にする。取り寄せには控え専用の ed25519 の鍵を使う。`opnsense_config_backup` が console-pi で鍵を作り (秘密鍵は控えのサービスの利用者だけが読める 0600)、公開鍵を表示する。運用者がそれを root の Authorized keys に `restrict,command="cat /usr/local/AdGuardHome/AdGuardHome.yaml"` を前に付けて載せる (OPNsense は Authorized keys を `authorized_keys` にそのまま書き出すので、オプションが効く)。鍵が漏れても、このファイルを読む以外のことはできない。鍵が未登録の間は、`AdGuardHome.yaml` の取得だけが登録の手順を示して失敗し、`config.xml` の控えは続ける。
- 検証: `config.xml` は XML として読めること (`python3 -c` の `xml.etree`)、ルート要素が `opnsense` であること。
- 世代: 直前の世代と内容が同じなら保存しない (Zenarmor の書き換えが無い日に同じものを積まない)。保持は 14 世代 (`mail_backup` と同じ数)。`config.xml` と `AdGuardHome.yaml` で別々に数える。
- 置き場所: `/var/backups/opnsense-config/` (root:root 0700、ファイルは 0600)。console-pi の root は USB の HDD。宅内の控えなので暗号化しない (運用者の方針)。
- 宅外へは置かない。宅外への保存は本 spec の範囲外。

**Contracts**: Batch [x]

##### Batch / Job Contract
- Trigger: timer (`*-*-* 03:40:00`) と、`opnsense` の commit の手順 1 と P2 (移行) の取り込みの前の `systemctl start opnsense-config-backup.service`。
- Output: `/var/backups/opnsense-config/config-<UTC時刻>.xml` と `/var/backups/opnsense-config/AdGuardHome-<UTC時刻>.yaml`。
- Idempotency & recovery: 失敗した回は何も消さない (保持の削除は新しい世代を置いた後だけ)。

## Data Models

### 宣言のスキーマ (`group_vars/opnsense/main.yml`)

| 変数 | 要素 | 必須の項目 | 備考 |
| --- | --- | --- | --- |
| `opnsense_plugins` | プラグイン | `name`、`check_only` (任意) | `state: present` が基本。`os-isc-dhcp` は P2' の切り替えの確認の後に `state: absent` で明示して外す (要件 4.3 の「明示しない限り削除しない」に沿う)。2026-12-10 時点の導入済み 13 件 (`os-adguardhome-maxit`、`os-c-icap`、`os-clamav`、`os-ddclient`、`os-isc-dhcp`、`os-node_exporter`、`os-sensei`、`os-sensei-agent`、`os-sensei-updater`、`os-squid`、`os-sunnyvalley`、`os-tailscale`、`os-wol`)。`os-adguardhome-maxit` だけ `check_only: true` (有無の確認だけ)。版は宣言しない |
| `opnsense_api_users` | 利用者 | `name`、`privileges`、`description` | 適用用 (`iac`) と控え用 (`config-backup`) の 2 件。キーは扱わない (bootstrap) |
| `opnsense_aliases` | エイリアス | `name`、`type`、`content`、`description` | `oxlorg.opnsense.alias` の引数名 |
| `opnsense_filter_rules` | MVC 規則 | `description` (一意)、`sequence`、`interface`、`action`、`source_net`、`destination_net`、`destination_port`、`protocol` | `interface` は OPNsense の内部名。lan=igc1 `192.168.99.1/24`、opt1=pppoe1 (igc0 の VLAN 7、WAN)、opt2=Private VLAN30 `192.168.20.1/24`、opt3=Console VLAN20 `192.168.10.1/24`、opt4=DMZ VLAN10 `192.168.1.1/24`、opt5=lagg0 (igc2+igc3)、opt6=IoT VLAN40 `192.168.40.1/24`、opt7=tailscale0 |
| `opnsense_dnat_rules` | Destination NAT | `description`、`enabled`、… | 現状 4 件 (すべて無効) |
| `opnsense_snat_rules` | Source NAT | `description`、… | 移行後の 1 件 |
| `opnsense_unbound_host_overrides` | host override | `hostname`、`domain`、`record_type`、`value`、`description` (`hostname`・`domain`・`record_type` の組は一意) | 現状 7 件。5353 番の Unbound の設定で、クライアントには 53 番の AdGuard Home を経て届く |
| `opnsense_unbound_general` | Unbound の全般設定 | `oxlorg.opnsense.unbound_general` の引数名の全項目 | 指定しない項目はモジュールの既定値に戻る (使い捨て VM で 1 項目だけ指定したら `dns64_prefix` が既定値に変わった) ので、全項目を P3 で実機から読み出して書く |
| `opnsense_tailscale` | Tailscale の設定 | `/api/tailscale/settings` の項目 (`subnets` を除く) | 値は P3 で実機から読み出して書く |
| `opnsense_tailscale_subnets` | Tailscale の広告するルート | `subnet` (照合キー、一意)、`description` | `192.168.1.0/24` (DMZ)。値は P3 で実機から読み出して書く。`192.168.10.0/24` (Console) を含めない (1.3。preflight が assert する) |
| `opnsense_node_exporter` | node_exporter の設定 | `/api/nodeexporter/general` の項目 | 値は P3 で実機から読み出して書く |
| `opnsense_hostwatch` | Hostwatch の設定 | `/api/hostdiscovery/settings` の項目 | 値は P3 で実機から読み出して書く |
| `opnsense_dnsmasq` | dnsmasq の general | `enabled`、`interfaces` (`[Private, IoT]`。表示名)、`port` (`0`) | DNS 機能を止める。指定しない項目はモジュールの既定値に戻るので、全項目を P2' で実機から読み出して書く |
| `opnsense_dhcp_ranges` | DHCP の範囲 | `description` (照合キー、一意)、`interface` (表示名)、`start_addr`、`end_addr` | opt2・opt6 の 2 件。値は P2' で ISC DHCP の設定から読み出して書く。ただし opt2 の ISC DHCP の範囲は `192.168.20.1` から始まり OPNsense 自身のアドレスと重なるため、始まりは `192.168.20.2` にする |
| `opnsense_dhcp_options` | DHCP のオプション | `description` (照合キー、一意)、`interface` (表示名)、`option` (番号)、`value` | ゲートウェイ・DNS サーバー・番号指定のオプション。値は P2' で ISC DHCP の設定から読み出して書く |
| `opnsense_isc_dhcp_disabled_interfaces` | インタフェース名の一覧 | — | `[opt2, opt6]`。`opnsense_system.php` が `dhcpd/<if>/enable` を外す。`config.xml` の要素名なので内部名で書く (dnsmasq 系の宣言は表示名で、名前の種類が違う) |
| `opnsense_system` | システムの設定 | `hostname`、`domain`、`dnsserver` (一覧)、`dnsallowoverride`、`timezone`、`timeservers`、`ntpd` (`<ntpd>` の項目。P3 で実機から読み出して書く)、`webgui` (`protocol`、`ssl_certref`、`althostnames`)、`ssh` (`enabled`、`port`、`permitrootlogin`、`passwordauth`)、`primaryconsole`、`serialspeed`、`tailscale_login_server` (`OPNsense/tailscale/authentication/loginServer`。既定 `https://controlplane.tailscale.com`) | `ssh.group` は含めない (宣言しない項目)。値は P3 で実機から読み出して書く。`opnsense_system.php` が扱う。user/group は `iac`・`config-backup` を `opnsense_api_users` で扱い、root は宣言しない |
| `opnsense_config_sections` | `config.xml` の区分 | `path`、`managed` (真偽)、`reason` (`managed` が偽のとき必須) | 下記の初期値。`sections.yml` が使う |
| `opnsense_rc_conf_local` | 文字列 | — | `export TS_DEBUG_NETSTACK_SUBNETS=0` |
| `opnsense_loader_conf_local` | 文字列 | — | `console="comconsole,vidconsole"` と `comconsole_speed="115200"` の 2 行 (2026-11-29 の実機の内容) |
| `opnsense_mimugmail_repo_conf` | 文字列 | — | `/usr/local/etc/pkg/repos/mimugmail.conf` の内容。url `https://opn-repo.routerperformance.net/repo/${ABI}`、`enabled: no` |
| `opnsense_unmanaged_ignore` | エイリアス名と理由 | `name`、`reason` | report の除外 |
| `opnsense_verify_checks` | 確認項目 | `name`、`from`、`kind`、`target`、`expect` | `opnsense_verify` |

### `opnsense_config_sections` の初期値 (2026-12-10 の実機)

| 分類 | 区分 (`path`) | 理由 |
| --- | --- | --- |
| 宣言する | `filter`、`nat`、`OPNsense/Firewall` (エイリアス等)、`OPNsense/unboundplus`、`OPNsense/tailscale` (`settings` と `authentication` の `loginServer`。`preAuthKey` は宣言しない)、`system/firmware` (`plugins` は `opnsense_plugins` で扱う。`mirror`・`flavour`・`type`・`subscription` は空 = 既定)、`OPNsense/NodeExporter`、`OPNsense/Hostwatch`、`dnsmasq`、`ntpd` (NTP の `prefer` 等。`opnsense_system.ntpd` で扱う)、`system` | `system` は宣言する項目に限る。user/group は `iac`・`config-backup` を `user` モジュールで扱い、root は宣言しない |
| 宣言しない | `OPNsense/Firewall` の `Category`・`Lvtemplate` | 空 (2026-12-10 の実機で 0 件)。`Lvtemplate` は Web UI の一覧の表示設定 |
| 宣言しない | `system` の `<ssh><group>` | 26.7.11 では読まれない (`openssh.inc` で `AllowGroups wheel` が固定) |
| 宣言しない | `interfaces`、`vlans`、`laggs`、`ppps`、`virtualip`、`gres`、`gifs`、`bridges`、`OPNsense/Interfaces`、`OPNsense/Gateways` | 要件の範囲外 (管理経路を失う) |
| 宣言しない | `OPNsense/Zenarmor`、`sysctl`、`OPNsense/cron` | 他の製品が自動で書く (`sysctl` は Zenarmor の netmap の tunable 5 件、`OPNsense/cron` は ids の更新と Zenarmor の periodicals の 2 件) |
| 宣言しない | `OPNsense/proxy`、`OPNsense/clamav`、`OPNsense/cicap`、`OPNsense/adguardhome` | 要件の範囲外 (設定内容) |
| 宣言しない | `dhcpd` | P2' の後は使わない (ISC DHCP は無効化する) |
| 宣言しない | `cert`、`ca`、`OPNsense/trust` | Web GUI の証明書。秘密鍵を含み P0 の手作業で作る |
| 宣言しない | `OPNsense/monit`、`OPNsense/IDS`、`OPNsense/Kea`、`OPNsense/IPsec`、`OPNsense/Swanctl`、`OPNsense/OpenVPN`、`OPNsense/OpenVPNExport`、`OPNsense/wireguard` (インスタンス 0)、`OPNsense/DynDNS` (アカウント 0)、`OPNsense/captiveportal`、`OPNsense/TrafficShaper`、`OPNsense/Netflow`、`OPNsense/Syslog` (送り先 0)、`OPNsense/SystemHealth`、`snmpd`、`hasync`、`theme`、`revision`、`OPNsense/DHCRelay`、`OPNsense/radvd`、`ifgroups`、`staticroutes`、`wireless`、`wol`、`openvpn`、`dhcpdv6`、`syslog` | 無効または空 (後ろの 9 区分は 2026-12-10 の実機で子要素 0 件) |

### 移行の検証データ
- `pfctl -sr` と `pfctl -sn` の出力を移行の前後で取得し、`label "…"`・`ridentifier <数>`・`rlabel "…"` を除いて空白を詰める。pf が無名テーブルに付ける名前 (`<__automatic_<16 進>_<数>>`) は規則の読み込みのたびに変わるので、`pfctl -t <名前> -T show` で得た中身 (並べ替えた要素の列) に置き換えて比べる。合格条件は「`on <インタフェース>` ごとの順序付きの並びが一致し、`on` の無い規則 (floating) の並びが一致する」。出力は作業機の一時ディレクトリに置き、リポジトリに入れない (1 回限りの作業のため)。

## Error Handling

### Error Strategy
- **到達できない (1.4)**: preflight で区間名を付けて止まる。書き込み前なので戻す物は無い。
- **認証の失敗**: SSH と Web GUI/API の認証に数回失敗すると、OPNsense の `sshlockout` に送信元 (作業機の tailnet のアドレス) が入り、作業機からの 443 と 2222 が両方塞がる。控え (`opnsense_config_backup`) の SSH・API の失敗では console-pi (`192.168.10.100`) が入りうる。preflight は認証の失敗で即座に止まり再試行しない。塞がった場合は console-pi のシリアル (`/dev/ttyUSB0`) から `pfctl -t sshlockout -T flush` で解く (manual-operations に記録)。
- **stage の失敗 (4.2)**: 適用前の複写 (`config.xml` と 3 ファイル) を `opnsense_rollback.sh` で書き戻して稼働中の設定を読み直し、この実行で入れたプラグインを外して止まる。失敗したタスク名と宣言の要素 (`description` / `name`) を表示する。
- **stage の途中で到達できなくなる**: Ansible はホストを unreachable として扱い、`restore.yml` を実行できない。予約が待ち時間 (`opnsense_stage_rollback_seconds`) の後に適用前へ戻す。playbook は失敗時に、待ち時間の後に preflight だけを再実行して戻ったことを確かめるコマンドを表示する。
- **反映後に管理経路を確かめられない (4.1)**: 予約を残して止まる。120 秒後に OPNsense が戻す。playbook は「待ってから preflight だけを再実行して戻ったことを確かめる」コマンドを表示する。
- **戻しも効かない**: 作業機からは何もできない。manual-operations のコンソールからの復元 (OPNsense のコンソールメニューの「Restore a backup」、または `cp` + `rc.reload_all`) に従う。
- **控えの失敗**: `OnFailure` で Discord へ通知する (既存の `notify-failure@`)。

### Monitoring
- 既存の Gatus の `opnsense` (Web UI の外形) と `kanidm-ldaps-dns` (host override の解決) はそのまま使う。`kanidm-ldaps-dns` は `192.168.10.1` の 53 番 (AdGuard Home) へ問い合わせるので、Unbound の host override を AdGuard Home 越しに見る。
- 自己署名の Web GUI の証明書の期限切れは、既存の `host_health_cert_checks` の `opnsense-admin` (`ansible/inventory/group_vars/console/main.yml`、`192.168.10.1:443`) が検知する。
- 控えの失敗は `systemd_failure_notify`。

## Testing Strategy

- **静的検査**: `ansible-lint playbooks/opnsense.yml playbooks/opnsense_migrate.yml playbooks/opnsense_verify.yml`、`ansible-inventory --list` のパース、宣言の assert (規則の説明の一意性、host override の (`hostname`、`domain`、`record_type`) の一意性)。
- **差分の確認 (3.3, 3.4, 3.5)**: 移行直後に `--check --diff` で差分 0。適用を 2 回続けて 2 回目が `changed=0`。Zenarmor の周期を 1 回跨いで再度 `--check` が差分 0。
- **自動の戻し (4.1)**: 管理経路を塞がない無害な規則 (無効の規則 1 件の追加) で、commit の確認を意図的に失敗させる実行 (`opnsense_commit_force_fail: true`、検証専用の変数) を 1 回行い、120 秒後に規則が消えて preflight が通ること、`core/backup/download/this` の SHA-256 が `/conf/config.xml` と一致することを確かめる。
- **予約の取り消しと掛け直し (4.1)**: `daemon -f -p /var/run/opnsense-iac-rollback.pid -P /var/run/opnsense-iac-rollback.sup.pid` で掛けた予約を `kill -TERM -- -$(cat /var/run/opnsense-iac-rollback.sup.pid)` で取り消した後、`daemon`・`sh`・`sleep` が残らず、2 つの pid ファイルが消え、本体が実行されないこと。同じ pid ファイルで直後に掛け直せて、`pgrep -F /var/run/opnsense-iac-rollback.sup.pid` が新しい pid を返すこと。取り消さない予約は待ち時間どおりに発火し、SSH のセッションの終了後も残ること。`pgrep -qF … &&` の判定で pid ファイルが無いときに取り消しを飛ばす分岐は未実測。発火後 (`…fired` がある間) に取り消しのコマンドを実行しても TERM が送られず、本体が最後まで走って `…done` ができること。発火中にプロセスグループへ TERM を直接送っても本体が最後まで走ること。この 2 点は使い捨て VM (FreeBSD 15.1) で確かめた (research.md「`daemon(8)` の予約の取り消しと掛け直し」)。
- **戻しと Zenarmor の競合 (4.1)**: 使い捨て VM で、予約の発火の直前に Config を読み込み、`cp` の後に保存する PHP (Zenarmor の古い内容での保存を模す) を走らせ、`opnsense_rollback.sh` が 65 秒後の比較で検出してやり直し、宣言する区分が適用前と一致して終わること。3 回とも競合させたら `…failed` が置かれ、commit が fail すること。
- **commit の確認の経路 (4.1)**: 状態を消す処理を `daemon -f` で切り離して起動し、`meta: reset_connection` の後の (a)(b) が通ること。使い捨て VM では自分の状態を消しても SSH が切れなかったので、tailnet 経由で切れる場合の挙動は本番の最初の適用で確かめる。
- **stage 中の切断 (4.1, 4.2)**: stage の途中で作業機の SSH と API の接続を切り、予約の待ち時間の後に `/conf/config.xml` が適用前と同じハッシュに戻ることを確かめる。
- **途中の失敗 (4.2)**: 不正な値の規則を宣言に足して実行し、`/conf/config.xml` が適用前と同じハッシュで止まり、予約が残っていないことを確かめる。
- **システムの設定 (3.3, 3.4, 3.5)**: `opnsense_system.php` の 2 回目の実行で `save()` が呼ばれず `/conf/backup` の世代が増えないこと。check mode で保存しないこと。Zenarmor の上書きを模した読み直しの不一致 (保存の直後に別のプロセスが古い内容で書き戻す) で fail すること。使い捨て VM で確かめる。
- **区分の分類 (3.7, 3.8)**: `sections.yml` が `opnsense_config_sections` に無い区分 (テスト用に足した区分) を警告として報告し、適用は止めないこと。使い捨て VM で確かめる。
- **dnsmasq (3.1)**: `port: 0` で 53 番を待ち受けないこと (`sockstat -4l`)。使い捨て VM では確かめた。本番の P2' でも確かめる。
- **DHCP の切り替え (3.1)**: P2' の後に opt2・opt6 の端末がリースを取れること。本番の P2' で確かめる。
- **控え (5.1)**: timer と即時実行の両方で `config.xml` と `AdGuardHome.yaml` の世代ができ (どちらも 0600)、同じ内容なら増えないことを確かめる。 控え専用の鍵で、ファイルの中身以外のコマンド・端末・ポート転送が拒まれることを確かめる。

## Security Considerations
- 適用用の利用者 `iac` はファームウェアの権限 (任意のパッケージの導入) と利用者管理の権限を持つため、実質的に管理者と同等である。root ではない専用の利用者にする (1.2) が、権限を絞った効果は「操作の記録が root と分かれる」ことに留まる。
- tailscale0 の規則 `100.64.0.0/10 → 192.168.1.0/24` により、tailnet の全ノードが OPNsense の Web GUI (443) と SSH (2222) に届く (既存の状態。本 spec はこれを適用経路に使い、変えない)。
- 控え用の利用者 `config-backup` は `page-diagnostics-configurationhistory` だけを持つ。この権限は `revert_backup` と `delete_backup` も含む。キーは console-pi の `EnvironmentFile` (root 0600) に置く。
- `opnsense_system.php` は root で動き Config を書く。スクリプトはリポジトリの固定の内容だけを送り、入力は宣言の JSON (`ansible.builtin.command` の `stdin`) に限る。
- `config.xml` にはパスワードハッシュ・鍵・PPPoE の資格情報が入る。`AdGuardHome.yaml` には AdGuard Home の管理者のパスワードハッシュが入るので、`config.xml` と同じに扱う。console-pi の控えは root 0700 の置き場所に置き (ファイルは 0600)、リポジトリにも Discord にも出さない。

## Migration Strategy

```mermaid
flowchart TD
    P0[P0 bootstrap API users keys root SSH key] --> P1[P1 inventory preflight backup on console-pi]
    P1 --> P2[P2 migrate legacy rules and outbound NAT]
    P2 --> P2d[P2' switch Private and IoT DHCP to dnsmasq]
    P2d --> P3[P3 declarations and check mode zero diff]
```

- **P0 (手作業、manual-operations に記録。運用者の承認済み)**: Web UI の System: Trust: Certificates で自己署名の証明書 (SAN: `IP:192.168.1.1`、`IP:192.168.10.1`、`DNS:OPNsense.internal`) を作り、System: Settings: Administration の SSL Certificate をそれに切り替えて、証明書を `opnsense_webgui_cert_pem` に書く (Web GUI が再起動して数秒切れる。既存の Caddy の `opnsense-admin` と Gatus の `opnsense` は証明書を検証しないので影響しない。戻しは Administration の証明書を元のものに切り替える)。利用者 `iac` と `config-backup` を作り、宣言と同じ権限を付け、API キーを発行して Infisical に登録する。root の Authorized keys (Web UI の System: Access: Users の欄。`config.xml` の `authorizedkeys`) に作業機の接続鍵 (`ANSIBLE_SSH_PRIVATE_KEY` の公開鍵) を足す。`/root/.ssh/authorized_keys` は `rc.reload_all` と再起動のたびに `config.xml` から作り直されるので、直接は書かない。以後、2 つの利用者の権限は `stage_accounts.yml` が宣言から合わせる。
- 前提: OPNsense は運用者が Web UI (System: Firmware) で 25.7.11_9 → 26.1.2 → 26.1.11 → 26.7.7 → 26.7.11 と手動で更新済み (2026-12-10 時点で 26.7.11 より新しい版は無い)。経路と各段の確認は manual-operations に記録する (2.1, 2.2)。
- **P1**: 適用経路と控えを先に用意する。`opnsense_config_backup` を動かし、表示された控え専用の公開鍵を、運用者が Web UI の root の Authorized keys に `restrict,command="cat /usr/local/AdGuardHome/AdGuardHome.yaml"` を付けて載せる (手作業、manual-operations に記録)。載せた後、SSH で `configctl auth sync user root` を実行して `/root/.ssh/authorized_keys` に反映させ (Web UI の保存の直後はまだ古い)、控えの即時実行で `AdGuardHome.yaml` の世代ができることを確かめる。
- **P2 (`playbooks/opnsense_migrate.yml`)**: 実行は 2 回に分ける。1 回目 (`opnsense_migrate_phase: export`) は (1)(2) の取得だけを行い、CSV を作業機の一時ディレクトリに書く。運用者がその CSV に説明を書く (手作業はこれだけ)。2 回目 (`opnsense_migrate_phase: apply`) は書いた CSV のパスを `opnsense_migration_rules_csv` で受け取り、(3) 以降を 1 回の実行で行う。手順は次のとおり。26.7.11 で、(1) pf の出力を取得、(2) `GET /api/firewall/migration/download_rules` で CSV (`;` 区切り) を取得し、説明が空の 25 件に一意の説明を書き込む、(3) 取り込みの前に、`opnsense_verify` の基準を取り (`opnsense_verify_mode: baseline`)、インタフェースを 1 つだけ持つ floating の legacy 規則を数える (26.7.11 の MVC はインタフェースが 1 つの規則を floating でもインタフェースの規則の優先度 400000 で扱い、legacy の floating は 200000 のため、評価の順序が変わる。2026-12-10 の実測は 0 件)。該当があれば、その規則を移行後もインタフェースが 1 つの floating のまま保てる表し方を決めてから進む。CSV の `sequence` を既存の MVC 規則の最大値より後ろへ、legacy の元の順のまま振り直し (そのままだと MVC の既定の規則の間に入り、pf の順序が変わる)、`POST /api/firewall/filter/upload_rules` (フォーム項目 `payload`) で取り込み、`apply` (この時点で legacy と MVC の両方が pf にある)、(4) `POST /api/firewall/migration/flush` で legacy を削除して `apply`、(5) pf の出力を取得して正規化比較、(6) outbound NAT も同じ手順 (`download_outbound` → `POST /api/firewall/source_nat/upload_rules` → `snat_mode` が `hybrid` であることの確認 → `flush_outbound` → `source_nat/apply`)、`pfctl -sn` を比較。(4) の前に件数 (`count_rules` 29 件・`count_outbound` 1 件) が一致しなければ削除しない。(4) と (6) の `apply` の後に `opnsense_verify` で基準と比べる (`compare`)。(5) が不一致か、比較が 1 つでも失敗したら、この複写から予約と同じ `opnsense_rollback.sh` で戻す (console-pi の控えはこの複写が失われた場合の予備)。`opnsense_migrate.yml` は各実行の最初に `preflight.yml` (予約と複写の残りの確認を含む) を実行する。(3) の取り込みの前に、SSH で `/conf/config.xml`・`/etc/rc.conf.local`・`/boot/loader.conf.local`・`/usr/local/etc/pkg/repos/mimugmail.conf` を `/tmp/opnsense-iac-preapply/` (mode 0700) へ `cp -p` で 1 回だけ複写する (取り込み前の状態)。(3)(4)(6) の予約はすべてこの同じ複写へ戻し、途中で複写を取り直さない。予約の待ち時間は 900 秒 (`opnsense_stage_rollback_seconds` の既定と同じ)。基準の取得 (`opnsense_verify_mode: baseline`) で所要時間を測り、300 秒を超えたら P2 を始めない (比較が待ち時間内に終わらないため)。予約は、API で取り込み・削除・反映する (3)(4)(6) の各呼び出しの直前に commit の手順 2 の形 (`…fired`・`…done` の目印と `trap "" TERM` を含む `daemon -f -p /var/run/opnsense-iac-rollback.pid -P /var/run/opnsense-iac-rollback.sup.pid …`) で掛け、掛ける前に予約が生きていないことを確かめて古い目印を消し、掛けた直後に `pgrep -F /var/run/opnsense-iac-rollback.sup.pid` で生きていることを確かめ (生きていなければ進まない)、確認の後に `pgrep -qF /var/run/opnsense-iac-rollback.sup.pid && [ ! -e /var/run/opnsense-iac-rollback.fired ] && kill -TERM -- -$(cat /var/run/opnsense-iac-rollback.sup.pid)` で取り消す。CSV の説明を書く作業 (2) は予約の外で行う。移行補助の API (`api/firewall/migration/*`) は 26.7.11 の ACL のどの権限にも無く `page-all` でしか呼べないため、`opnsense_migrate.yml` の各実行 (export・apply) の開始時に `stage_accounts` で `iac` に `page-all` を足し (`opnsense_p2_migration: true` を渡す `opnsense_migrate.yml` だけ)、その実行の終わりに成否に関わらず (`always`) 同じ実行の中で外し、`iac` の権限を読み直して `page-all` が無いことを確かめる (無くならなければ fail)。P2 の間は `iac` が root と同等の API 権限を持つ。
- **P2' DHCP の dnsmasq への切り替え (Private・IoT)**: (1) 実機の ISC DHCP の opt2・opt6 の値 (範囲・ゲートウェイ・DNS・番号指定のオプション) を読んで `opnsense_dhcp_ranges`・`opnsense_dhcp_options` に書く。dnsmasq の opt2 に残っている範囲 1 件 (`192.168.30.2`〜`192.168.30.254`、説明は空。2026-12-14 の実機) は、宣言の `description` と照合されないと別の範囲として残り重複する。そのため、(1) で読んだその範囲の `description` を `opnsense_dhcp_ranges` に `state: absent` の要素として明示して消し、宣言の範囲を作る (4.3)。その `description` が空のときは、`description: ''` が説明の空の範囲のうち一覧の先頭を上書き・削除する (使い捨て VM で実測。空の範囲が 1 件だけなら、その 1 件を正しく扱い、2 回目は `changed=0`) ので、role は実機の説明の空の範囲が 2 件以上ないことを assert してから消す (消した後の再実行では 0 件になり、モジュールは何もしない)。(2) playbook の同じ commit の中で dnsmasq を有効にし、`opnsense_system.php` と同じ Config のロック経由で `dhcpd/opt2/enable`・`dhcpd/opt6/enable` を外して `configctl plugins configure dhcp` で dhcpd を止め (`dhcpd restart` は全インタフェースを無効にすると何もしない)、dhcpd が 67/udp を手放してから dnsmasq を反映する (順序は commit の手順 3a) (ISC DHCP の無効化は宣言の `opnsense_isc_dhcp_disabled_interfaces: [opt2, opt6]` で表し、PHP スクリプトが扱う)。(3) `opnsense_verify` で Private・IoT の DHCP の応答を確かめる。1 つでも失敗したら、(2) の commit の前に取った複写 (`/tmp/opnsense-iac-preapply/`) から `opnsense_rollback.sh` で戻す (commit の管理経路の確認は DHCP の失敗を検出しないため)。そのため (2) の実行では commit の手順 5 で複写を消さずに残し (`opnsense_keep_preapply: true`)、(3) が成功してから消す。(4) 確認の後に `opnsense_plugins` で `os-isc-dhcp` を `state: absent` にして外す。DHCP はこの切り替えの数秒止まる。dnsmasq は既定で自分のリースに無い端末の更新要求に応答しない。そのため `opnsense_dnsmasq` に `dhcp_authoritative: true` を宣言し、ISC DHCP の権威的な応答を引き継ぐ。範囲は同じなので、端末は同じアドレスで更新される。
- **P3**: 実機の値を読み出して宣言に書き、`--check --diff` で差分 0 を確かめる。host override を宣言の外のものとして書いたコメントと Gatus の `kanidm-ldaps-dns` の `description` を直す。

## Open Questions / Risks
- 確定 (2026-12-09): console-pi に `picocom`・`minicom`・`screen` は無い。本 spec の差分として console-pi に `picocom` を宣言して入れる。
- 確定 (2026-12-09、使い捨ての VM の 26.7.11): 固定コミットの `alias`・`rule`・`nat_source`・`nat_destination`・`unbound_host`・`user`・`privilege`・`package`・`reload`・`list` は、上記の指定 (`match_fields`、`privilege:` の一本化、`snat_mode`) のもとで check の差分・適用・2 回目 `changed=0`・check の差分 0 を満たす。移行補助の endpoint、戻しの `daemon` (SSH のセッションの終了後も残る、`kill -TERM -- -$(cat /var/run/opnsense-iac-rollback.sup.pid)` で取り消せて同じ pid ファイルですぐ掛け直せる、`config.xml` と 2 ファイルが戻る) も同じ VM で確かめた。check mode の多くのモジュールは diff の本文を返さず `changed` だけを返す。
- 確定 (2026-12-10、使い捨ての VM の 26.7.11): `dnsmasq_general`・`dnsmasq_range`・`dnsmasq_option`・`unbound_general` は check の差分・適用・2 回目 `changed=0`・check の差分 0 を満たす。`dnsmasq_range` は `description` だけで照合する (同じ説明なら更新、別の説明なら追加)。`raw` の get は `changed=0`、set は毎回 `changed` (get と比べてから set する)。予約の本体が `/etc/rc.conf.d/tailscaled` を適用前の内容に戻し tailscaled を再起動すること、テンプレートの作り直しを抜くと戻らないこと、`/api/tailscale/service/reconfigure` が同期で tailscaled を再起動することも同じ VM で確かめた。
- 未実測: 本番の 29 件の規則での移行 (VM は 2 件)。本番の P2 の手順の中で確かめる (pf の比較と `opnsense_verify` の比較が合格条件)。
