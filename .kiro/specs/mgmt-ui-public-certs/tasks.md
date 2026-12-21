# Implementation Plan

- [x] 1. 基盤: 名前の一覧と発行用の認証情報
- [x] 1.1 管理画面の名前の一覧と共通の発行設定を宣言する
  - 6 台の管理画面について、名前・宛先アドレス・ポート・発行する製品の種別を、全ホスト共通の宣言に一か所で書く (確定値は design.md の EndpointCatalog の表)
  - Let's Encrypt 本番のディレクトリ、ACME アカウントの連絡先、Cloudflare のゾーン ID・アカウント ID・管理画面用トークンの参照を、Infisical の環境変数から読む形で同じ場所に足す
  - 名前がすべて `.mgmt.fickledev.com` で終わり重複しないこと、トークンが空でないことを、利用する playbook の冒頭で検査できるようにする
  - 例示ファイルに管理画面用トークンのキー名を足す
  - 完了状態: 宣言から 6 台・7 名前が引け、トークン未設定のまま検査を走らせると明示的に失敗する
  - _Requirements: 1.3, 2.1, 2.5, 6.1, 6.3_

- [x] 1.2 管理画面専用の DNS-01 トークンを発行し Infisical に登録する
  - Cloudflare で Zone.DNS:Edit・対象ゾーン `fickledev.com` のみのトークンを手作業で発行し、Infisical prod に `TF_VAR_cloudflare_mgmt_dns01_api_token` として登録する
  - 既存の `CLOUDFLARE_DNS01_API_TOKEN` は変更しない
  - トークン発行・Infisical へのキー追加・Let's Encrypt の規約への同意は、Git の外の作業として着手前にまとめて事前承認を取る
  - 完了状態: `infisical run` の子プロセスでキーが空でないこと (値は出力しない) と、トークンの権限が DNS 編集・単一ゾーンであることを Cloudflare の検証 API で確認できる
  - _Requirements: 3.4, 6.1, 6.2_

- [x] 2. PVE・PBS・TrueNAS の ACME と初回発行
- [x] 2.1 (P) PVE クラスタの ACME を宣言し 3 ノードで発行する
  - クラスタ共通の ACME アカウントと Cloudflare の DNS プラグインを宣言し、ノードごとに一覧の名前をドメインとして登録して初回発行する新しい role と薄い playbook を作る。ACME API は root@pam のトークンを拒否するため、SSH でノード上の pvesh / pvenode を実行する。、全体の playbook で PBS ストレージの設定より前に取り込む
  - 更新は製品の日次ジョブに任せ、role は期限による再発行をしない
  - 完了状態: 3 ノードそれぞれで IP へ接続し SNI に名前を指定した TLS 接続が、CA を足していない作業機で検証に成功し、発行者が Let's Encrypt、SAN にノードの名前が入っている。再適用が changed 0 で終わる
  - _Requirements: 1.1, 1.3, 3.1, 4.1, 4.2, 4.3_
  - _Boundary: PveAcme_

- [x] 2.2 PBS の ACME を宣言し発行する
  - 3.1 の後に行い、続けて 4.4 を適用する。PVE の PBS ストレージが IP 接続で旧証明書の fingerprint を固定しており、発行だけを先に行うと接続が切れる見込みのため
  - 既存の PBS の role に、ACME アカウント・DNS プラグイン・ノードのドメインを JSON で読んで差分があるときだけ設定する手順を足す
  - 初回発行は、現在の証明書の発行者が Let's Encrypt でないときだけ行う
  - 秘密を含む手順はログに出さない
  - 完了状態: PBS の 8007 に IP へ接続し SNI に名前を指定した TLS 接続が検証に成功し、発行者が Let's Encrypt。再適用が changed 0 で、PVE からの PBS ストレージが引き続き有効
  - _Requirements: 1.1, 1.3, 3.1, 4.1, 4.2, 4.3_
  - _Boundary: PbsAcme_

- [x] 2.3 (P) TrueNAS の ACME 証明書を作り Web UI に割り当てる
  - TrueNAS の Terraform に、トークンを state に残さない形の DNS authenticator、秘密鍵を保存しない CSR、ACME 証明書 (残り 30 日で更新)、Web UI の証明書の割当を足す
  - provider の接続先と検証設定はこの段では変えない (切り替えは 4.3)
  - 戻しの手順は、Web UI の証明書を既定の自己署名証明書 (id 1) に戻すこと
  - 完了状態: TrueNAS の 443 に IP へ接続し SNI に名前を指定した TLS 接続が検証に成功し、発行者が Let's Encrypt。直後の `terraform plan` が差分なし
  - _Requirements: 1.1, 1.3, 3.1, 4.1, 4.2, 4.3_
  - _Boundary: TruenasAcme_

