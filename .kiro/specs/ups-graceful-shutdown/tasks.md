# Implementation Plan

前提: `opnsense-iac` の適用 (インベントリ・`opnsense` role・`group_vars/opnsense`) が済み、TrueNAS が導入済みで `terraform-truenas/` があること。どちらかが無ければ、該当するタスクに着手せず止まる。

- [x] 1. 共通の値と秘匿値を宣言する
  - secondary の 4 台の IP (`192.168.1.3`・`192.168.1.2`・`192.168.1.4`・`192.168.1.10`) と monuser のパスワードの参照を、OPNsense と Proxmox ノードの両方から使える場所に宣言する
  - NUT の admin と monuser のパスワードを Infisical の 3 つのキーに登録する (monuser の値は terraform 用のキーにも同じ値で入れる)。値を会話や出力に出さない
  - `vault.yml.example` に新しい秘匿値の名前を載せる
  - 完了の状態: `infisical run` の下の `ansible-inventory --host` で、パスワードの変数が空でない値に解決される (値は表示せず、長さだけを確かめる)
  - _Requirements: 5.3_

- [ ] 2. OPNsense を NUT の primary にする
- [ ] 2.1 NUT の宣言と、それを適用する stage を足す
  - プラグインの一覧に os-nut を足し、`opnsense_nut` を宣言する (待受は `127.0.0.1`・`192.168.10.1`・`192.168.1.1`、driver は usbhid-ups、引数は `port=auto`・`ignorelb`・`override.battery.runtime.low` の仮の値)
  - `opnsense` role の stage の並びで、プラグインの導入の後・フィルタ規則の前に NUT の適用を足す。check mode で os-nut が未導入なら、差分の代わりに「未導入」と表示して飛ばす
  - preflight で、NUT の 2 つのパスワードが空でなく既定値 `Password` でないことを assert する
  - 完了の状態: `--check --diff` で、os-nut の導入と NUT の設定が差分として表示され、OPNsense に変更が無い
  - _Requirements: 1.1, 1.2, 5.1, 5.3_

- [ ] 2.2 3493/tcp を通すフィルタ規則を宣言する
  - DMZ の secondary の 4 台から `192.168.1.1` の 3493/tcp、k3s-agent-z440 `192.168.1.152` から `192.168.1.1` の 3493/tcp、console-pi `192.168.10.100` から `192.168.10.1` の 3493/tcp を通す 3 件を、それぞれのインタフェースの self 宛ての block より前に置く
  - 完了の状態: `--check --diff` で 3 件だけが追加として表示され、既存の規則の順序に差分が無い
  - _Requirements: 1.2, 1.3, 6.1_

- [ ] 2.3 自動の戻しで NUT の設定ファイルも作り直す
  - `opnsense` role の commit の予約の本体の tailscale の再起動の後、戻しの完了の目印を作る前に、NUT のテンプレートの再生成と再起動の 2 コマンドを足す
  - 完了の状態: opnsense-iac の「commit の確認を意図的に失敗させる実行」で戻った後、`/usr/local/etc/nut/` の設定ファイルが戻した後の `config.xml` の内容と一致する
  - _Requirements: 5.1_

- [ ] 2.4 OPNsense に適用し、UPS の読み取りと接続元の制限を確かめる
  - playbook で適用し、OPNsense で `upsc ups@127.0.0.1` が `ups.status`・`battery.charge`・`battery.runtime` を返すこと、`driver.flag.ignorelb` が立ち、`battery.runtime.low` が宣言の値を返すことを確かめる
  - 宣言に無い DMZ のホストから `192.168.1.1:3493` に届かないことを確かめる
  - 完了の状態: 2 回目の適用が `changed=0` で、上の読み取りの結果が `manual-operations.md` に記録されている
  - _Requirements: 1.1, 1.3, 2.8, 5.2_

