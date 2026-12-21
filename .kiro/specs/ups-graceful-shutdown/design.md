# Design Document: ups-graceful-shutdown

## Overview

**Purpose**: 停電のとき、UPS (APC Smart-UPS 750) に繋がる OPNsense・n100・hp-z440・akishima・TrueNAS を、電池が尽きる前に決まった順序で正しく止める。商用電源が戻ったら、運用者の操作なしに全台を起動させる。電源の事象は既存の Discord の通知で知らせる。UPS の状態の推移は Home Assistant に記録する。

**Users**: ホームラボの運用者 1 人。宣言を書いて playbook と terraform で適用し、Discord で電源の事象を受け取る。

**Impact**: OPNsense に os-nut を入れて NUT の primary にする。Proxmox ノード 3 台と TrueNAS を secondary にする。OPNsense の停止に「secondary の停止の完了を待つ」フックを足し、停止の最後に UPS の出力を一度切る。console-pi の Gatus に UPS の監視を 3 件足す。稼働中の Home Assistant に NUT 連携を足す。5 台の BIOS を「通電で起動」に揃える。

### Goals
- 電池給電中に残り時間が閾値を下回ったら、Proxmox 3 台 → TrueNAS → OPNsense の順に止め、5 台の停止の完了の後に UPS の出力を切る (2.1〜2.4)
- 停止の途中で電気が戻った場合も、停止の後に戻った場合も、5 台が自動で起動する (3.1〜3.3)
- 電池給電・復電・停止の開始・UPS との通信断を Discord へ通知する (4.1〜4.4)
- 5 台の NUT の設定をリポジトリの宣言から適用する (5.1〜5.3)
- UPS の状態の推移を、追加の費用なしに Home Assistant で見られるようにする (6.1〜6.4)

### Non-Goals
- ONU・L2 スイッチ・console-pi の停止 (UPS の出力に従って落ち、復電で起動する)
- Proxmox の各ゲストの停止順の個別の設計 (ノードの標準の stopall に従う)
- 停電中の稼働の継続、UPS の交換と電池の寿命の管理
- 消費電力 (W) の計測。この UPS の USB HID は電力も負荷率も持たず (実機の記述子で確認済み)、機器の追加なしには測れない

## Boundary Commitments

### This Spec Owns
- OPNsense の NUT の宣言 (`group_vars/opnsense` の `opnsense_nut`)、それを適用する `opnsense` role の `stage_nut.yml`、os-nut のプラグインの宣言の 1 行
- OPNsense の停止フック `/usr/local/etc/rc.syshook.d/stop/50-ups-wait-secondaries` の内容と、それを置く処理 (`stage_nut.yml` の中)、`/etc/rc.conf.local` の `nut_upsshut="YES"` の 1 行 (`opnsense_rc_conf_local` の値に足す)
- `opnsense` role の commit の予約 (自動の戻し) の本体に足す NUT の再生成と再起動の 2 コマンド
- 3493/tcp を通す OPNsense のフィルタ規則 3 件 (DMZ の 4 台から `192.168.1.1`、k3s-agent-z440 から `192.168.1.1`、console-pi から `192.168.10.1`)
- Home Assistant の NUT 連携と、残り時間の統計用のテンプレートセンサー
- Proxmox ノードの nut-client (`nut_client` role と `playbooks/nut_client.yml`)
- TrueNAS の UPS サービスの宣言 (`truenas_ups_config`、`truenas_service` の `ups`)
- Gatus の UPS の 3 件と、それに要る Gatus のテンプレートの拡張 (件ごとの `body`・`interval`・`failure-threshold`)
- 停止を始める閾値と待ち時間の値、その実測と根拠の記録、5 台の BIOS の設定の記録 (`manual-operations.md`)

### Out of Boundary
- OPNsense への宣言の適用の仕組み (経路・事前確認・自動の戻しの流れ・固定 3 件のファイルの宣言)。`opnsense-iac` が持つ
- TrueNAS の導入と `terraform-truenas/` の作成。TrueNAS の導入の spec (`unified-identity-directory`) が持つ
- Proxmox のゲストの構成と、ゲストの停止の timeout の変更
- Gatus の既存の監視対象
- Home Assistant の配備 (`gitops/apps/home-assistant`) と既存の連携

### Allowed Dependencies
- `opnsense-iac` の `opnsense` role と `group_vars/opnsense` の宣言の仕組み。本 spec は宣言の値と `stage_nut.yml` を足し、予約の本体に 2 コマンドを足すだけで、適用の流れ (経路・事前確認・stage・commit の順序) は変えない
- `opnsense-iac` の `opnsense_rc_conf_local` (固定 3 件のファイルの宣言の 1 つ)。値に 1 行を足す
- `terraform-truenas/` (provider `truenas/truenas` 1.9.3)
- Infisical (`infisical run`)、console-pi の Gatus と Discord の通知
- 稼働中の Home Assistant 2026.3.2 (標準の NUT 連携)
- 依存の向き: 宣言 → role / terraform → 各機。secondary から primary へは NUT の TCP の接続だけを張る

