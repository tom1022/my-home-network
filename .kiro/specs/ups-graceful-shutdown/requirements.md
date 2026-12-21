# Requirements Document

## Project Description (Input)
UPS (APC Smart-UPS 750、OPNsense に USB 接続) の停電時に、UPS に繋がる OPNsense・n100・hp-z440・akishima・TrueNAS (HPE MicroServer Gen10) を NUT で連動して正しく停止させ、復電で全台を自動で起動させる。OPNsense が NUT のサーバー、他の 4 台がクライアント。電源の事象 (電池給電・低残量・復電・UPS との通信断) を既存の通知の仕組みで運用者へ知らせる。opnsense-iac から UPS の監視と通知 (旧 Requirement 6・7) を切り出したもの。OPNsense 側の設定は opnsense-iac の宣言の仕組みを使う。TrueNAS の導入の後に実装する。

## Introduction

APC Smart-UPS 750 は OPNsense の USB に接続済み (`051d:0003`) で、NUT は未導入である。UPS の出力には ONU・OPNsense・L2 スイッチ・n100・hp-z440・akishima・console-pi が繋がり、導入予定の TrueNAS (HPE MicroServer Gen10) も繋がる。UPS の容量は小さく、停電中に稼働を続けるためのものではない。役割は、停電のときに各機を突然の電源断から守って正しく停止させることである。

現状では、停電が電池の容量を超えると全台が突然の電源断で落ちる。本 spec の目標は次の 4 つである。

- 停電時に、自分で停止できる 5 台 (OPNsense・n100・hp-z440・akishima・TrueNAS) を、電池が尽きる前に正しく停止させる
- 商用電源が戻ったら、停止の途中や停止の後のどの時点で戻った場合でも、運用者の操作なしに全台を起動させる
- 電源の事象を運用者に知らせる
- UPS の状態の推移を後から見られるようにする

## Boundary Context

- **In scope**: OPNsense への NUT の導入と UPS の状態の読み取り、n100・hp-z440・akishima・TrueNAS の NUT のクライアント化、5 台の連動停止とその順序、復電後の全台の自動起動 (各機の「通電で起動」の設定の記録を含む)、電源の事象の通知、UPS の状態の統計、NUT の設定の宣言化
- **Out of scope**:
  - ONU・L2 スイッチ・console-pi の停止。自分で停止する仕組みを持たないか、突然の電源断の害が小さい。UPS の出力に従って落ち、復電で起動する
  - 停電中の稼働の継続 (UPS の容量の増強、負荷の削減)
  - Proxmox の各ゲストの停止順の個別の設計 (ノードの標準の停止の手順に従う)
  - UPS の交換と電池の寿命の管理
  - 機器の追加購入を要する消費電力の計測 (電力計付きのスマートプラグ等)
- **Adjacent expectations**:
  - OPNsense への NUT のプラグインの導入、NUT の設定、upsd への到達を許すフィルタ規則は、`opnsense-iac` の宣言と適用の仕組みで行う。本 spec はその宣言に UPS の分を足す
  - TrueNAS の導入は別 spec が行う。本 spec の TrueNAS に関わる部分は、TrueNAS の導入の後に実装する
  - 通知は console-pi の Gatus と既存の Discord の通知の仕組みを使う
  - 統計は k3s で稼働中の Home Assistant を使う

## Requirements

### Requirement 1: UPS の状態の読み取り

**Objective:** As a ホームラボ運用者, I want OPNsense で UPS の状態を読み取りたい, so that 停電を検知して連動停止と通知の起点にできる

#### Acceptance Criteria

1. The UPS 連動停止構成 shall OPNsense に NUT を導入し、USB 接続の APC Smart-UPS 750 の状態 (給電元、電池残量、残り時間) を読み取れるようにする。
2. The UPS 連動停止構成 shall n100・hp-z440・akishima・TrueNAS から、OPNsense が読み取った UPS の状態を参照できるようにする。
3. The UPS 連動停止構成 shall UPS の状態の参照を、宣言した機器だけに許し、UPS の操作 (出力断等) を伴う権限を宣言した利用者だけに与える。

### Requirement 2: 連動停止

**Objective:** As a ホームラボ運用者, I want 停電時に UPS に繋がる機器を電池が尽きる前に正しく止めたい, so that 突然の電源断でデータや OS を壊さない