- [ ] 3. Gatus で電源の事象を通知する
- [x] 3.1 (P) Gatus のテンプレートに件ごとの指定を足す
  - 件ごとの `body`・`interval`・`alerts[].failure-threshold` を任意で指定できるようにし、`conditions` と `body` を `to_json` で出す
  - 完了の状態: 既存の全件について、生成される設定の意味 (YAML としてパースした値) が変更の前と同じで、`"` と `\n` を含む値を持つ試験用の件を足しても YAML としてパースできる
  - _Requirements: 4.4_
  - _Boundary: Gatus の UPS 監視_
  - _Depends: 2.4_

- [ ] 3.2 UPS の 3 件を足して console-pi に適用する
  - `ups-on-battery`・`ups-shutdown`・`ups-nut-comm` を、間隔 15 秒・発報閾値 1 回で `tcp://192.168.10.1:3493` に足す
  - 商用電源を短く抜いて `ups-on-battery` の発報と解消が Discord に届くこと、OPNsense の NUT の driver を止めて `ups-nut-comm` が発報することを確かめる (閾値を下回る前に戻すので停止は起きない)
  - 完了の状態: 3 件が Gatus の状態の API で up になり、上の 2 つの通知が届いている
  - _Requirements: 4.1, 4.3, 4.4_

- [ ] 4. (P) Proxmox ノードを NUT の secondary にする
  - Proxmox ノードに nut-client を入れ、`MODE=netclient`、`MONITOR ups@192.168.1.1 1 monuser … secondary`、`SHUTDOWNCMD "/sbin/shutdown -h +0"` を設定する role と playbook を作り、`site.yml` から import する
  - `upsmon.conf` は 0640 root:nut。設定が変わったら nut-monitor を再起動する
  - 完了の状態: 全ノードで `upsc ups@192.168.1.1` が読め、nut-monitor が起動していて、2 回目の適用が `changed=0`
  - _Requirements: 1.2, 2.5, 2.6, 5.1, 5.2, 5.3_
  - _Boundary: nut_client_
  - _Depends: 2.4_

- [ ] 5. (P) TrueNAS を NUT の secondary にする
  - `terraform-truenas` に UPS サービスの設定 (`SLAVE`、`192.168.1.1:3493`、`LOWBATT`、`shutdowncmd` は `sleep <仮の待ち時間>; /sbin/shutdown -P now`) とサービスの有効化を宣言する。monuser のパスワードは sensitive な変数で渡す
  - 完了の状態: apply の後の `terraform plan` が差分 0 で、TrueNAS の UPS サービスが OPNsense の upsd から状態を読めている
  - _Requirements: 1.2, 2.4, 2.6, 5.1, 5.2, 5.3_
  - _Boundary: TrueNAS の UPS サービス_
  - _Depends: 2.4_

- [ ] 6. 停止の待ち合わせと UPS の出力断を入れる
- [ ] 6.1 閾値と待ち時間を実測から決める
  - OPNsense で平常の負荷のもとの `battery.runtime`・`battery.charge` を読む
  - Proxmox 3 台と TrueNAS の過去の停止の journal から停止の時間を測る
  - TrueNAS の待ち時間、停止フックの上限、`override.battery.runtime.low` を design の手順で決め、宣言の仮の値を置き換える。閾値が満充電の `battery.runtime` の半分を超えるなら、止まって報告する
  - preflight に「閾値 > 停止フックの上限 + 20 + 60 + 90」の assert を足す
  - 完了の状態: 読んだ値・決めた値・根拠が `manual-operations.md` にあり、宣言のコメントがそこを指し、assert が通る
  - _Requirements: 2.1, 2.7_
  - _Depends: 4, 5_

- [ ] 6.2 停止フックを作り、NUT の stage で置く
  - design の停止フックの判定と動作 (`/etc/killpower` が無ければすぐ返る、2 回目はすぐ返る、ICMP で 4 台の停止を待つ、猶予、上限での打ち切り、syslog への記録) をテンプレートにし、NUT の stage が置くようにする
  - OPNsense を止めずに試せる形にし、3 つの分岐 (印が無い、印がある、上限で打ち切る) を OPNsense 上で実行して確かめる
  - 完了の状態: フックが `/usr/local/etc/rc.syshook.d/stop/` に root:wheel 0755 で置かれ、3 つの分岐が期待どおりの時間で返り、syslog に記録が残る
  - _Requirements: 2.2, 2.3_