### Revalidation Triggers
- `opnsense-iac` の予約の本体のコマンドの形、または stage の並びの変更 (`stage_nut.yml` の位置と、予約に足す 2 コマンドの置き場所)
- os-nut・NUT・nut-client・TrueNAS の版の更新 (`upsd.users` の利用者、`HOSTSYNC`、`shutdowncmd` の扱い)
- OPNsense の core の更新で、`rc.syshook` の stop の順序か `80-freebsd` の名前が変わった場合
- secondary の追加・IP の変更、Proxmox のゲストの増加 (停止の時間が延びる)
- UPS の交換、電池の交換、負荷の変化 (残り時間が変わる)
- Home Assistant の Pod が k3s-agent-z440 以外のノードへ移る場合 (フィルタ規則の接続元が変わる。今は local-path の PV で固定)

## Architecture

### Existing Architecture Analysis
- OPNsense は `opnsense-iac` で Ansible のインベントリに載り、宣言 (`group_vars/opnsense/main.yml`) を `opnsense` role が API と SSH で適用する。プラグインは `opnsense_plugins`、規則は `opnsense_filter_rules`、Web UI の管理外のファイルは `stage_files.yml` で宣言する。
- Proxmox ノードは `proxmox_nodes` グループ (n100、hp-z440、akishima) で、`proxmox_unattended_upgrades` 等の role を `hosts: proxmox_nodes` の薄い playbook で当て、`site.yml` から import する。
- DMZ から OPNsense 自身への通信は、今は DNS (53/udp) と NTP (123/udp) だけを通し、それ以外は `block drop in quick on vlan0.1.10 … to (self)` で落ちる。
- Gatus (console-pi) は `gatus_endpoints` が唯一の正で、テンプレートは条件を `"{{ condition }}"` で囲んで出力する。間隔と発報閾値は全件で共通。

### Architecture Pattern & Boundary Map

```mermaid
graph LR
    Ups[APC Smart-UPS 750]
    subgraph OPNsense
        Driver[usbhid-ups]
        Upsd[upsd 3493]
        Upsmon[upsmon primary]
        Hook[stop hook 50-ups-wait-secondaries]
    end
    subgraph DMZ
        N100[n100 nut-client]
        Z440[hp-z440 nut-client]
        Akishima[akishima nut-client]
        TrueNAS[TrueNAS UPS service]
    end
    subgraph Console
        Gatus[Gatus on console-pi]
    end
    subgraph K3s
        HomeAssistant[Home Assistant on k3s-agent-z440]
    end
    Discord[Discord webhook]

    Ups --> Driver
    Driver --> Upsd
    Upsmon --> Upsd
    N100 --> Upsd
    Z440 --> Upsd
    Akishima --> Upsd
    TrueNAS --> Upsd
    Gatus --> Upsd
    HomeAssistant --> Upsd
    Gatus --> Discord
    Hook --> N100
    Hook --> Z440
    Hook --> Akishima
    Hook --> TrueNAS
    Driver --> Ups
```

**Architecture Integration**:
- Selected pattern: NUT の標準の primary/secondary。primary が FSD を立て、secondary が先に止まる。primary は停止フックで secondary の停止の完了を待ってから自分を止め、最後に UPS の出力を一度切る (research.md の Option A)。
- Domain boundaries: UPS の状態と停止の判断は OPNsense の upsd と upsmon だけが持つ。secondary は状態を読んで自分を止めるだけ。通知は Gatus が、統計は Home Assistant が、それぞれ upsd を直接読む。
- Existing patterns preserved: 秘匿値は右辺だけ `lookup('env', …)`。role は 1 コンポーネントに 1 つ。Proxmox ノードの role は `hosts: proxmox_nodes` の playbook で当て、`site.yml` から import する。Gatus の通知は既存の custom alert のまま使う。
- New components rationale: 停止フックは、os-nut の `HOSTSYNC` (15 秒固定) が secondary の停止の完了を待たないために要る。`nut_client` role は、Proxmox ノードに NUT を入れる既存の role が無いために要る。
- Steering compliance: 単一の通知先 (Discord) に寄せる。セグメントをまたぐ経路は増やさない (新しく開けるのは、DMZ と Console から OPNsense 自身の 3493/tcp だけ)。

### Technology Stack

| Layer | Choice / Version | Role in Feature | Notes |
| --- | --- | --- | --- |
| UPS primary | os-nut 1.9_1 (NUT 2.8.5_1)、driver `usbhid-ups` | UPS の読み取り、FSD、出力断 | 新規。`opnsense-iac` の宣言で入れる |
| UPS secondary (Proxmox) | Debian 13 の `nut-client` 2.8.1-5+deb13u1 | ノードの停止 | 新規 role `nut_client` |
| UPS secondary (TrueNAS) | TrueNAS 25.10.8 の UPS サービス、terraform `truenas/truenas` 1.9.3 | TrueNAS の停止 | `truenas_ups_config`、`truenas_service` |
| Monitoring | Gatus 5.36.0 (console-pi、既存) | 電源の事象の通知 | テンプレートに件ごとの `body`・`interval`・`failure-threshold` を足す |
| Statistics | Home Assistant 2026.3.2 の NUT 連携 (既存の Pod) | UPS の状態の統計 | 新しいワークロードは足さない |
| Firmware | 5 台の BIOS/UEFI | 復電で起動 | 手作業。manual-operations に記録 |

