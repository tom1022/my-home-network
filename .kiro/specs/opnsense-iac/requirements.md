# Requirements Document

## Project Description (Input)
OPNsense の設定を Ansible (oxlorg.opnsense, REST API) で IaC 化する。現状は OPNsense 25.7・フィルタ規則は legacy 形式のみ・API キー無し。

## Introduction

OPNsense はホームラボの全セグメント (DMZ / Console / Private / IoT / LAN) とインターネット接続を束ねるルータ兼ファイアウォールである。現在 OPNsense はリポジトリの宣言の外にあり、設定はすべて Web UI の手作業で、記録は steering と各 spec の `manual-operations.md` に散在している。

2026-11-29 時点の調査 (console-pi を踏み台にした読み取りのみ) で、次のことが分かっている。

- 版は 2026-12-10 に運用者が Web UI で 25.7.11_9 → 26.1.2 → 26.1.11 → 26.7.7 → 26.7.11 (FreeBSD 15.1) と更新済みで、これが最新の版である。フィルタ規則は更新後も 29 件すべてが legacy 形式で、MVC 形式は 0 件。legacy 形式の規則は REST API で変更できない。26.7 では MVC 形式が既定で、legacy 形式からの移行補助がある
- 規則 29 件のうち 25 件は説明が空欄で、宣言と突き合わせる名前が無い
- REST API のキーは 0 件で、ユーザーは root のみ
- Zenarmor が `config.xml` を定期的に書き換える (毎分の cron、netmap 系 tunable の自動追加)
- DHCP は ISC dhcpd (legacy)。Web UI の管理外の設定が `/etc/rc.conf.local` (Tailscale の netstack 無効化) と `/boot/loader.conf.local` (シリアルコンソール) の 2 ファイルにある
- 作業機から OPNsense の Console セグメント側のアドレス (`192.168.10.1`) へは届かない。tailnet からは DMZ 側のアドレス (`192.168.1.1`) の Web UI・API (443) と SSH (2222) に届く。tailscale0 の規則 `pass in quick on tailscale0 inet from 100.64.0.0/10 to 192.168.1.0/24` の宛先が OPNsense 自身の DMZ のアドレスを含むためである (2026-12-10 の実測)
- `config.xml` の履歴は OPNsense 内の `/conf/backup` にだけあり (100 件)、OPNsense の外に控えは無い

本 spec の目標は、OPNsense の IaC 化である。最新の版の上で legacy 形式の規則を MVC 形式へ移して設定を REST API で扱える形にし、作業機から宣言的に適用できる状態にする。

## Boundary Context

- **In scope**: 最新の版への更新の記録と legacy 規則の MVC 形式への移行、REST API の管理用資格情報の整備、作業機からの適用経路、Private・IoT の DHCP の ISC DHCP から dnsmasq への移行、フィルタ規則・NAT・エイリアス・Unbound の全般設定と host override・Tailscale・node_exporter・Hostwatch の設定・DHCP (Private・IoT、dnsmasq) の設定・システムの設定 (ホスト名・ドメイン・DNS サーバー・タイムゾーン・NTP サーバー・Web GUI・SSH・シリアルコンソール)・プラグインの導入・Web UI 管理外の 2 ファイルの宣言化、OPNsense の外での設定の控え
- **Out of scope**: UPS の監視・連動停止・電源イベントの通知 (別 spec `ups-graceful-shutdown` が扱う)、インタフェース・VLAN・LAGG・PPPoE の割り当ての宣言化 (誤適用で管理経路ごと失うため、現状の記録に留める)、Zenarmor・squid・ClamAV・c-icap・AdGuard Home の設定内容の宣言化 (導入の有無のみ扱う)、DHCP の Kea への移行 (DHCP は dnsmasq で宣言する)
- **Adjacent expectations**:
  - 既存の `console-pi` (Caddy・ブラウザ端末・Gatus) の構成は `ansible/` の既存の宣言が正であり、本 spec は変更が要る場合に差分だけを持つ
  - Console セグメント (`192.168.10.0/24`) は tailnet に広告しない方針である。本 spec はこれを変えない

## Requirements

### Requirement 1: 作業機からの適用経路と資格情報

**Objective:** As a ホームラボ運用者, I want 作業機から OPNsense の設定を適用したい, so that Web UI の手作業に頼らずに設定を変更・再現できる

#### Acceptance Criteria