#### Acceptance Criteria

1. While UPS が電池で給電している, when 残り時間が、5 台の停止を完了するのに要る時間を下回る, the UPS 連動停止構成 shall 5 台の停止を始める。
2. When 停止を始める, the UPS 連動停止構成 shall n100・hp-z440・akishima・TrueNAS を先に停止させ、OPNsense を最後に停止させる。
3. The UPS 連動停止構成 shall 5 台すべての停止が完了するまで UPS の出力を切らない。
4. When 停止を始める, the UPS 連動停止構成 shall TrueNAS のストレージを使うゲストを持つノードの停止が完了してから TrueNAS を停止させる。
5. When n100・hp-z440・akishima のいずれかが停止する, the UPS 連動停止構成 shall そのノードで動いているゲストを停止させてからノードを停止させる。
6. If 停電中に n100・hp-z440・akishima・TrueNAS のいずれかが OPNsense から UPS の状態を読めなくなる, then the UPS 連動停止構成 shall その機器を停止させる。
7. The UPS 連動停止構成 shall 停止を始める閾値を、平常の負荷での UPS の残り時間と各機の停止に要る時間の実測から決め、その値と根拠を記録する。
8. While UPS が商用電源で給電している, the UPS 連動停止構成 shall どの機器の停止も始めない。

### Requirement 3: 復電後の自動起動

**Objective:** As a ホームラボ運用者, I want 商用電源が戻ったら全台を自動で起動させたい, so that 停電の後に現地で電源を入れ直さずに済む

#### Acceptance Criteria

1. When 停止の完了の後に商用電源が戻る, the UPS 連動停止構成 shall 運用者の操作なしに 5 台を起動させる。
2. When 停止を始めた後、電池が尽きる前に商用電源が戻る, the UPS 連動停止構成 shall 停止を途中でやめずに 5 台の停止を完了させ、その後に運用者の操作なしに 5 台を起動させる。
3. When 停止を始める前に商用電源が戻る, the UPS 連動停止構成 shall どの機器も停止させない。
4. The UPS 連動停止構成 shall 5 台それぞれの「通電で起動」の設定の内容と、それを確かめた日を記録する。

### Requirement 4: 電源の事象の通知

**Objective:** As a ホームラボ運用者, I want 停電や UPS の異常に気づきたい, so that 停止の前後の状況を把握できる

#### Acceptance Criteria

1. When UPS が電池給電に切り替わる、または商用電源が復旧する, the UPS 連動停止構成 shall 運用者へ通知する。
2. When 連動停止を始める, the UPS 連動停止構成 shall OPNsense が停止する前に運用者へ通知する。
3. If NUT が UPS と通信できなくなる, then the UPS 連動停止構成 shall 運用者へ通知する。
4. The UPS 連動停止構成 shall 通知を、ホームラボの既存の通知の仕組みを通して送る。

### Requirement 5: 設定の宣言化

**Objective:** As a ホームラボ運用者, I want NUT の設定をリポジトリの宣言から再現したい, so that 5 台の設定を手作業に頼らずに揃えられる

#### Acceptance Criteria

1. The UPS 連動停止構成 shall OPNsense・n100・hp-z440・akishima・TrueNAS の NUT の設定を宣言として持ち、その宣言から適用する。
2. When 宣言と実機が一致している状態で適用する, the UPS 連動停止構成 shall 変更を報告しない (冪等である)。
3. The UPS 連動停止構成 shall 宣言にシークレット値を書かず、公開リポジトリに載せられない値は Infisical から供給する。

### Requirement 6: UPS の状態の統計

**Objective:** As a ホームラボ運用者, I want 追加の費用をかけずに UPS の状態の推移を見たい, so that 停電の履歴と、負荷や電池の変化の傾向を後から把握できる

#### Acceptance Criteria

1. The UPS 連動停止構成 shall UPS の給電の状態・電池残量・残り時間を継続して記録し、推移をグラフで見られるようにする。
2. The UPS 連動停止構成 shall 電池残量と残り時間の 1 時間ごとの統計を、期限で消さずに保持する。
3. The UPS 連動停止構成 shall 統計の記録に、UPS を操作する権限を使わない。
4. If 統計を記録する機器が停止する, then the UPS 連動停止構成 shall 連動停止と通知を、その影響を受けずに続ける。