## File Structure Plan

### Directory Structure
```
ansible/
├── playbooks/
│   └── nut_client.yml                    # hosts: proxmox_nodes、role nut_client (site.yml から import)
├── roles/
│   ├── nut_client/                       # Proxmox ノードの NUT secondary
│   │   ├── defaults/main.yml
│   │   ├── handlers/main.yml             # nut-monitor の再起動
│   │   ├── tasks/main.yml
│   │   └── templates/
│   │       ├── nut.conf.j2               # MODE=netclient
│   │       └── upsmon.conf.j2            # MONITOR … secondary、SHUTDOWNCMD (0640 root:nut)
│   └── opnsense/
│       ├── tasks/stage_nut.yml           # oxlorg.opnsense.nut で opnsense_nut を適用し、停止フックを置く
│       └── templates/50-ups-wait-secondaries.j2 # 停止フック
.kiro/specs/ups-graceful-shutdown/
└── manual-operations.md                  # 閾値の実測と決定、BIOS の設定、実機の試験の記録
terraform-truenas/
└── ups.tf                                # truenas_ups_config、truenas_service "ups"
```

### Modified Files
- `ansible/inventory/group_vars/opnsense/main.yml` — `opnsense_plugins` に `os-nut`、`opnsense_nut`、3493/tcp の規則 3 件、`opnsense_rc_conf_local` に `nut_upsshut="YES"`、停止フックのファイルの宣言
- `ansible/inventory/group_vars/opnsense/vault.yml.example` — `vault_opnsense_nut_admin_password`、`vault_opnsense_nut_monitor_password`
- `ansible/roles/opnsense/tasks/main.yml` — stage の並びに `stage_nut.yml` を足す (`stage_packages` の後、`stage_firewall` の前)
- `ansible/roles/opnsense/tasks/commit.yml` — 予約の本体の `configctl tailscale restart` の後、戻しの完了の目印 `touch /var/run/opnsense-iac-rollback.done` の前に `/usr/local/sbin/configctl template reload OPNsense/Nut; /usr/local/sbin/configctl nut restart` を足す (config.xml を戻した後に NUT の設定ファイルを作り直すため。`rc.reload_all` はプラグインの設定ファイルを作り直さない)
- `ansible/inventory/group_vars/all/main.yml` — `nut_monitor_password` (← `OPNSENSE_NUT_MONITOR_PASSWORD`) と `ups_secondaries` (停止フックと規則が参照する 4 台の IP)。opnsense・proxmox_nodes の両方が使うため all に置く
- `ansible/inventory/group_vars/console/main.yml` — `gatus_endpoints` に UPS の 3 件
- `ansible/roles/gatus/templates/config.yaml.j2` — 件ごとの `body`・`interval`・`alerts[].failure-threshold` の任意指定。`conditions` と `body` は `to_json` で出す
- `ansible/playbooks/site.yml` — `nut_client.yml` の import
- `terraform-truenas/variables.tf` — `nut_monitor_password` (sensitive、`TF_VAR_nut_monitor_password`)

## System Flows

### 停電から復電まで

```mermaid
sequenceDiagram
    participant UPS
    participant OPN as OPNsense upsmon
    participant HK as OPNsense stop hook
    participant PVE as n100, hp-z440 and akishima
    participant TN as TrueNAS
    participant GT as Gatus
    UPS->>OPN: OB
    GT->>GT: ups-on-battery TRIGGERED
    UPS->>OPN: runtime below threshold so LB
    OPN->>OPN: set FSD
    GT->>GT: ups-shutdown TRIGGERED
    OPN->>PVE: FSD seen
    OPN->>TN: FSD seen
    PVE->>PVE: stopall guests then poweroff
    TN->>TN: sleep wait then shutdown
    OPN->>OPN: HOSTSYNC 15s then rc.halt
    HK->>PVE: ICMP until unreachable
    HK->>TN: ICMP until unreachable
    HK->>HK: grace then return
    OPN->>UPS: nut stop then upsdrvctl shutdown
    UPS->>UPS: output off then on when mains present
```

- 停止の開始の条件は、driver の `ignorelb` + `override.battery.runtime.low` で作る LB だけ (2.1)。商用電源のときは OB にならないので LB にならない (2.8)。閾値を下回る前に復電すれば、何も起きない (3.3)。
- FSD は一度立つと取り消せない (NUT の設計)。停止の途中で電気が戻っても、5 台を止め切ってから UPS の出力を一度切り、電源が入り直すことで全台が起動する (3.2)。
- 停止フックは `/etc/killpower` (upsmon が `rc.halt` の前に作る) があるときだけ待つ。普段の再起動・GUI からの停止・ファームウェアの更新の後の再起動では、すぐ返る。

