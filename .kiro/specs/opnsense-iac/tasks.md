# Implementation Plan

## 全期間の制約

以下は全タスクの着手前の制約として扱う。

- OPNsense への書き込みは、design の P0・P1 の手作業と、`playbooks/opnsense.yml`・`playbooks/opnsense_migrate.yml` の実行に限る。適用の前に必ず `--check --diff` で差分を確かめる
- 前回の実行の戻しの予約や適用前の複写が OPNsense に残っている間は、適用を再実行しない (preflight が止める。止まったら原因を確かめて報告する)
- 宣言に無い規則・エイリアス・host override・ルート・範囲を消さない。消すものは宣言に `state: absent` で明示する (要件 4.3)
- Console セグメント (`192.168.10.0/24`) を tailnet に広告せず、Private から Console への到達も開けない (要件 1.3)
- シークレットの値 (API キー・シークレット、`config.xml`・`AdGuardHome.yaml` の中身) をリポジトリ・コマンド行・会話ログに出さない。Infisical の確認はキー名だけで行う
- 検証用の振る舞い (自動の戻しの強制失敗、途中の失敗、切断) は、design が本番で行うと定めたもの以外は使い捨て VM (OPNsense 26.7.11) で行う

## Phase 1: 土台

- [x] 1. 依存とインベントリ
- [x] 1.1 collection と HTTP クライアントを宣言して導入する
  - `oxlorg.opnsense` をコミット `c7907a15f115915f65ca5db592b6208ba8baa1b1` 固定の git 参照で collection の要件に足す
  - `httpx[http2]` を Python の依存に足し、ロックファイルを更新する
  - 完了時、作業機で collection がそのコミットで導入され、`httpx` が HTTP/2 付きで import できる
  - _Requirements: 1.1_

- [x] 1.2 OPNsense をインベントリに載せ、宣言の骨格を作る
  - ホスト `opnsense` (`192.168.1.1`、SSH 2222、root、`/usr/local/bin/python3`) を `target_hosts` の外の独立したグループ `opnsense` に載せる
  - `group_vars/opnsense` に API の接続先 (`192.168.1.1:443`、証明書を検証する) と、design の宣言のスキーマの変数を空または既定値で置く。秘匿値は右辺だけ環境変数から読み、名前の一覧を `vault.yml.example` に載せる
  - `group_vars/all` の `opnsense_api_*` のコメントの消費者を `playbooks/opnsense.yml` に直し、Web GUI の証明書の変数 `opnsense_webgui_cert_pem` の置き場所を作る
  - 完了時、インベントリのパースが通り、既存の Linux 向けの play の対象に `opnsense` が含まれない
  - _Requirements: 1.1, 3.6_

## Phase 2: bootstrap (手作業、manual-operations に記録)

- [x] 2. 版の更新の記録と適用経路の資格情報
- [x] 2.1 手動で行った版の更新を記録する
  - 25.7.11_9 → 26.1.2 → 26.1.11 → 26.7.7 → 26.7.11 の経路 (運用者が Web UI の System: Firmware で実施) と、各段の後に確かめた項目 (版・サービスの稼働・DNS の応答)、各段の前に OPNsense の外へ `config.xml` を退避したかどうかを `manual-operations.md` に書く
  - 完了時、`manual-operations.md` に 4 段すべての経路・確認項目・退避の有無がある
  - _Requirements: 2.1, 2.2_

- [x] 2.2 Web GUI の証明書を作り直す
  - SAN を `IP:192.168.1.1`・`IP:192.168.10.1`・`DNS:OPNsense.internal` とした自己署名の証明書を作り、Web GUI の証明書をそれに切り替える
  - 証明書 (公開情報) を `opnsense_webgui_cert_pem` に書く。戻し方 (元の証明書へ切り替える) を記録する
  - 完了時、作業機からその証明書で `https://192.168.1.1/` の検証が通り、Gatus の `opnsense` と Caddy の `opnsense-admin` が引き続き up である
  - _Requirements: 1.1_

- [x] 2.3 API 用の利用者とキー、root の接続鍵を用意する
  - 利用者 `iac` と `config-backup` を design の権限で作り、API キーを発行して `OPNSENSE_API_KEY`・`OPNSENSE_API_SECRET`・`OPNSENSE_CONFIG_BACKUP_API_KEY`・`OPNSENSE_CONFIG_BACKUP_API_SECRET` として Infisical に値を表示せずに登録する
  - root の Authorized keys (Web UI の欄) に作業機の接続鍵の公開鍵を足す
  - 完了時、Infisical に 4 つのキーが名前で揃い、`iac` のキーで `GET /api/core/firmware/status` が 200 を返し、作業機から `192.168.1.1:2222` に鍵で SSH できる
  - _Requirements: 1.2_