- [ ] 6.3 UPS の出力断を有効にする
  - `opnsense_rc_conf_local` に `nut_upsshut="YES"` を足して適用する
  - `rc.conf.local` が変わるので、この適用の commit で tailscaled が 1 回再起動する (opnsense-iac の仕組み)。適用はその前提で行う
  - 完了の状態: `/etc/rc.conf.local` にその行があり、普段の停止の経路 (`/etc/killpower` が無い) では `upsdrvctl shutdown` が走らない条件であることを、nut の rc スクリプトの読み取りで確かめてある
  - _Requirements: 3.1, 3.2_

- [ ] 7. 5 台の BIOS を「通電で起動」に揃えて記録する
  - hp-z440 の `Power state after power loss` を `Power On` にする
  - n100・akishima・OPNsense の N150 機・Gen10 は現地で BIOS 画面を見て、AC 復電時の起動を `Power On` 相当にする (運用者の作業)
  - 完了の状態: 5 台のメーカー・型番・項目名・設定した値・確かめた日が `manual-operations.md` に記録されている
  - _Requirements: 3.1, 3.4_

- [ ] 8. 実機で全体の試験を行う (運用者の承認を得た時間帯に、全台が止まる前提で行う)
- [ ] 8.1 商用電源があるまま連動停止を起こす
  - OPNsense で `upsmon -c fsd` を実行し、Proxmox 3 台 → TrueNAS → OPNsense の順に止まること、停止フックの待った時間、UPS が出力を切るまでと戻すまでの秒数、5 台が自動で起動すること、Proxmox の `onboot` のゲストが起動すること、`ups-shutdown` の通知が届くことを確かめる
  - UPS が出力を入れ直さなかった場合は、復旧してから止まり、design の Open Questions の代わりの手段を検討するために報告する
  - 完了の状態: 上の観測の結果が `manual-operations.md` に記録され、5 台が起動して Gatus の全件が up に戻っている
  - _Requirements: 2.1, 2.2, 2.3, 2.4, 2.5, 3.2, 4.2_

- [ ] 8.2 商用電源を抜いて停止と復電を確かめる
  - 商用電源を抜き、閾値を下回る前に戻して、どの機器も止まらないことを確かめる
  - 閾値を一時的に高い値にして再び抜き、停止の途中で hp-z440 から upsd への経路を切って hp-z440 が自分で止まることを確かめる。全台が止まって UPS の出力が切れた後に商用電源を戻し、5 台が自動で起動することを確かめる
  - 一時的な閾値を宣言の値に戻して適用する
  - 完了の状態: 上の結果が `manual-operations.md` に記録され、閾値が宣言の値に戻り、`--check` の差分が 0
  - _Requirements: 2.6, 2.8, 3.1, 3.3_

- [ ] 9. (P) Home Assistant で UPS の統計を取る
  - 稼働中の Home Assistant に標準の NUT 連携を `192.168.1.1:3493`、UPS 名 `ups`、利用者とパスワードなしで登録する
  - 残り時間のセンサーを有効にし、それを写すテンプレートセンサーのヘルパーを `state_class: measurement` で作る
  - 給電の状態・電池残量・残り時間を 1 つのダッシュボードのグラフに出す
  - 完了の状態: 電池残量と残り時間が `upsc` の値と一致し、1 時間後に両方の統計が作られ、UPS を操作するボタンやスイッチが無い。登録した内容が `manual-operations.md` に記録されている
  - _Requirements: 6.1, 6.2, 6.3, 6.4_
  - _Boundary: Home Assistant の UPS 統計_
  - _Depends: 2.4_