### 時間の予算 (値はすべて仮。確定の手順は Data Models)

| 区間 | 予算 | 根拠 |
| --- | --- | --- |
| FSD → OPNsense の `rc.halt` | 20 秒 | HOSTSYNC 15 + FINALDELAY 5 |
| Proxmox の停止 | 〜200 秒 | 実測 107〜111 秒、最悪 196 秒 (ゲストの timeout 180 秒で強制停止) |
| TrueNAS の待ち + 停止 | 240 秒 + 〜150 秒 (仮) | 待ちは Proxmox の最悪を上回る値。停止は未実測 |
| 停止フックの上限 | 480 秒 | 上の 2 行の大きい方 + 猶予 30 秒を上回る値 |
| OPNsense の rc.d の停止 | 〜60 秒 (仮) | 各サービスの監視は 30 秒。未実測 |
| UPS が出力を切るまで | 10〜90 秒 | DelayBeforeReboot=10。Smart-UPS は 90 秒に切り上げるという報告がある |
| 合計の上限 | 約 650 秒 | 閾値 `override.battery.runtime.low` は 900 秒 (仮) |

## Requirements Traceability

| Requirement | Summary | Components | Interfaces | Flows |
| --- | --- | --- | --- | --- |
| 1.1 | OPNsense で UPS の状態を読む | NUT primary | `usbhid-ups`、`upsc` | — |
| 1.2 | 4 台が状態を参照できる | NUT primary、nut_client、TrueNAS UPS | `LISTEN 192.168.1.1 3493`、`MONITOR … secondary` | 停電から復電まで |
| 1.3 | 参照を宣言した機器に絞り、操作の権限を絞る | NUT primary (規則)、Security | 3493/tcp の規則 3 件、admin のパスワード | — |
| 2.1 | 残り時間の閾値で停止を始める | NUT primary | `ignorelb`、`override.battery.runtime.low` | 停電から復電まで |
| 2.2 | 4 台を先に、OPNsense を最後に | NUT primary、停止フック | FSD、HOSTSYNC、stop フック | 停電から復電まで |
| 2.3 | 5 台の停止の完了まで出力を切らない | 停止フック | `/etc/killpower`、ICMP、猶予、上限 | 停電から復電まで |
| 2.4 | TrueNAS はストレージを使うノードの後 | TrueNAS UPS | `shutdowncmd` の待ち時間 | 停電から復電まで |
| 2.5 | ゲストを止めてからノードを止める | nut_client | `SHUTDOWNCMD "/sbin/shutdown -h +0"` → `pve-guests.service` | — |
| 2.6 | 通信を失ったら止める | nut_client、TrueNAS UPS | NUT の DEADTIME (15 秒) | — |
| 2.8 | 商用電源のときは止めない | NUT primary | LB は OB のときだけ停止の条件になる | — |
| 2.7 | 閾値を実測から決めて記録 | manual-operations | 閾値の確定の手順 | — |
| 3.1 | 停止の完了の後の復電で起動 | 出力断、BIOS | `nut_upsshut`、`shutdown.reboot`、Power On | 停電から復電まで |
| 3.2 | 停止の途中の復電でも完了してから起動 | NUT primary、出力断 | FSD のラッチ、出力の入れ直し | 停電から復電まで |
| 3.3 | 停止の前の復電では止めない | NUT primary | LB にならない | — |
| 3.4 | 通電で起動の設定の記録 | manual-operations | — | — |
| 4.1 | 電池給電と復電の通知 | Gatus `ups-on-battery` | `GET VAR ups ups.status` | — |
| 4.2 | 停止の開始を OPNsense の停止の前に通知 | Gatus `ups-shutdown` | FSD の検知 (15 秒間隔) | 停電から復電まで |
| 4.3 | UPS との通信断の通知 | Gatus `ups-nut-comm` | `ERR DATA-STALE` 等 | — |
| 4.4 | 既存の通知の仕組み | Gatus の custom alert | Discord webhook | — |
| 5.1 | 5 台の NUT の設定の宣言と適用 | group_vars、nut_client、terraform-truenas | — | — |
| 5.2 | 冪等 | 全コンポーネント | collection・template・terraform の比較 | — |
| 5.3 | シークレットを書かない | group_vars、terraform の変数 | `lookup('env', …)`、`TF_VAR_*` | — |
| 6.1 | 状態の推移の記録とグラフ | Home Assistant の UPS 統計 | NUT 連携 (60 秒間隔) | — |
| 6.2 | 1 時間ごとの統計を消さずに保持 | Home Assistant の UPS 統計 | `state_class: measurement` | — |
| 6.3 | 操作の権限を使わない | Home Assistant の UPS 統計 | 認証なしの読み取り | — |
| 6.4 | 統計の停止が連動停止と通知に影響しない | Home Assistant の UPS 統計 | upsd の読み取りだけ | — |

## Components and Interfaces