## Phase 3: 適用の role

- [x] 3. 事前確認と区分の分類
- [x] 3.1 事前確認を作る
  - 3 区間 (`workstation->opnsense:443`、`opnsense api auth`、`workstation->opnsense:2222`) の到達を確かめ、失敗したら区間名を付けて止まる。API の認証の失敗は再試行しない
  - 作業機から `ssh-keyscan -p 2222` で得たホスト鍵を、インベントリの接続が使う known_hosts に記録する
  - どの書き込みよりも前に、前回の予約と適用前の複写が残っていないことを確かめ、残っていれば `opnsense rollback reservation` として止まる
  - 宣言の assert を行う: 広告するルートに Console とそれを含む・それに含まれるルートが無い、規則・dnsmasq の範囲とオプションの説明が一意で空でない、host override の (`hostname`、`domain`、`record_type`) が一意、API キーが空でない、宣言の権限 ID が実機の一覧にある、`iac` の権限が role の使う権限を含む、outbound NAT のモードが `hybrid`
  - 完了時、本番で事前確認が通り、使い捨て VM で 443 を塞ぐと区間名付きで止まって OPNsense への書き込みが無く、予約を残した状態で再実行すると止まる
  - _Requirements: 1.1, 1.3, 1.4, 2.4_

- [x] 3.2 `config.xml` の区分の分類と検査を作る
  - design の初期値どおりに、宣言する区分と宣言しない区分 (理由付き) を宣言に書く
  - SSH で最上位と `OPNsense/*` の区分の名前だけを列挙し (値は読まない)、どちらにも無い区分を警告として表示する。check mode でも適用でも実行し、適用は止めない
  - 完了時、本番の check の実行で未分類の区分が 0 件と表示され、使い捨て VM で区分を足すとそれが警告として出て適用は続く
  - _Requirements: 3.7, 3.8_

- [x] 4. 宣言の stage
- [x] 4.1 (P) プラグインと利用者を stage する
  - 宣言のプラグインを導入し、この実行で新たに入れたものを記録する。`os-adguardhome-maxit` は導入せず `pkg info -e` で有無だけを確かめ、無ければ導入手順を示して止まる
  - 利用者の権限は `user` の `privilege:` だけで合わせ、パスワードは渡さない
  - 完了時、使い捨て VM で check の差分 → 適用 → 2 回目 `changed=0` を満たし、本番の check で 13 件のプラグインと 2 人の利用者の差分が 0 である
  - _Requirements: 1.2, 3.1, 3.3, 4.3_
  - _Boundary: opnsense role (stage_packages, stage_accounts)_

- [x] 4.2 (P) OPNsense 上の 3 ファイルを stage する
  - `/etc/rc.conf.local`・`/boot/loader.conf.local`・mimugmail の repo の設定を宣言の内容で置き (0644、root:wheel)、`rc.conf.local` が変わったことを commit へ渡す
  - 完了時、本番の check で 3 ファイルの差分が 0 で、使い捨て VM で内容を変えると差分が出て、適用すると一致する
  - _Requirements: 3.2, 3.3_
  - _Boundary: opnsense role (stage_files)_

- [x] 4.3 (P) エイリアス・規則・NAT を stage する
  - エイリアス、規則 (説明で照合)、Destination NAT、Source NAT を反映なしで書く。`state: absent` の明示は規則・NAT を先、エイリアスを後に処理する
  - 完了時、使い捨て VM で check の差分 → 適用 → 2 回目 `changed=0` を満たし、stage の後も pf の規則が変わっていない
  - _Requirements: 2.4, 3.1, 3.3, 4.3_
  - _Boundary: opnsense role (stage_firewall)_