- [x] 3. 名前解決と OPNsense の ACME
- [x] 3.1 一覧から host override を導き適用する
  - opnsense-iac の実装 (反映・時限の戻しを含む) が完了していることを確かめる。未完了なら止めて報告する
  - OPNsense の Unbound の host override に、一覧の全名前を既存の `ldaps.kanidm` と同じ形で足す。公開ゾーンにはレコードを作らない
  - 完了状態: 宅内の端末と tailnet の端末で全名前が宛先アドレスに解決され、公開の resolver からは私的アドレスが返らない。PVE 3 ノード・PBS・console-pi でも名前が宛先アドレスに解決される
  - _Requirements: 2.2, 2.3, 2.4_
  - _Depends: 1.1_

- [x] 3.2 OPNsense の ACME を宣言し、接続を変えずに発行する
  - opnsense-iac の枠組みに、ACME クライアントのプラグイン、API 利用者と必須権限への ACME 画面の権限、ACME の設定区分の「宣言する」分類、証明書・CA・trust 区分の理由の書き換え、cron 区分の理由の追記を足す
  - ACME の全般設定・アカウント・Cloudflare の検証方式・GUI 再起動の自動処理・証明書 (2 つの名前、60 日で更新) を宣言し、更新の cron を作る API を呼ぶ。発行は証明書の参照が空のときだけ行う
  - 発行後に証明書の参照を読み、Web GUI の証明書の指定に実行時に合成する。未発行なら既存の指定のままにする。Web GUI の別名に 2 つの名前を足す
  - この実行は IP と旧 PEM による検証のまま行う (段 3a)
  - 完了状態: 証明書が発行されて参照が埋まり、再実行が changed 0。Web GUI はまだ旧証明書を提示している
  - _Requirements: 1.1, 1.3, 3.1, 4.1, 4.2, 4.3_

- [x] 3.3 OPNsense の Web GUI と接続先を切り替える
  - OPNsense の API の接続先を名前にし、opnsense・opnsense_verify・移行・復元の各手順から旧 PEM による検証を除いて標準の信頼ストアで検証させ、旧 PEM の宣言を削除する
  - 1 回だけ検証を一時的に外す指定を付け、時限の戻しの予約で保護して、Web GUI の証明書の割当と接続先の名前化を同時に適用する (段 3b)
  - 続けて、次の OPNsense の適用より前に、console-pi の設定の控えの接続先を Console 側の名前にし、旧 PEM の指定を除く
  - 検証付きで再実行する (段 3c)
  - 完了状態: 両方の名前で Web GUI が Let's Encrypt の証明書を提示し、検証付きの再実行が changed 0、console-pi の設定の控えが成功する
  - _Requirements: 1.2, 5.1, 5.2, 5.3_

- [ ] 4. 利用側を名前と検証付きの接続に切り替える
- [x] 4.1 全機器の名前による検証付き接続を実測する
  - CA を足していない作業機から、全名前・全ポートに検証付きの TLS 接続と `-k` なしの HTTP 要求を行う
  - 1 台でも失敗したら止めて報告する。4.2〜4.4 の利用側の切り替えは、接続先の機器の検証成功だけを条件にし、この全名前の実測を待たない。4.5・4.6 より前にこの実測を終える
  - 完了状態: 7 名前すべてで検証に成功し、発行者が Let's Encrypt、SAN に名前が入っている
  - _Requirements: 1.1, 1.2, 1.3_
  - _Depends: 2.1, 2.2, 2.3, 3.3_

- [x] 4.2 (P) Terraform の Proxmox provider を名前と検証付きにする
  - 接続先を Infisical から Terraform の変数ファイルの `https://hp-z440.mgmt.fickledev.com:8006/` に移し、検証無効化を外す
  - 完了状態: `terraform plan` が差分なしで終わる
  - _Requirements: 5.1, 5.2, 5.3_
  - _Depends: 2.1, 3.1_
  - _Boundary: ClientTrust (terraform)_

- [x] 4.3 (P) Terraform の TrueNAS provider を名前と検証付きにする
  - 接続先を `wss://truenas.mgmt.fickledev.com/api/current` にし、検証無効化を外す
  - 完了状態: `terraform plan` が差分なしで終わる
  - _Requirements: 5.1, 5.2, 5.3_
  - _Depends: 2.3, 3.1_
  - _Boundary: ClientTrust (terraform-truenas)_