| Component | Domain | Intent | Req Coverage | Key Dependencies | Contracts |
| --- | --- | --- | --- | --- | --- |
| NUT primary (OPNsense) | 判断 | UPS を読み、閾値で FSD を立て、最後に出力を切る | 1.1, 1.2, 1.3, 2.1, 2.2, 2.8, 3.1, 3.2, 3.3 | os-nut (P0)、opnsense-iac (P0) | State |
| 停止フック | 待ち合わせ | secondary の停止の完了を待つ | 2.2, 2.3 | `/etc/killpower` (P0)、DMZ の到達 (P0) | Batch |
| nut_client (Proxmox) | 停止 | FSD・通信断でノードを止める | 1.2, 2.5, 2.6 | nut-client (P0) | State |
| TrueNAS の UPS サービス | 停止 | 待ち時間の後に TrueNAS を止める | 1.2, 2.4, 2.6 | terraform-truenas (P0)、TrueNAS の導入 (P0) | State |
| Gatus の UPS 監視 | 通知 | 電源の事象を Discord へ送る | 4.1〜4.4 | upsd (P0)、Discord (P0) | Event |
| Home Assistant の UPS 統計 | 統計 | UPS の状態の推移を記録する | 6.1〜6.4 | upsd (P1)、Home Assistant (P1) | State |
| manual-operations | 記録 | 閾値・BIOS・試験の記録 | 2.7, 3.4 | 運用者 | — |

### 判断

#### NUT primary (OPNsense)

| Field | Detail |
| --- | --- |
| Intent | UPS の状態を読み、閾値で FSD を立て、停止の最後に UPS の出力を一度切る |
| Requirements | 1.1, 1.2, 1.3, 2.1, 2.2, 2.8, 3.1, 3.2, 3.3 |

**Responsibilities & Constraints**
- `opnsense_nut` (Data Models) を `stage_nut.yml` が `oxlorg.opnsense.nut` で適用する。反映は `opnsense-iac` の commit が `nut` の reload で行う。
- 停止の条件は driver が作る LB だけ。`ignorelb` で装置の LB (Low Battery Alert 120 秒) を捨て、`override.battery.runtime.low` で置き換える。`battery.charge.low` は UPS の既定 (10%) のまま、最後の歯止めとして残す。
- UPS の出力断は `/etc/rc.conf.local` の `nut_upsshut="YES"` で有効にする。nut の rc スクリプトの停止後処理が、`/etc/killpower` があるときだけ `upsdrvctl shutdown` を実行する。普段の停止では出力は切られない。
- フィルタ規則 (`opnsense_filter_rules` に足す 3 件): DMZ (opt4) の `ups_secondaries` の 3 つの IP → `192.168.1.1` の 3493/tcp を pass。k3s-agent-z440 `192.168.1.152` → `192.168.1.1` の 3493/tcp を pass (Home Assistant の Pod の通信はノードの IP に変換されて出る)。console-pi `192.168.10.100` → `192.168.10.1` の 3493/tcp を pass。いずれも、そのインタフェースの self 宛ての block より前に置く。

**Contracts**: State [x]

##### State Management
- 状態は upsd が持つ。FSD は一度立つと upsd の再起動まで消えない。
- 不変条件: `override.battery.runtime.low` は「時間の予算」の合計の上限より大きい。`opnsense` の preflight で、宣言の値どうしを assert する (閾値 > 停止フックの上限 + 20 + 60 + 90)。

**Implementation Notes**
- Risks: secondary は monuser (`upsmon master`。FSD を立てる権限を含む) を共有する。os-nut は利用者を足せないため。3493/tcp を宣言した 6 つの接続元に絞って抑える。

### 待ち合わせ

#### 停止フック `50-ups-wait-secondaries`

| Field | Detail |
| --- | --- |
| Intent | OPNsense の停止の途中で、secondary の 4 台が止まり終わるまで待つ |
| Requirements | 2.2, 2.3 |

**Responsibilities & Constraints**
- 置き場所は `/usr/local/etc/rc.syshook.d/stop/50-ups-wait-secondaries` (root:wheel 0755)。`05-beep` の後、`80-freebsd` (nut を含む rc.d のサービスの停止) の前にファイル名順で走る。
- `stage_nut.yml` が SSH の `ansible.builtin.template` で置く。`ups_secondaries` と待ち時間の値はテンプレートで埋める。
- 適用前の複写と自動の戻しの対象には入れない。`/etc/killpower` が無い限り何もしないので、stage の失敗や戻しの後に残っても害が無い。UPS の出力断を有効にする `nut_upsshut` は `rc.conf.local` にあり、こちらは opnsense-iac の複写と戻しの対象に入っている。

**Contracts**: Batch [x]