1. The OPNsense 構成 shall OPNsense を Ansible のインベントリに載せ、作業機から tailnet を経由して REST API と SSH に到達して適用できる。
2. The OPNsense 構成 shall 適用に用いる REST API の資格情報を root ではない専用の利用者に発行し、Infisical から供給する。
3. The OPNsense 構成 shall Console セグメントを tailnet に広告せず、Private セグメントから Console セグメントへの到達も開けずに適用経路を成立させる。
4. If 適用経路のいずれか (tailnet、REST API、SSH) に到達できない, then the OPNsense 構成 shall 変更を一切加えずに失敗し、到達できなかった区間を報告する。

### Requirement 2: 最新の版の記録と規則の MVC 形式への移行

**Objective:** As a ホームラボ運用者, I want OPNsense を最新の版にして規則を REST API で扱える形式にしたい, so that フィルタ規則と NAT を宣言の対象にできる

#### Acceptance Criteria

1. The OPNsense 構成 shall OPNsense が最新の版 (26.7.11) に更新済みであることと、その経路 (25.7.11_9 → 26.1.2 → 26.1.11 → 26.7.7 → 26.7.11、運用者が Web UI で実施) を記録する。
2. The OPNsense 構成 shall 各段階の更新の後に確かめた項目 (版・サービスの稼働・DNS の応答) と、その段階の前に OPNsense の外へ `config.xml` を退避したかどうかを記録する。
3. When legacy 形式の規則を MVC 形式へ移すとき, the OPNsense 構成 shall 移行前後で pf に読み込まれる規則の効果 (通過・遮断の対象) が同じであることを確認する。
4. The OPNsense 構成 shall 移行後の各規則に、宣言と突き合わせられる一意の説明を付ける。
5. If 移行の後に疎通の確認 (全セグメントの疎通・tailnet 経由の DMZ 到達・外部公開・管理経路) が 1 つでも失敗する, then the OPNsense 構成 shall 移行前の `config.xml` の設定へ戻す。

### Requirement 3: 設定の宣言化

**Objective:** As a ホームラボ運用者, I want OPNsense の設定をリポジトリの宣言から再現したい, so that 設定の現状と変更の経緯をコードで追える

#### Acceptance Criteria

1. The OPNsense 構成 shall フィルタ規則、NAT (port forward / outbound)、エイリアス、Unbound の全般設定と host override、Tailscale・node_exporter・Hostwatch の設定、DHCP (Private・IoT、dnsmasq) の設定、システムの設定 (ホスト名・ドメイン・DNS サーバー・タイムゾーン・NTP サーバー・Web GUI・SSH・シリアルコンソール)、導入するプラグインの一覧を宣言として持ち、その宣言から OPNsense へ適用する。
2. The OPNsense 構成 shall `/etc/rc.conf.local` (Tailscale の netstack 無効化) と `/boot/loader.conf.local` (シリアルコンソール) の内容を宣言として持ち、適用する。
3. When 宣言と実機が一致している状態で適用する, the OPNsense 構成 shall 変更を報告しない (冪等である)。
4. When 適用前に差分を確認する, the OPNsense 構成 shall 変更を加えずに宣言と実機の差分を表示する。
5. While Zenarmor が自身の管理する項目を書き換えている, the OPNsense 構成 shall その書き換えを宣言との差分として報告しない。
6. The OPNsense 構成 shall 宣言にシークレット値を書かず、公開リポジトリに載せられない値は Infisical から供給する。
7. The OPNsense 構成 shall `config.xml` の全区分を、宣言する区分と宣言しない区分 (理由付き) に分けて持つ。
8. When 差分を確認する, the OPNsense 構成 shall 宣言する区分にも宣言しない区分にも無い区分が実機の `config.xml` に現れたら、それを報告する。

### Requirement 4: 適用時の安全

**Objective:** As a ホームラボ運用者, I want 誤った適用で管理経路を失わないようにしたい, so that OPNsense が唯一の境界である構成で自分を締め出さない

#### Acceptance Criteria

1. When フィルタ規則を適用する, the OPNsense 構成 shall 適用後に管理経路 (作業機から tailnet を経た REST API への到達) を確認し、確認できなければ一定時間内に適用前の規則へ自動で戻す。
2. If 適用の途中で失敗する, then the OPNsense 構成 shall 適用前の状態を保ったまま停止し、失敗した項目を報告する。
3. The OPNsense 構成 shall 宣言に無い規則・エイリアス・host override を、運用者が明示しない限り削除しない。

### Requirement 5: 設定の控え

**Objective:** As a ホームラボ運用者, I want OPNsense の設定の控えを OPNsense の外に持ちたい, so that OPNsense が壊れても設定を戻せる

#### Acceptance Criteria

1. The OPNsense 構成 shall `config.xml` の控えを、OPNsense が動いていなくても取り出せる場所に定期的に保存する。
2. Where 控えを宅外に保存する, the OPNsense 構成 shall 控えを暗号化する。