- [x] 4.4 (P) Ansible の PVE API と PBS ストレージを名前と検証付きにする
  - PVE API の接続先を一覧の hp-z440 の名前に替え、PBS ストレージの設定の role で検証を有効にする
  - PBS ストレージのサーバーを PBS の名前に替える。fingerprint の検査を外し、作成時に渡さず、既存の同期手順を「現在値に fingerprint があれば削除の指定を送る」に置き換える
  - 完了状態: 再適用が 2 回目で changed 0、PVE の PBS ストレージの設定に fingerprint が無くサーバーが名前、3 ノードでストレージが有効、PBS への手動バックアップ 1 件が成功する
  - _Requirements: 5.1, 5.2, 5.3_
  - _Depends: 2.1, 2.2, 3.1_
  - _Boundary: ClientTrust (proxmox_backup)_

- [ ] 4.5 (P) console-pi の Caddy と Gatus を検証付きにする
  - Caddy の OPNsense への upstream は IP のまま、TLS の名前に Console 側の名前を指定して検証を有効にする。テンプレートがその指定を出せるようにする
  - Gatus の OPNsense の監視を Console 側の名前と検証付きに替える
  - 完了状態: console-pi で Caddy 経由の OPNsense 画面が開け、Gatus の OPNsense の監視が成功する
  - _Requirements: 5.1, 5.2_
  - _Boundary: ClientTrust (console_proxy, console group_vars)_

- [ ] 4.6 使われなくなった固定値とキーを除く
  - 対象の管理画面について、検証無効化の語と PEM・fingerprint の固定がリポジトリに残っていないことを検索で確かめ、残りを除く
  - 例示ファイルから fingerprint のキーを除く
  - Infisical の `TF_VAR_proxmox_api_url`・`PROXMOX_API_HOST`・`PROXMOX_PBS_FINGERPRINT` を削除する。本番のシークレットの削除なので、事前承認を取る
  - 完了状態: 検索が 0 件で、キー削除後も 2 ルートの `terraform plan` と Ansible の再適用が成功する
  - _Requirements: 5.2, 6.3_

- [ ] 5. 期限監視と steering
- [ ] 5.1 期限監視と名前解決の監視を足す
  - 期限監視に PVE 3 ノード・PBS・TrueNAS の 5 件を足し、既存の OPNsense の 1 件を Console 側の名前に置き換える
  - Gatus に、既存の Kanidm の DNS チェックと同じ形で、Console 側の DNS に PBS の名前を問い合わせて宅内アドレスが返ることを条件にするチェックを足す
  - 完了状態: console-pi の日次検査を手動で 1 回走らせて 6 件すべて成功し、Gatus の DNS チェックが成功する
  - _Requirements: 2.2, 3.2, 3.3_

- [x] 5.2 steering に管理画面の証明書の方式と名前を書く
  - 技術 steering の TLS の節に、管理画面の名前の体系、各製品の内蔵 ACME、専用トークン、トークンを置く機器を追記する
  - 完了状態: steering から名前の一覧の置き場所と発行方式が引ける
  - _Requirements: 2.5, 6.3_

- [ ] 6. 受け入れの確認
- [ ] 6.1 更新・再読込・作り直しを確かめる
  - PVE の 1 ノードで強制更新し、pveproxy が新しい証明書を提示し、Terraform・Ansible・PBS ストレージの接続が設定変更なしに続くことを確かめる
  - PBS で強制更新し、同様に PVE からのストレージ接続が続くことを確かめる
  - OPNsense で API から再発行し、証明書の参照が変わらず Web GUI が新しい証明書を提示することを確かめる
  - PVE の 1 ノードで ACME 発行の証明書を消してから宣言を再適用し、手作業なしで Let's Encrypt の証明書を提示する状態に戻ることを確かめる
  - 上記の間、cert-manager の `*.fickledev.com` と VPS の certbot の証明書の発行日が変わらないことを確かめる
  - 完了状態: すべての確認が成功し、Let's Encrypt の重複証明書の上限 (名前ごとに週 5 枚) に達していない
  - _Requirements: 3.1, 3.4, 4.3, 5.3_

- [ ] 6.2 全体の冪等性と到達を確かめる
  - PVE の ACME・PBS・OPNsense・console-pi の playbook の再適用が changed 0、2 ルートの `terraform plan` が差分なし、各製品で発行日が変わっていないことを確かめる
  - 宅内と tailnet の端末からブラウザで全名前を開き、警告が出ないことを確かめる
  - 完了状態: すべての確認が成功する
  - _Requirements: 1.2, 2.2, 2.3, 4.2_

- [ ]* 6.3 TrueNAS の初回の自動更新後に差分が出ないことを確かめる
  - 発行から約 60 日後、middlewared の自動更新で同じ ID のまま証明書が替わったことを確かめ、`terraform plan` が差分なしで終わることを確かめる
  - 更新の仕組み自体は 6.1 (PVE・PBS・OPNsense) と provider のソースの判定で確かめてあるため、後回しにできる
  - 完了状態: 更新後の証明書が Web UI に提示され、plan が差分なし
  - _Requirements: 3.1, 4.2_