##### Batch / Job Contract
- Trigger: `rc.syshook stop` (`rc.halt`・`rc.reboot`・init の `/etc/rc.shutdown` から)
- 判定と動作:
  1. `/etc/killpower` が無ければ、すぐ 0 で返る (UPS が原因でない停止)
  2. 印 `/var/run/ups-wait-secondaries.done` があれば、すぐ 0 で返る (init からの 2 回目の実行。init の 120 秒の監視を超えないため)
  3. `ups_secondaries` の各 IP に 5 秒ごとに ICMP を 1 発送り、3 回続けて応答の無い IP を「停止」とみなす。全台が停止になるまで繰り返す
  4. 全台が停止になった後、猶予 `ups_wait_grace_seconds` (既定 30) を待つ (Proxmox はネットワークを落としてから約 10 秒で止まり終わるため)
  5. 開始から `ups_wait_max_seconds` (既定 480) を超えたら、3・4 の途中でも打ち切る
  6. 印を作り、待った時間と打ち切りの有無を `logger -t ups-wait` で syslog に書いて 0 で返る
- Idempotency & recovery: 失敗しても 0 で返す (後続のフックの実行は止めない)。打ち切ったときも停止を続ける (電池を使い切らないため)。

### 停止

#### nut_client (Proxmox ノード)

| Field | Detail |
| --- | --- |
| Intent | FSD または通信断で、ゲストを止めてからノードを止める |
| Requirements | 1.2, 2.5, 2.6 |

**Responsibilities & Constraints**
- `nut-client` を `ansible.builtin.apt` で入れ、`nut.conf` に `MODE=netclient` を書く。`upsmon.conf` は `MONITOR ups@192.168.1.1 1 monuser <nut_monitor_password> secondary`、`SHUTDOWNCMD "/sbin/shutdown -h +0"` (0640 root:nut)。`DEADTIME`・`FINALDELAY`・`SHUTDOWNEXIT` は既定のまま。
- `nut-monitor.service` を有効にして起動する。設定が変わったら handler で再起動する。
- ノードの停止で `pve-guests.service` の stopall がゲストを止める (各ゲストの timeout は既定 180 秒。過ぎると強制停止)。ゲストの停止の timeout は変えない。

**Contracts**: State [x]

#### TrueNAS の UPS サービス

| Field | Detail |
| --- | --- |
| Intent | FSD または通信断で、Proxmox の停止を待ってから TrueNAS を止める |
| Requirements | 1.2, 2.4, 2.6 |

**Responsibilities & Constraints**
- `truenas_ups_config`: `mode = "SLAVE"`、`remotehost = "192.168.1.1"`、`remoteport = 3493`、`identifier = "ups"`、`monuser = "monuser"`、`monpwd` (write-only、`var.nut_monitor_password`)、`shutdown = "LOWBATT"`、`shutdowncmd = "sleep <truenas_shutdown_delay_seconds>; /sbin/shutdown -P now"` (既定 240 秒)。`truenas_service` で `ups` を有効にする。
- 待ち時間は、Proxmox の停止の最悪の実測を上回る値にする (2.4)。値は `manual-operations.md` の閾値の確定の手順で決める。

**Contracts**: State [x]

**Implementation Notes**
- TrueNAS は `shutdowncmd` の値をそのまま `SHUTDOWNCMD "…"` に書き、NUT の upsmon はそれを `system()` で実行する。シェルを経由するので `sleep` と `;` が効く。

### 通知

#### Gatus の UPS 監視

| Field | Detail |
| --- | --- |
| Intent | upsd を直接問い合わせ、既存の Discord の通知で知らせる |
| Requirements | 4.1, 4.2, 4.3, 4.4 |

**Responsibilities & Constraints**
- `gatus_endpoints` に 3 件を足す。宛先は `tcp://192.168.10.1:3493`、間隔は 15 秒、発報閾値は 1 回。

| name | body | conditions | 発報 / 解消 |
| --- | --- | --- | --- |
| `ups-on-battery` | `GET VAR ups ups.status\n` | `[BODY] != pat(*OB*)` | 電池給電 / 商用電源の復旧 (4.1) |
| `ups-shutdown` | `GET VAR ups ups.status\n` | `[BODY] != pat(*FSD*)` | 連動停止の開始 (4.2) |
| `ups-nut-comm` | `GET VAR ups ups.status\n` | `[CONNECTED] == true`、`[BODY] == pat(VAR *)` | upsd に届かない、`ERR DATA-STALE` 等 (4.3) |

- 4.2 は、FSD から OPNsense のネットワークが止まるまでに 20 秒 + 停止フックの待ち (Proxmox の停止の約 110 秒以上) があり、15 秒間隔の検知と送信がその間に収まる。
- Gatus のテンプレートに、件ごとの `body`・`interval`・`alerts[].failure-threshold` の任意指定を足す。`conditions` と `body` は `to_json` で出す (今のテンプレートの `"{{ condition }}"` では、`"` や `\n` を含む値で YAML が壊れる)。既存の件の出力は変えない。

**Contracts**: Event [x]

##### Event Contract
- Published events: Discord への `[TRIGGERED] <name>` / `[RESOLVED] <name>` (既存の本文の形式)
- Ordering / delivery guarantees: Gatus は送信に失敗した発報を、次の失敗の判定で再送する。停電中に届くのは、ONU・OPNsense・L2 スイッチ・console-pi が UPS で動いている間だけ。