- [x] 4.4 (P) Unbound・Tailscale・node_exporter・Hostwatch を stage する
  - host override を (`hostname`、`domain`、`record_type`) で照合して書き、Unbound の全般設定は全項目を書く
  - Tailscale・node_exporter・Hostwatch は API で実機の値を読み、宣言した項目だけを比べて違うときだけ書く。check mode では書かずに差分を表示する
  - 広告するルートは照合キー `subnet` で追加・更新し、宣言外のルートは消さない。`preAuthKey` は扱わない
  - 完了時、使い捨て VM で 2 回目 `changed=0` を満たし、同じ値での実行が `changed` にならない
  - _Requirements: 1.3, 3.1, 3.3, 3.5_
  - _Boundary: opnsense role (stage_unbound, stage_services)_

- [x] 4.5 (P) dnsmasq の DHCP を stage する
  - general を全項目で書き (`port: 0`、インタフェースは表示名)、範囲とオプションを説明で照合して書く
  - 説明が空の範囲を消すときは、実機の説明が空の範囲が 2 件以上ないことを assert してから消す
  - 完了時、使い捨て VM で 2 回目 `changed=0` を満たし、dnsmasq が 53 番を待ち受けない
  - _Requirements: 3.1, 3.3, 4.3_
  - _Boundary: opnsense role (stage_dhcp)_

- [x] 4.6 (P) システムの設定を適用するスクリプトを作る
  - 宣言の JSON を標準入力で受け、`<system>`・`ntpd`・Tailscale の `loginServer`・ISC DHCP の無効化を実機と比べ、違うときだけ Config のロックを取って保存し、変わった区分ごとに後続処理を呼ぶ
  - `webgui restart`・`openssh restart` は切り離して起動する。保存の後に読み直して宣言どおりでなければ失敗する
  - `--check` では保存も後続処理も呼ばず、項目ごとの差分を返す。check mode では複写とは別の一時の場所に置いて実行する
  - 完了時、使い捨て VM で、2 回目の実行で `/conf/backup` の世代が増えず、`--check` が保存せず、保存の直後に古い内容で書き戻すと失敗する
  - _Requirements: 3.1, 3.3, 3.4, 3.5_
  - _Boundary: opnsense role (apply_system)_

- [ ] 5. 反映・自動の戻し・報告
- [x] 5.1 戻しの予約と戻しの本体を作る
  - 戻しの本体 (書き戻し・世代の作成・全体の再読込み・4 つのテンプレートの作り直しとサービスの再起動・65 秒後の比較と最大 3 回のやり直し) と、宣言する区分を 2 つの `config.xml` で比べる仕組みを作る
  - 予約の掛け方・生存の判定・取り消し・掛け直し・発火後の待ちを、design の目印 (`…fired`・`…done`・`…failed`) とプロセスグループへの TERM で作る
  - 完了時、使い捨て VM で、取り消した予約がプロセスも pid ファイルも残さず、同じ pid ファイルで掛け直せ、発火後の取り消しが TERM を送らずに本体が最後まで走り、Zenarmor の古い内容での保存を模すとやり直して一致し、3 回とも競合させると `…failed` が置かれる
  - _Requirements: 4.1_

- [x] 5.2 commit を作る
  - 複写と OPNsense の外の控えの取得、stage の前の予約、反映の直前の掛け直し、変更のあった対象だけの反映、システムの設定の適用、Tailscale の切り離した再起動、新しい接続での予約の掛け直しを design の手順どおりに行う
  - 作業機の状態を消し、新しい接続で (a) SSH、(b) API の一覧、(c) console-pi からの新しい接続での外部 HTTPS を確かめ、3 つとも成功したら予約を外して複写を消す。P2' 向けに複写を残す指定を受ける
  - 検証専用に、確認を意図的に失敗させる指定を受ける
  - 完了時、使い捨て VM で、確認の失敗で予約が残って 120 秒後に適用前へ戻り、成功で予約と複写が消える
  - _Requirements: 4.1_

- [x] 5.3 stage の失敗時の戻しを作る
  - 予約を取り消し、戻しの本体を同期で実行して適用前へ戻し、この実行で入れたプラグインを外し、新しい接続で事前確認の 3 区間が通ることを確かめて複写を消す
  - 予約が発火済みなら完了を待ち、待てなければ手動の復元手順を表示して止まる
  - 完了時、使い捨て VM で、不正な値の規則で stage を失敗させると `/conf/config.xml` が適用前と同じハッシュに戻り、予約も複写も残らない
  - _Requirements: 4.2_