### 統計

#### Home Assistant の UPS 統計

| Field | Detail |
| --- | --- |
| Intent | 稼働中の Home Assistant で UPS の状態の推移を記録する |
| Requirements | 6.1, 6.2, 6.3, 6.4 |

**Responsibilities & Constraints**
- 標準の NUT 連携を `192.168.1.1:3493`、UPS 名 `ups` で登録する。利用者とパスワードは入れない。upsd の状態の読み取りに認証は要らず、認証が無ければ操作 (出力断等) はできない (6.3)。
- 給電の状態と電池残量は、連携の既定のセンサーで記録される。電池残量は `state_class` を持ち、1 時間ごとの統計が期限なく残る。
- 残り時間 (`battery.runtime`) のセンサーは既定で無効で、`state_class` も持たない。有効にしたうえで、それを写すテンプレートセンサーのヘルパーを `state_class: measurement` で作り、統計の対象にする (6.2)。
- 登録は既存の連携と同じく Home Assistant の設定として行う。連携は YAML では設定できず、`configuration.yaml` も PVC 上の実体が使われるため、Git の宣言には入らない。登録した内容を `manual-operations.md` に記録する。
- 停電では k3s-agent-z440 を載せる hp-z440 が先に止まるので、停止の開始から復電までの区間は記録に残らない。取得は 60 秒間隔のため、それより短い停電は統計に現れないことがある。停電の検知は Gatus が受け持つ。

**Contracts**: State [x]

**Implementation Notes**
- Integration: 残り時間は負荷が増えると短くなるので、負荷の変化の目安になる。電池の劣化でも短くなるため、電力の値には換算しない。

## Data Models

### 宣言のスキーマ

| 変数 | 置き場所 | 値 |
| --- | --- | --- |
| `opnsense_nut` | `group_vars/opnsense/main.yml` | `mode: standalone`、`name: ups`、`listen: 127.0.0.1,192.168.10.1,192.168.1.1`、`usbhid_enable: true`、`usbhid_args: port=auto,ignorelb,override.battery.runtime.low=<仮: 900>`、`admin_password` / `monitor_password` (Infisical) |
| `ups_secondaries` | `group_vars/all/main.yml` | `192.168.1.3` (n100)、`192.168.1.2` (hp-z440)、`192.168.1.4` (akishima)、`192.168.1.10` (TrueNAS) |
| `ups_wait_grace_seconds` / `ups_wait_max_seconds` | `group_vars/opnsense/main.yml` | 30 / 480 (仮) |
| `nut_monitor_password` | `group_vars/all/main.yml` | `lookup('env', 'OPNSENSE_NUT_MONITOR_PASSWORD')` |
| `truenas_shutdown_delay_seconds` | `terraform-truenas` の変数 | 240 (仮) |

Infisical の新しいキー: `OPNSENSE_NUT_ADMIN_PASSWORD`、`OPNSENSE_NUT_MONITOR_PASSWORD`、`TF_VAR_nut_monitor_password` (後の 2 つは同じ値)。

### 閾値と待ち時間の確定の手順 (2.7)
1. os-nut の導入の後、平常の負荷のもとで `upsc ups@127.0.0.1` の `battery.runtime`、`battery.charge` を読む。放電の試験はしない。
2. 停止の時間を実測する。Proxmox は過去の停止の journal (logind の開始から `Journal stopped` まで)、TrueNAS は導入の後の再起動の journal で測る。
3. TrueNAS の待ち時間を Proxmox の最悪の実測より大きくし、停止フックの上限を TrueNAS の待ちと停止の合計より大きくし、閾値を「時間の予算」の合計より大きくする。閾値が満充電の `battery.runtime` の半分を超える場合は、運用者に報告して止まる (停電の直後に全台が止まる構成になるため)。
4. 読んだ値・決めた値・根拠を `manual-operations.md` に記録し、宣言のコメントからそこを指す。

## Error Handling

### Error Strategy
- **secondary が止まらない・ICMP に応え続ける**: 停止フックが上限で打ち切り、停止を続ける。syslog に打ち切りを残す。
- **secondary が upsd に届かない (停電中)**: NUT の DEADTIME (15 秒) の後に critical とみなし、自分を止める (2.6)。
- **secondary が upsd に届かない (平常時)**: 止まらない。Gatus は upsd 自体を見るので、secondary 側の断は検知しない。nut-monitor の失敗は systemd の `OnFailure` (既存の `notify-failure@`) で知らせる。
- **Home Assistant が止まる・upsd に届かない**: 統計が欠けるだけで、連動停止と通知は続く (6.4)。
- **NUT が UPS と通信できない**: Gatus の `ups-nut-comm` が知らせる (4.3)。この間は停止の判断ができない。
- **UPS が出力を入れ直さない**: 5 台は止まったまま残る。Open Questions の代わりの手段を、実機の試験の結果で選ぶ。

### Monitoring
- 追加の 3 件は「通知」節のとおり。停止フックの結果は OPNsense の syslog (`ups-wait`)。

## Testing Strategy