- [x] 5.4 報告を作る
  - 宣言外の規則・エイリアス・host override・ルートを、組込みのエイリアスの除外一覧を除いて表示する (削除しない)
  - check mode では、`changed` になった宣言の要素ごとに実機の値と宣言の値を項目単位で並べ、システムの設定の差分と未分類の区分も表示する
  - 完了時、使い捨て VM で宣言外の規則を 1 件足すとそれが一覧に出て消されず、宣言を 1 項目変えた check でその項目の実機の値と宣言の値が並ぶ
  - _Requirements: 3.4, 4.3_

- [x] 5.5 適用の入口をつなぐ
  - 事前確認 → 区分の検査 → stage → commit → 報告の順に呼び、stage の失敗で 5.3 へ、check mode では事前確認・区分の検査・差分の表示だけを行う
  - 独立した入口として `site.yml` の一覧のコメントに足し、ansible-lint を通す
  - 完了時、使い捨て VM で check の実行が OPNsense に何も書かず (`/conf/config.xml` のハッシュが変わらない)、適用の 2 回目が `changed=0` で終わる
  - _Requirements: 1.1, 3.3, 3.4_

- [x] 6. (P) 疎通の確認の role と入口を作る
  - 確認項目 (管理経路、Console、DMZ、tailnet → DMZ、DMZ → tailnet、外部公開、LAN・Private・IoT) を宣言し、基準の取得と比較を行う
  - LAN・Private・IoT は、その時点で DHCP を担うデーモン (P2' の前は `dhcpd`、後は dnsmasq) が opt2・opt6 で 67/udp を待ち受けていることを確かめ、apply の後に作られた状態 (`pfctl -vss` の `age` で判定) の件数は記録だけする
  - 基準の取得は必須の項目が 1 つでも失敗したら止まり、所要時間を記録する
  - 完了時、本番で基準の取得が全項目成功し、直後の比較が全項目一致する
  - _Requirements: 2.5_
  - _Boundary: opnsense_verify role_
  - _Depends: 2.3_

- [x] 7. (P) 設定の控えの role を作る
  - console-pi で `config.xml` を API から、`AdGuardHome.yaml` を控え専用の鍵の SSH で取り寄せる systemd の service と timer (`*-*-* 03:40:00`) を作り、失敗を既存の通知へ流す
  - XML の検証、直前と同じ内容なら保存しない、14 世代の保持、`/var/backups/opnsense-config/` (0700、ファイルは 0600) を作る。宅外へは置かない
  - 控え専用の鍵を作って公開鍵を表示し、鍵が未登録の間は `AdGuardHome.yaml` の取得だけが登録手順を示して失敗する
  - console-pi に `picocom` を入れ、`console.yml` に play を足し、`host_vars/console-pi` に控え用のキーを束縛する
  - 完了時、console-pi で即時実行すると `config.xml` の世代が 0600 でき、同じ内容での 2 回目は世代が増えない
  - _Requirements: 5.1, 5.2_
  - _Boundary: opnsense_config_backup role_
  - _Depends: 2.2, 2.3_

## Phase 4: 本番への導入

- [x] 8. 適用経路と控えを本番で動かす (P1)
  - console-pi に控えの role を適用し、表示された控え専用の公開鍵を root の Authorized keys に `restrict,command="cat /usr/local/AdGuardHome/AdGuardHome.yaml"` を付けて載せ、`configctl auth sync user root` で反映する (手作業の部分は manual-operations に記録)
  - 完了時、即時実行で `config.xml` と `AdGuardHome.yaml` の世代ができ、控え専用の鍵で別のコマンド・端末・ポート転送が拒まれ、作業機から `playbooks/opnsense.yml` の事前確認が通る
  - _Requirements: 1.1, 5.1_

- [ ] 9. legacy 規則と outbound NAT を MVC へ移す (P2)
- [x] 9.1 移行の入口を作る
  - export の実行で CSV を作業機の一時ディレクトリに書き、apply の実行で説明を書いた CSV を受け取る。どちらの実行も最初に事前確認を行い、`iac` に `page-all` を足して終わりに成否に関わらず外し、外れたことを読み直して確かめる
  - apply は、取り込み前の複写を 1 回だけ取り、基準の取得と所要時間の確認 (300 秒を超えたら始めない)、floating の legacy 規則の確認、`sequence` の振り直し、取り込み・件数の確認・削除・反映の各呼び出しの直前の予約、pf の正規化比較、基準との比較を design の手順どおりに行い、1 つでも失敗したら複写から戻す
  - 完了時、使い捨て VM の legacy 規則 2 件で、移行の前後で pf の正規化比較が一致し、比較を意図的に失敗させると取り込み前へ戻り、どちらの場合も `iac` に `page-all` が残らない
  - _Requirements: 1.2, 2.3, 2.4, 2.5_

- [ ] 9.2 本番で移行する
  - export で取り出した CSV の説明が空の規則すべてに一意の説明を書き、apply を実行する
  - 完了時、本番で pf の規則と NAT の正規化比較が一致し、疎通の確認の比較が全項目一致し、legacy 形式の規則が 0 件、`iac` に `page-all` が無い。経過を `manual-operations.md` に記録する
  - _Requirements: 2.3, 2.4, 2.5_

- [ ] 10. Private・IoT の DHCP を dnsmasq へ切り替える (P2')
  - 実機の ISC DHCP の opt2・opt6 の値から範囲 (opt2 は `192.168.20.2` から) とオプションを宣言に書き、dnsmasq に残っている説明の空の範囲を `state: absent` で明示する
  - 複写を残す指定で適用し、疎通の確認で Private・IoT の DHCP を確かめる。失敗したら複写から戻す。成功したら複写を消し、別の実行で `os-isc-dhcp` を `state: absent` にして外す
  - 完了時、opt2・opt6 で dnsmasq が 67/udp を待ち受けて dhcpd が動いておらず、両セグメントの端末がリースを更新でき、`os-isc-dhcp` が導入されていない
  - _Requirements: 3.1, 4.3_

- [ ] 11. 実機の値を宣言に書き、差分 0 にする (P3)
- [ ] 11.1 宣言を実機の値で埋める
  - エイリアス、規則、Destination NAT 4 件、Source NAT、host override 7 件、Unbound の全般設定、Tailscale とルート、node_exporter、Hostwatch、dnsmasq の general、システムの設定 (`ntpd` を含む)、プラグイン、3 ファイル、宣言外の一覧の除外を、実機から読み出して宣言に書く。シークレットは書かない
  - 完了時、本番で `--check --diff` の差分が 0 で、未分類の区分が 0 件である
  - _Requirements: 3.1, 3.2, 3.6, 3.7_

- [x] 11.2 宣言の外として書かれた記述を直す
  - host override を宣言の外のものとして書いている `roles/vps_proxy/defaults`・`roles/mailserver/defaults`・`terraform/cloudflare_dns.tf` のコメントと、Gatus の `kanidm-ldaps-dns` の説明を、`group_vars/opnsense` の宣言を指す記述に直す
  - steering の tech.md の Tailscale の節と Host Access の表に OPNsense (`192.168.1.1`、root、tailnet 経由、SSH は 2222) を足す
  - 完了時、リポジトリに「OPNsense の host override は手作業・コード管理外」とする記述が残っていない
  - _Requirements: 3.1_

## Phase 5: 検証

- [ ] 12. 本番での受け入れの確認
- [ ] 12.1 冪等性と Zenarmor の書き換えを確かめる
  - 適用を 2 回続けて 2 回目が `changed=0` で終わること、Zenarmor の周期を 1 回跨いだ後の check の差分が 0 であることを確かめる
  - 完了時、2 回目の適用の結果と、跨いだ後の check の結果がどちらも差分 0 である
  - _Requirements: 3.3, 3.4, 3.5_

- [ ] 12.2 自動の戻しを本番で確かめる
  - 管理経路を塞がない無害な規則 (無効の規則 1 件の追加) を、確認を意図的に失敗させる指定で適用する
  - あわせて、手順 3〜3b に掛かった時間を記録し、120 秒の待ち時間に収まることを確かめる
  - 完了時、120 秒後に規則が消え、事前確認が通り、`core/backup/download/this` の SHA-256 が `/conf/config.xml` と一致する
  - _Requirements: 4.1_

- [x] 12.3 外部への経路の確認が WAN 側の誤りを検出することを確かめる
  - 使い捨て VM の後ろにクライアントを置き、outbound NAT を誤らせた宣言で適用して、新しい接続での外部 HTTPS の確認が失敗し、予約が適用前へ戻すことを確かめる
  - stage の途中で作業機の SSH と API の接続を切り、予約の待ち時間の後に `/conf/config.xml` が適用前と同じハッシュに戻ることも確かめる
  - 完了時、両方の場合で `/conf/config.xml` が適用前のハッシュに戻り、予約も複写も残らない
  - _Requirements: 4.1, 4.2_