- **静的検査**: `ansible-lint playbooks/nut_client.yml`。Gatus の生成した設定を YAML としてパースし、UPS の 3 件の `body` と `conditions` が値として読めることを確かめる。`terraform validate`。閾値の assert。
- **冪等 (5.2)**: `opnsense.yml` と `nut_client.yml` の 2 回目が `changed=0`。`terraform plan` が差分 0。
- **読み取り (1.1, 1.2)**: OPNsense で `upsc ups@127.0.0.1` が `ups.status`・`battery.charge`・`battery.runtime` を返す。`driver.flag.ignorelb` が立ち、`battery.runtime.low` が宣言の値を返す。4 台で `upsc ups@192.168.1.1` が読める。宣言外の DMZ のホストから 3493/tcp に届かない。
- **停止フック (2.3)**: `/etc/killpower` が無いとすぐ返る。印があるとすぐ返る。上限で打ち切る。OPNsense のシェルで、`/etc/killpower` の代わりの引数を与えて試す (実機を止めずに試せる形にする)。
- **通知 (4.1, 4.3)**: 商用電源を抜いて `ups-on-battery` の発報と解消。NUT の driver を止めて `ups-nut-comm` の発報。
- **統計 (6.1〜6.3)**: Home Assistant の電池残量と残り時間が `upsc` の値と一致し、1 時間後に両方の統計が作られている。NUT 連携の機器に操作のボタンやスイッチが無い。
- **実機の全体の試験 (2.1〜2.4, 3.1, 3.2, 4.2)**: 運用者の承認を得た時間帯に、全台が止まる前提で行う。結果は `manual-operations.md` に記録する。
  1. 商用電源があるまま、OPNsense で `upsmon -c fsd` を実行する (停止の途中で電気が戻った場合と同じ条件になる)。4 台 → OPNsense の順に止まること、UPS が出力を一度切って入れ直すこと (切れるまでと戻るまでの秒数)、5 台が自動で起動すること、`ups-shutdown` の通知が届くことを確かめる。
  2. 商用電源を抜き、閾値を一時的に高い値にして停止を始めさせ、全台が止まり UPS の出力が切れた後に商用電源を戻す。5 台が自動で起動することを確かめる (3.1)。
  3. どちらでも、Proxmox の `onboot` のゲストが起動すること (corosync は 3 ノードのうち 2 台が揃うまでゲストの起動を待つ) を確かめる。

## Security Considerations
- upsd の `admin` は `instcmds=all` (UPS の出力断を含む) を持つ。パスワードを Infisical から与え、3493/tcp は宣言した 6 つの接続元だけに通す。k3s-agent-z440 を許すと、そのノードの全 Pod が upsd の状態を読める。認証情報は渡さないので、操作はできない。
- secondary は monuser (FSD を立てる権限を含む) を共有する。誰か 1 台が奪われると、全台を止められる。os-nut の制約で利用者を分けられないため、接続元を絞ることで抑える。
- `upsmon.conf` (Proxmox) は monuser のパスワードを含むので 0640 root:nut。

## Migration Strategy

```mermaid
flowchart TD
    P0[P0 prerequisites opnsense-iac applied and TrueNAS installed] --> P1[P1 os-nut and primary on OPNsense]
    P1 --> P2[P2 Gatus UPS endpoints]
    P1 --> P7[P7 Home Assistant UPS statistics]
    P2 --> P3[P3 nut_client on Proxmox and TrueNAS UPS]
    P3 --> P4[P4 thresholds measured and stop hook and nut_upsshut]
    P4 --> P5[P5 BIOS Power On on 4 hosts]
    P5 --> P6[P6 full test with operator approval]
```

- P1〜P3 では停止フックと `nut_upsshut` をまだ入れない (出力断が起きない状態で、読み取りと通知を先に確かめる)。
- P5 は手作業。hp-z440 は `Power state after power loss` を `Power On` にする。n100・akishima・OPNsense の N150 機・Gen10 は現地で BIOS 画面を見て、メーカー・型番・項目名・設定した値を記録する。
- P6 の結果が Open Questions の代わりの手段の要否を決める。

## Open Questions / Risks
- **未確定: 商用電源がある状態で UPS が出力を入れ直すか (3.2)**。NUT 2.8.5 はこの UPS に `shutdown.reboot` (DelayBeforeReboot=10) を送る見込みで、APC の動作には一次情報が無い。P6 の試験 1 で確かめる。合格しなかった場合の代わりの手段の候補は、OPNsense の停止フックで「商用電源が戻っていたら halt ではなく reboot し、起動の後に os-wol で 4 台を起こす」形。試験の結果を見てから design を直す。 この点を未確定のまま design を承認し、P6 の結果で直すことは運用者の決定 (2026-12-10)。
- Gen10 の `Restore On Power Loss` が停電の後に効かなかった報告がある。P6 で起動を確かめる。
- 閾値・待ち時間・上限はすべて仮。P4 の実測で確定させる。
- ゲストが増えると Proxmox の停止の時間が延びる (Revalidation Triggers)。
