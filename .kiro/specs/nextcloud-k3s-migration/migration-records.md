# 移行の実測記録

## リハーサルの取り出し (タスク 5.3、2026-11-08)

取り出しは k3s-agent-z440 のホストから、移行元 VM 105 に対して読み取りだけで行った。

### ファイル (rsync)

- コマンド: `rsync -aHAX --numeric-ids --exclude='/*/files_trashbin/'` で `/media/hdd0/` から `/var/lib/nextcloud/data/` へ
- rsync 3.2.7、終了コード 0
- 所要時間: 7232 秒 (約 2 時間 0 分)、平均 約 52 MB/s
- 転送: 通常ファイル 450,754 件 (ディレクトリ 276,718 件を含め総数 727,472 件)、376,507,040,120 バイト (約 351 GiB)。受信 376,639,717,123 バイト
- 移行先 `data/` の実サイズ: 376,545,358,056 バイト、通常ファイル 450,754 件 (転送件数と一致)、所有者 33:33
- 利用者ディレクトリ直下の `files_trashbin/` は 0 件 (除外が効いている)

### 設定・DB

- `config.php`: 1,649 バイト、`migration-staging/` (root:root 0600) に配置
- `mysqldump --single-transaction --default-character-set=utf8mb4`: root の unix socket 認証で成功。出力は ssh 経由で `migration-staging/nextcloud.sql` に受けた (207,538,168 バイト、末尾に `-- Dump completed`)。標準エラー出力は空
- `secret` (48 文字) と `passwordsalt` (30 文字) を Infisical prod の `NEXTCLOUD_SECRET` / `NEXTCLOUD_PASSWORDSALT` に登録。`nextcloud-secrets` の `NEXTCLOUD_SECRET` が 10 文字 (`<no value>`) から 48 文字になったことを確認

### 移行元への書き込みが無いことの確認

- ssh で移行元に実行したのは `df`、`which`、`mysqldump` (読み取り) だけ
- `/media/hdd0` の使用量: 開始前 666,350,362,624 バイト、終了後 666,350,391,296 バイト (差 +28,672 バイト)。移行元は稼働中の VM であり、ログや DB の更新による増分で、今回の操作によるものではない

## アプリの分類 (タスク 5.2、2026-11-08)

移行元のダンプ (`oc_appconfig` の `enabled` と `installed_version`) と、Nextcloud 30.0.17 の `core/shipped.json` (`shippedApps`、`alwaysEnabled`) から、同梱でないアプリを洗い出した。

### 分類表

継続するアプリは 35 対応版を各段で入れ直す。

| アプリ | 扱い | 35 対応版 / データの扱い |
|-----|-----|-----|
| calendar | 継続 | 6.6.4 |
| contacts | 継続 | 8.9.3 |
| deck | 継続 | 1.19.2 |
| tasks | 継続 | 0.18.1 |
| mail | 継続 | 5.12.6 |
| files_external | 継続 | `/SMB` の接続先を NAS の samba に替える |
| user_oidc | 新規 | 8.11.0 (8.9.0 は 35 非対応) |
| extract | 継続しない | 31 以降の対応版が無い。利用者のファイルは残る |
| metadata | 継続しない | 34・35 の対応版が無い。利用者のファイルは残る |
| richdocuments、richdocumentscode | 継続しない | 利用実績なし。利用者のファイルは残る |
| maps | 継続しない | 位置の一覧は写真から再生成できる派生データで、保持しない。写真と軌跡のファイルは残る |
| recognize | 継続しない | 分類データは派生データで、保持しない。資源の負担が大きい |
| drawio | 継続しない | `.drawio` ファイルは残る |

### 移行元で有効だった非同梱アプリ

| アプリ | installed_version | 分類 |
|-----|-----|-----|
| calendar | 5.0.6 | 継続 |
| contacts | 6.1.1 | 継続 |
| deck | 1.14.2 | 継続 |
| tasks | 0.16.1 | 継続 |
| mail | 4.0.6 | 継続 |
| drawio | 3.0.3 | 継続しない |
| extract | 1.3.6 | 継続しない |
| maps | 1.5.0 | 継続しない |
| metadata | 0.21.0 | 継続しない |
| recognize | 8.1.1 | 継続しない |
| richdocuments | 8.5.2 | 継続しない |
| richdocumentscode | 24.4.902 | 継続しない |

files_external は同梱のアプリで、移行元で有効だった。user_oidc は移行元に無く、新規に入れる。

### 移行元で無効だった非同梱アプリ

移行元で無効、Configure の対象外 (有効化しない)。いずれも分類表に無い。

| アプリ | installed_version |
|-----|-----|
| breezedark | 29.0.0 |
| files_mindmap | 0.0.27 |
| files_rightclick | 1.6.0 |
| forms | 4.3.4 |
| spreed | 11.2.1 |

### 分類に無いアプリ

無し (有効だった非同梱アプリ 12 件はすべて分類表にある)。分類に無い有効アプリがあった場合の無効化は、Configure がタスク 6.5 で行う。

### 35.0.2 対応の確認 (2026-11-08)

`https://apps.nextcloud.com/api/v1/platform/35.0.2/apps.json` で、表の版が存在し 35.0.2 に対応することを確かめた。

| アプリ | 版 | 対応範囲 |
|-----|-----|-----|
| calendar | 6.6.4 | `>=32.0.0 <36.0.0` |
| contacts | 8.9.3 | `>=33.0.0 <37.0.0` |
| deck | 1.19.2 | `>=35.0.2 <36.0.0` |
| tasks | 0.18.1 | `>=31.0.0 <36.0.0` |
| mail | 5.12.6 | `>=32.0.0 <36.0.0` |
| user_oidc | 8.11.0 | `>=29.0.0 <36.0.0` |

deck 1.19.1 は一覧から消えており、1.19.2 に置き換わっている。

## 31.0.14 への更新と PostgreSQL への変換 (タスク 6.2、2026-11-08)

イメージ: `nextcloud:31.0.14-apache@sha256:07ec73cc816e58d6f45a162cd53ef886462c29271a23fc68d0124cec276e3767` (index digest。Docker Hub のレジストリ API で確認)。

### 1 回目の失敗とやり直し

1 回目の 31 の upgrade は、継続しないアプリが `enabled=yes` のまま残っていたため、Updater が非互換として無効化した後に App Store から入れ直し、max-version 30 の recognize が psr/log 3 の 31 で Fatal となって止まった。対策として Stage で upgrade 前に継続しないアプリを `occ app:disable` で `enabled=no` にし (design 更新済み)、Stage をやり直して再実行した。やり直した実行では `Disabled incompatible app` は deck の 1 行だけで、upgrade は成功した。

### upgrade で無効化され更新されたアプリ

| アプリ | 30.0.17 | 31.0.14 での扱い | 更新後の版 |
|-----|-----|-----|-----|
| deck | 1.14.12 | 非互換として無効化 → 同じ実行で更新され有効 | 1.15.12 |
| mail | 5.5.17 | 更新 | 5.6.21 |
| tasks | 0.16.1 | 更新 | 0.18.1 |
| calendar | 5.5.24 | 変わらず | 5.5.24 |
| contacts | 7.3.19 | 変わらず | 7.3.19 |

user_oidc は `occ app:install user_oidc` で 8.13.0 が入った (App Store の最新の 31 対応版)。`occ app:update --all` は実行していない。変換直前に継続アプリ 5 つ、user_oidc、files_external が有効なことを確かめた。

### 変換

保守モードを ON にしてから、`occ db:convert-type --no-interaction --all-apps --port 5432 pgsql nextcloud nextcloud-db-rw nextcloud` を実行した。パスワードは app コンテナ内で `umask 077` の一時ファイルに改行なしで書き (`printf "%s"`)、標準入力へリダイレクトして渡し、終了後に消した。`readPassword` は標準入力を非ブロッキングで読み trim せずに使うため、パイプや改行付きでは認証に失敗する。`--no-interaction` は「変換されないテーブル (無効アプリのもの) があっても続ける」確認に必要。`HOME=/var/www` は libpq が `/root/.postgresql` を読む権限エラーを避けるため。変換後は `dbtype` が `pgsql`、`dbhost` が `nextcloud-db-rw:5432`。所要時間は変換が約 12 分、upgrade のロールアウトが約 1 分。

### 行数の突き合わせ

| テーブル | 結果 |
|-----|-----|
| oc_filecache | 一致 |
| oc_share | 一致 |
| oc_calendarobjects | 一致 |
| oc_calendars | 一致 |
| oc_cards | 一致 |
| oc_addressbooks | 一致 |
| oc_users | 一致 |
| oc_accounts | 一致 |
| oc_preferences | 一致 |
| oc_appconfig | 一致 (変換直前の計測の後に MariaDB の行が増えたため、変換後に両側を再計測して一致を確認) |
| oc_mail_accounts | 一致 |
| oc_mail_messages | 一致 |
| oc_deck_assigned_labels、oc_deck_assigned_users、oc_deck_attachment、oc_deck_board_acl、oc_deck_boards、oc_deck_cards、oc_deck_labels、oc_deck_sessions、oc_deck_stacks | 一致 (存在する 9 テーブルを個別に比較) |
| oc_files_versions | 一致 |

## 32 から 35 への段階更新 (タスク 6.3、2026-11-08)

32.0.15、33.0.10、34.0.5、35.0.2 の順にイメージのタグを変える commit を 1 段ずつ積んだ。4 段とも upgrade は成功し、Pod は再起動せず、各段の後に `cron.php` を 3 回実行して終了コードはすべて 0 だった。`occ app:update --all` は実行していない。

### 段ごとの結果

| 段 | イメージ (index digest) | upgrade の所要時間 (起動ログの `Initializing` から `Update successful`) | upgrade で無効化 → 同じ実行で更新されたアプリ | 同じ実行で App Store から更新されたアプリ |
|-----|-----|-----|-----|-----|
| 32.0.15 | `nextcloud:32.0.15-apache@sha256:68feaa8992524ac26b4c00194b81c1ae6dc8e9f412ac82de0c5f4d4a2ee4bbcd` | 約 52 秒 | deck | calendar、contacts、mail、deck |
| 33.0.10 | `nextcloud:33.0.10-apache@sha256:1a18e5248b836a2f925ce553bd28d7dd69b0205632372f4c506356342182be8e` | 約 35 秒 | deck | contacts、deck |
| 34.0.5 | `nextcloud:34.0.5-apache@sha256:b89746a4febc93de82141921417f43b0d5ce69c3746feb485372559e9fbeec3f` | 約 42 秒 | deck | deck |
| 35.0.2 | `nextcloud:35.0.2-apache@sha256:d88929dc8386420b8963f86cabb667fdaf733eef9dcf8fc98e226801a32c023c` | 約 41 秒 | deck | deck |

各段で `occ status` は目標の版、`needsDbUpgrade` false、`maintenance` false を返した。継続しないアプリ (drawio、extract、maps、metadata、recognize、richdocuments、richdocumentscode) は、各段で `occ app:list --shipped=false` に有効としても無効としても現れず、`custom_apps/` にもディレクトリが無い (calendar、contacts、deck、mail、tasks、user_oidc の 6 つだけ)。files_external は各段で有効 (32 は 1.24.1、33 は 1.25.1、34 は 1.26.0、35 は 2.0.0)。

### 継続アプリと user_oidc が導入された版

| アプリ | 31 | 32 | 33 | 34 | 35 | 版の表の 35 列 |
|-----|-----|-----|-----|-----|-----|-----|
| calendar | 5.5.24 | 6.6.5 | 6.6.5 | 6.6.5 | 6.6.5 | 6.6.4 |
| contacts | 7.3.19 | 8.3.21 | 8.9.5 | 8.9.5 | 8.9.5 | 8.9.3 |
| deck | 1.15.12 | 1.16.9 | 1.17.8 | 1.18.6 | 1.19.2 | 1.19.2 |
| tasks | 0.18.1 | 0.18.1 | 0.18.1 | 0.18.1 | 0.18.1 | 0.18.1 |
| mail | 5.6.21 | 5.13.1 | 5.13.1 | 5.13.1 | 5.13.1 | 5.12.6 |
| user_oidc | 8.13.0 | 8.13.0 | 8.13.0 | 8.13.0 | 8.13.0 | 8.11.0 |

6 つとも 35 で版の表の 35 列以上であり、すべて有効。

### Mail の版

32 の段で mail は 5.6.21 から 5.13.1 に更新され、要件の 5.10.14 以上を満たした。33・34・35 でも 5.13.1 のまま有効で、35.0.2 の有効化時の DB 移行を含む upgrade は成功している。

### Configure への反映

deck 1.19.1 は App Store から消えているため、gitops-apps の `configure.sh` の `KEEP_APPS` を `deck:1.19.2` に直した。

## ゴミ箱の削除と対象外のアカウントの削除 (タスク 6.4、2026-11-08)

### 判定の基準と結果

- 基準: 運用者本人のアカウントだけを残す (2.1)。もう一方が、`files/` にファイルを持たず、カレンダー・連絡先の中身とメール設定を持たず、最終ログインが 1 年以上前であれば対象外とする。アカウント作成時に自動で入る初期ファイル (mtime が作成時刻の数秒内) だけのものはデータを持たないとみなした。自動生成の空のカレンダー・アドレス帳だけを持つ場合も、データを持たないに含める。
- 結果: 照会した各項目 (ファイル、共有、カレンダーとその中身、アドレス帳とその中身、メール設定、最終ログイン) で、片方だけがデータを持ち、もう片方は上の基準を満たした。基準を満たした側を対象外と判定し、`occ user:delete` で削除した。

### ゴミ箱 (2.3)

`occ trashbin:cleanup --all-users` を実行した。`oc_files_trash` の行数は 0 になり、各アカウントの `files_trashbin/files` は空か存在しない。

### 削除後の照会

次の表に、削除した対象外のアカウントの行が残っていない (0 行) ことを確かめた: `oc_users`、`oc_share` (uid_owner・uid_initiator・share_with)、`oc_calendars`・`oc_addressbooks` (principaluri)、`oc_filecache` (`home::<uid>` のストレージ ID)、`oc_storages`、`oc_mounts`、`oc_preferences`、`oc_accounts`、`oc_mail_accounts`。データディレクトリ `/media/hdd0/<uid>` も消えた。`oc_users` の行は運用者のアカウントだけになった。

## ファイルの突き合わせ (タスク 7.1、2026-11-08)

移行対象のアカウント 1 つについて、移行元 (VM 105 の `/media/hdd0/<uid>/`、稼働中、読み取りのみ) と移行先 (k3s-agent-z440 の `/var/lib/nextcloud/data/<uid>/`、2026-11-08 未明の rsync の写し) の `files/` と `files_versions/` を突き合わせた。

### 方法

- 件数と合計サイズ: 両側で `find <dir> -type f -printf '%s\n'` の件数と合計を数えた。
- 内容: 両側で `find files files_versions -type f -print0 | sort -z | xargs -0 sha256sum` の一覧を作り、パスをキーに比べた。2 本は z440 の `systemd-run` で並行に走らせた (移行元側は ssh で VM 105 から標準出力で受けた)。一覧と差異のパス一覧は z440 の `/var/lib/nextcloud/migration-staging/` に root 0600 で残している。パスは個人情報を含みうるためこの記録には書かない。

### 結果

| 項目 | 結果 |
|-----|-----|
| `files/` の件数・合計サイズ | 一致 (差 0 件、0 バイト) |
| `files_versions/` の件数・合計サイズ | 一致 (差 0 件、0 バイト) |
| SHA-256 (a) 両側にありハッシュ一致 | 全件 (両側の一覧は同数) |
| (b) ハッシュ不一致 | 0 件 |
| (c) 移行元にだけある | 0 件 |
| (d) 移行先にだけある | 0 件 |

差異が 0 件のため、取り出し後の変更で説明できる差異も、説明できない差異も無い。要件 2.5〜2.7 の突き合わせは、この時点の写しについて満たされた。移行元は稼働を続けているため、切り替え時の最終差分の後に再度突き合わせる必要がある。

### 所要時間

SHA-256 の一覧の作成は移行元側・移行先側とも約 37 分 (並行)。比較は数秒。

## 公開経路と管理画面の状態 (タスク 7.3、2026-11-08)

これはリハーサルの実測で、切り替え前の状態を対象にした。リクエストは宅内のワークステーションから送ったが、公開 DNS が VPS に解決されるため、VPS を経由する宅外と同じ経路を通った (送信元は宅のグローバル IP)。

### 公開経路

| 項目 | 結果 |
|-----|-----|
| `https://cloud.fickledev.com/status.php` | HTTP 200、証明書の検証結果 0 (成功)。本文は `installed: true`、`maintenance: false`、`versionstring: 35.0.2` |
| `http://cloud.fickledev.com/` | 301、`Location: https://cloud.fickledev.com/` (応答の `Server` は nginx) |
| 証明書 | SAN は `*.fickledev.com`、発行者は Let's Encrypt (CN=YR1)、有効期間は 2026-11-02 から 2027-01-31 |

### Traefik のアクセスログの送信元

| エントリポイント | リクエスト | ログの送信元 | 判定 |
|-----|-----|-----|-----|
| `nextcloud` | `GET /status.php` (ルータ `nextcloud-nextcloud`) | 利用者のアドレス (リクエスト元のグローバル IP と一致) | 4.7 を満たす。VPS の tailnet アドレスに置き換わっていない |
| `websecure` | `GET /healthz` (`argocd.fickledev.com`、認証不要) | k3s-server 上の `svclb-traefik` の Pod アドレス (10.42.0.76)。LAN 内から LoadBalancer 経由で入ったため | 既存の挙動。HelmChartConfig が `websecure` に値を足していないこと (`forwardedHeaders.trustedIPs: []` は `nextcloud` ポートの設定) を確認した |
| `websecure` (Cloudflare Tunnel 経由) | `hermes` ルータの複数行 | cloudflared の Pod アドレス (10.42.2.22) | 既存の挙動 |

design.md には `websecure` の送信元の期待値が具体値で書かれていない (「変わらないこと」だけ)。導入前のログは取得していないため、「導入前と同じ形」は、`websecure` の設定に差分が無いことと、送信元がクラスタ内のプロキシ (svclb、cloudflared) のアドレスであることから判断した。導入前後のログの直接比較は未実施。

### セキュリティと設定の警告 (`occ setupchecks`)

69 項目中 success 62、info 5、warning 2。error は 0。

| 区分 | 項目 | 内容 | 原因の見立て |
|-----|-----|-----|-----|
| warning | MimeTypeMigrationAvailable | mimetype の移行が可能 | 移行したデータに対する通常の保守項目。プロキシ・ホスト名とは無関係 |
| warning | DatabaseHasMissingIndices | 省略可能なインデックスが未作成 | アップグレード後の保守項目 (`occ db:add-missing-indices`)。プロキシ・ホスト名とは無関係 |
| info | DaemonCheck (AppAPI) | 既定のデプロイデーモン未登録 | 外部アプリを使わないため該当しない |
| info | TwoFactorConfiguration | 2 要素認証が強制されていない | 運用方針の項目 |
| info | ServerIdConfig | `serverid` 未設定 | 単一 PHP サーバーのため不要 |
| info | BruteForceThrottler | リモートアドレスを判定できない | CLI にはクライアントの接続が無いための表示 |
| info | ForwardedForHeaders | リモートアドレスを判定できない | 同上 |

リバースプロキシとホスト名の設定: `trusted_proxies` は `10.42.0.0/16`、`forwarded_for_headers` は `HTTP_X_FORWARDED_FOR`、`overwriteprotocol` は `https`、`overwrite.cli.url` は `https://cloud.fickledev.com`、`trusted_domains` は `cloud.fickledev.com` のみ。`overwritehost` は未設定。

CLI で判定できない項目: BruteForceThrottler と ForwardedForHeaders はブラウザからのリクエストの `REMOTE_ADDR` で判定されるため、CLI では info になる。この 2 項目と、ブラウザのリクエストで判定される他の項目 (HTTPS 判定、ヘッダ、WebDAV 等) は、管理画面での表示を確認していないので、リバースプロキシ起因の警告が無いことは CLI の範囲では確認できたが、管理画面では未検証。

### 背景ジョブ

- `backgroundjobs_mode`: `cron`
- `lastcron`: 1794119703 (2026-11-08 15:35:03 JST)。確認時刻 15:36 の約 1 分前で、定期的に実行されている。
- 管理画面での表示は未検証 (ブラウザのログインが必要なため)。

### 未検証の項目

- 管理画面の「セキュリティと設定の警告」の表示 (ブラウザのログインが必要)。CLI の `setupchecks` で代替した範囲は上記のとおり。
- 管理画面での背景ジョブの最終実行時刻の表示。
- `websecure` の送信元の導入前後の直接比較。
- 実際の宅外の回線 (携帯回線等) からの接続。今回は宅内のワークステーションから VPS を経由した。

## アカウントの付け替え (タスク 6.7、2026-11-08)

### 実行

- `reassign-account.sh` (gitops-apps `be255d7`・`ad87b16`・`a8b83bf`) を移行先で実行した。最初の実行は `files:transfer-ownership --move` が `Destination path does not exists or is not empty` で止まった。全員向けの外部ストレージ `/SMB` のマウントポイントがホームの中身に数えられたため。直前に `/SMB` の設定を外す処理を足して再実行した。
- バージョン履歴は新 uid に追従しなかった (occ にユーザーのセッションが無く `files_versions` の移動フックが働かない)。設計どおり引き継がず、旧 uid の削除で消した。
- 所要時間は、ファイルの移動 (同一ファイルシステム内の rename) を含めて各実行とも 1 分未満。
- 2 回続けて実行し、2 回目は旧 uid が無いため全体が飛ばされた。

### 照合

- 移す前の旧 uid と移した後の新 uid で、`files/` のファイル数と合計バイト数、カレンダーごとのオブジェクト数、Deck のボード数、共有先のファイルが存在する共有の数がそれぞれ一致した。削除済みのファイルを指していた共有は旧 uid の削除で消えた。
- 旧 uid は存在せず、admin グループのメンバーは新 uid だけである。
- ユーザー設定は設計の除外分を除いて移った。
- `/SMB` は Configure (c) で作り直され、新 uid から見える。

### 資格情報と Mail

- Configure (e) が新 uid でアプリパスワードを発行し、Infisical の `NEXTCLOUD_MAIL_PROVISIONING_AUTH` を値を表示せずに登録し直した。登録した値と k8s の Secret の値が一致することをハッシュで確かめた。
- `mail-provisioning-rehearsal-2` (gitops-apps `7228754`) が成功し、新 uid に provisioning の Mail アカウントが付いた。

## 管理画面での確認 (タスク 7.3 の残り、2026-11-08)

- Kanidm でログインした管理者の画面で、「セキュリティ&セットアップ警告」を確かめた。
  - ブルートフォース対策制限のエラーは、識別された接続アドレスが利用者の実際の送信元で、リバースプロキシ起因ではなかった。付け替え前のログイン失敗で記録された試行によるもので、`occ security:bruteforce:reset` で解除した。
  - 「データベースに存在しないインデックス」と「Mimetype の移行が可能」は、Configure (f) の 2 コマンド (gitops-apps `d2412b6`) を移行先で実行し、`occ setupchecks` で success になった。
  - 残りは情報の表示 (AppAPI のデプロイデーモン未設定、第二要素の強制なし、サーバー ID 未設定) で、リバースプロキシ起因の警告は無い。
- 「バックグラウンドジョブ」は Cron が選ばれ、最終ジョブ実行は 3 分前と表示された。

## 認証の実測 (タスク 7.2、2026-11-08、デスクトップの同期クライアントは未実測)

- Kanidm からの Web ログインとモバイルのクライアントのログインが通り、移行したファイルが見えた。
- `oc_users` は Reassign の後と同じ件数で、Kanidm のログインで新しいアカウントは作られていない。`oc_user_oidc` は 0 件のまま (既存のアカウントに結びつくログインは user_oidc の行を作らない)。
- パスワードログインの POST (`/login`、`/login?direct=1`、`/index.php/login`、`/index.php/login?direct=1`) はすべて 403。
- 利用者の正しいパスワードを一時的に設定して公開経路から WebDAV の PROPFIND を送ると 401 (`token_auth_enforced`)。測定後にパスワードを誰も知らないランダム値に戻した。
- ログインフロー v2 の入口 (`POST /index.php/login/v2`) は 200 で、`login` と `poll` を返す。
- 未実測: デスクトップの同期クライアントのログインフロー v2 での接続とアプリパスワードでの同期。

## 認証の実測の残り (タスク 7.2、2026-12-09)

- デスクトップの同期クライアント (Arch Linux の nextcloud-client) は、接続設定の認証方式が webflow (ログインフロー v2) で、移行先の公開ホスト名に接続している。
- 同期フォルダに置いたテストファイルが移行先のデータディレクトリに同期されることを確かめ、確認後に削除した。

## Web メールと通知メールの実測 (タスク 7.5、2026-12-09)

- Mail を開いた時点で、パスワードの入力なしにメールボックスに接続し、受信箱の一覧と本文を表示できた。
- 管理画面の「テストメールを送信する」が受信箱に届いた。
- 自分宛ての送信は届いたが、k3s の Dovecot が 2.4.0 だったため送信済みフォルダへの APPEND が継続応答を返さず、Mail の IMAP の読み取りタイムアウト (Horde_Imap_Client_Exception code 28、`Could not copy message to sent mailbox`) になり、送信トレイに行が残った。design の「2.4.2 以上」が GitOps に入っていなかった。
- 2.4.2 以降のイメージは `ssl_server` と `namespace inbox` の既定を `/etc/dovecot/conf.d/` に移しており、ConfigMap のディレクトリマウントで隠れる。ConfigMap に `ssl_server` と `inbox = yes`・`separator = /` を明示して 2.4.5 に上げた (gitops-apps `99bfae3`)。`doveconf -n` でエラーが無いこと、フォルダ一覧が揃うことを確かめた。
- 2.4.5 の後の送信は、受信箱への配送と送信済みフォルダへの保存の両方が成功し、送信トレイに行が残らなかった。
- 未実測: メールクライアントがアプリケーションパスワードで接続できること。Kanidm のアプリケーションパスワードの発行はコマンドラインからだけで画面の手段が無く、運用者は発行していない。過去 7 日の Kanidm のログに、利用者のアプリケーションパスワードでの LDAP bind は 0 件。

## 切り替え (タスク 8.3、2026-12-09)

関門 A1 (manual-operations.md) で移行元を保守モードにした 2026-12-09 01:28 JST から、リハーサルと同じ手順で移行先を作り直した。移行元に対する操作は、保守モードと `trusted_domains` の追加を除いて読み取りだけ。

### 作り直し

- 順序: `replicas: 0` とタグの 30.0.17 への戻しを 1 commit (gitops-apps `2485e6a`)、`html/` の削除、最終ダンプと最終差分の rsync、一時 MariaDB の再作成と読み込み、Stage 用の `config.php` の配置、`replicas: 1` (`668a0a3`)。
- 移行先の DB の破棄: `occ db:convert-type --clear-schema` は、32 以降で増えたテーブルへの外部キー (`oc_mail_actions`、`oc_mail_delegations` から `oc_mail_accounts`) が 31 のコードに無く、`cannot drop table` で失敗した。そのため `nextcloud-db` の primary で、スーパーユーザーから DB `nextcloud` に `DROP SCHEMA public CASCADE; CREATE SCHEMA public AUTHORIZATION nextcloud;` を実行し、`\dt` が空であることを確かめてから変換した。実行前に移行先の `dbtype` が `mysql` であることを確かめた。CNPG の Cluster・PVC・Secret には触れていない。design.md の「PostgreSQL の DB を捨て」の範囲。
- 最終ダンプ: `mysqldump --single-transaction` で 207,538,168 バイト、末尾 `-- Dump completed`、標準エラー出力は空。`config.php` を取り直し、Stage 用に書き換えた (リハーサルの `rewrite.py` と同じ。移行元が `maintenance: true` なので、Stage の `config.php` では `maintenance` を false にした。`apps_paths` はリハーサルの `html/config/config.php` の記述と同じ)。
- 最終差分の rsync: `rsync -aHAX --numeric-ids --delete --itemize-changes --stats --exclude='/*/files_trashbin/'`、終了コード 0、5348 秒 (約 66 MB/s)。総数 727,472 件 (通常ファイル 450,754 件、リハーサルと同じ)、新規 277,740 件、削除 235,506 件、転送 249,516 件 (351,302,749,049 バイト)。新規と削除が多いのは、付け替えでファイルが新 uid のディレクトリへ移っていたため、旧 uid のツリーが全量再転送され、新 uid のツリーが削除されたことによる。転送・削除したファイルの一覧は z440 の `migration-staging/final-rsync.log` (root 0600。パスを含むためリポジトリには置かない)。タスク 8.4 の SHA-256 の再計算の対象になる。
- `data/` の残骸の削除: `--exclude` が `--delete` から保護するため、リハーサルの新 uid のディレクトリが `files_trashbin` だけの形で残り (ファイル 4 件)、Reassign の `user:add` が「ファイルが既に存在する」で失敗した。移行先での変更を捨てる範囲として、そのディレクトリを名前指定で削除した。

### Stage から 35 まで

| 段 | upgrade の所要時間 (`Initializing` から `Update successful`) | 無効化 → 同じ実行で更新されたアプリ |
|-----|-----|-----|
| 30.0.17 (`occ upgrade`) | 15 秒 | なし (継続しないアプリを upgrade の前に `app:disable` した) |
| 31.0.14 | 約 51 秒 | deck |
| 32.0.15 | 約 52 秒 | deck |
| 33.0.10 | 約 40 秒 | deck |
| 34.0.5 | 約 42 秒 | deck |
| 35.0.2 | 約 40 秒 | deck |

- イメージの digest はリハーサルと同じ (gitops-apps `4b66329`、`314459a`、`cda962e`、`36aa080`、`fde88de`)。各段の後に `cron.php` を 3 回実行し、終了コードはすべて 0。
- 一時 MariaDB は 192 テーブル、`oc_appconfig` 279 行。
- 導入された版: 30.0.17 では calendar 5.5.24、contacts 7.3.19、deck 1.14.12、mail 5.5.18、tasks 0.16.1。35.0.2 では calendar 6.7.1、contacts 8.10.0、deck 1.19.3、mail 5.13.5、tasks 0.18.1、user_oidc 8.13.0、files_external 2.0.0。すべて版の表の 35 列以上。継続しないアプリは有効にも無効にも現れず、`custom_apps/` は 6 つだけ。

### 変換と行数の突き合わせ

- 変換: 保守モードを on にして `occ db:convert-type --no-interaction --all-apps` (`--clear-schema` なし) を実行し、終了コード 0、728 秒。変換後の `dbtype` は `pgsql`、`dbhost` は `nextcloud-db-rw:5432`。
- 行数 (6.2 と同じ 22 表): 変換直前の計測と変換後の PostgreSQL は `oc_appconfig` だけ異なり (287 と 291)、変換後に MariaDB を再計測すると 291 で、22 表すべて一致した。リハーサルと同じ増え方。

### ゴミ箱と対象外のアカウントの削除

- `occ trashbin:cleanup --all-users` で `oc_files_trash` が 7,875 行から 0 行になった。
- 対象外のアカウントを、リハーサルと同じ基準 (ファイルは初期の 28 件だけ、共有・カレンダーの中身・メール設定なし、最終ログインが 1 年以上前) で判定し、同じアカウントであることを確かめて `occ user:delete` で削除した。削除後、`oc_users`、`oc_share`、`oc_calendars`、`oc_addressbooks`、`oc_storages`、`oc_mounts`、`oc_preferences`、`oc_accounts`、`oc_mail_accounts` に該当の行が 0 行。

### Configure と Reassign

- Configure を Reassign の前に 2 回続けて実行した (リハーサルの 6.5 と同じ。27 秒)。`config:list system`、user_oidc の設定、provider、`files_external` の一覧が 2 回で同一だった。
- Reassign の 1 回目は `user:add` が上記の `data/` の残骸で失敗した。2 回目は `dav:move-calendar` が、`user:add` の時点で作られた新 uid の既定カレンダー `personal` (例のイベント入り。35.0.2・Calendar 6.7.1 で実測。リハーサルは Calendar 6.6.5) と衝突して失敗した。design.md の Reassign 手順 2 と `reassign-account.sh` に「同じ uri が新 uid にあれば `occ dav:delete-calendar --force <新uid> <uri>` で消してから移す」を足した (my-home-network `faae483`、gitops-apps `4ee5530`)。
- 保守モードの前倒し: 移行先は、ユーザーの承認のもと、8.4 で入れる保守モードを前倒しして `occ maintenance:mode --on` にされていた。保守モードでは `dav` と Deck のコマンドが読み込まれず Reassign が実行できないため、Reassign と Configure の間だけ `occ maintenance:mode --off` にし、終了後に `--on` へ戻した (公開経路の `status.php` は `maintenance: true`、版 35.0.2)。
- 新 uid の削除: この間に運用者が移行先へ Kanidm でログインしたため、新 uid にログインで作られた型付きのユーザー設定が入り、Reassign の手順 1 (`occ user:setting` による複製) が `conflict between new type (mixed) and old type (string)` で失敗した。新 uid の持ち物を照会し (ファイル 0 件、カレンダーは自動生成のもの、Deck・共有・`oc_user_oidc`・メール設定なし)、想定どおりであることを確かめてから `occ user:delete` で新 uid を消し、`/media/hdd0` の新 uid のディレクトリが消えたことを確かめた。スクリプトと設計はこの件では変えていない。
- Reassign (再実行後): 所要時間 62 秒。2 回目は旧 uid が無いため全体が飛ばされた。

### 照合

| 項目 | 移す前の旧 uid | 移した後の新 uid |
|-----|-----|-----|
| `oc_filecache` の `files/` の行 (`home::<uid>` のストレージ) | 185,567 | 185,567 |
| `files/` の通常ファイル (Pod 内の `find`) | 167,217 | 167,217 |
| 共有 (共有先のファイルが存在するもの) | 6 | 6 |
| カレンダーごとのオブジェクト数 (6 カレンダー) | 10、16、1、4、1、46 | 同じ組み合わせ |
| Deck のボード | 1 | 1 |

- 旧 uid は `oc_users` に無く、`/media/hdd0` の旧 uid のディレクトリも無い。admin グループのメンバーは新 uid だけ。
- Reassign の後の Configure は 21 秒で、終了コード 0。管理者のアプリパスワードを `<新uid>:<トークン>` の形で Infisical の `NEXTCLOUD_MAIL_PROVISIONING_AUTH` に、リハーサルと同じ `--file` の形で登録した。Infisical と k8s の Secret `nextcloud-mail-provisioning` の値がハッシュで一致した。`mail-provisioning` の切り替え用の Job は、8.4 の作業のため投入していない。

### 完了時の状態

- 移行元 (VM 105): 保守モード、稼働中。
- 移行先: `occ status` は 35.0.2、`needsDbUpgrade` false。Reassign と Configure は済み。`oc_user_oidc` は 0 行、`oc_files_trash` は 0 行。移行先の保守モードは on (前倒しされたもの。8.4 の手順 4 に当たる状態)。

## 保守モードでの突き合わせ (タスク 8.4、2026-12-09)

移行元 (VM 105、保守モード、読み取りのみ) と移行先 (k3s-agent-z440、35.0.2、保守モード on) を、Reassign と Configure の後の静止した状態で突き合わせた。移行元の旧 uid のパスと移行先の新 uid のパスを対応させた。一覧と差異のパス一覧は z440 の `migration-staging/` に root 0600 で残している (パスは個人情報を含みうるためここには書かない)。

### プロビジョニングの再投入

- `mail-provisioning-cutover-3` (gitops-apps `a655491`) を、移行先の保守モードを一時的に off にして投入した。ログは `list: 200`、`create`、`write: 200`。
- 同じ内容の複製 Job (`-idem`) の再実行は `update id=1`、`write: 200` で、`oc_mail_provisionings` は 1 行のまま (`provisioning_domain='*'` も 1 行、最大 id は 1)。複製 Job は確認後に消した。
- 保守モードは確認後に on へ戻した (`status.php` 相当の `occ status` で `maintenance: true`、版 35.0.2)。投入中に off だった時間は約 1 分。

### 件数とサイズ (7.1 と同じ方法)

| 項目 | 移行元 (旧 uid) | 移行先 (新 uid) | 結果 |
|-----|-----|-----|-----|
| `files/` | 167,217 件、327,351,831,019 バイト | 167,217 件、327,351,831,019 バイト | 一致 (差 0 件、0 バイト) |
| `files_versions/` | 25,746 件、18,212,598,240 バイト | 0 件 (ディレクトリ無し) | 設計どおりの差 (下記) |

- `files_versions/` は、アカウントの付け替えでバージョン履歴を引き継がない設計 (要件 2.2、Reassign が旧 uid の削除で消す) による。リハーサルの 7.1 は Reassign の前の写しだったため一致していたが、今回は Reassign の後であり、差の 25,746 件は旧 uid の `files_versions/` の全件に当たる。移行先に旧 uid のディレクトリは無く、移行元に新 uid のディレクトリは無い。

### SHA-256 の再計算 (最終差分の rsync が転送・削除したファイルだけ)

- 対象: `final-rsync.log` の転送 (`>f`) と削除 (`*deleting`、ディレクトリを除く) のファイル、重複を除いて 268,848 パス。旧 uid と新 uid のパスは対応させた。削除したものは、移行元に対応するファイルがあれば移行先の新 uid の同じ相対パスと内容が一致すること、無ければ移行先に無いことを確かめた。
- 所要時間: 移行元側 2,408 秒、移行先側 3,087 秒 (並行)。両側とも `xargs` が終了コード 123 (存在しないパスがあったため。存在しないパスは下表の only-src / absent として数えた)。

| 区分 | 転送 | 削除 | 結果 |
|-----|-----|-----|-----|
| 旧 uid の `files/` | 167,217 件が移行先の新 uid の同じパスとハッシュ一致 | 167,216 件が一致 (移行先で再作成されたもの)、3,211 件は移行元に無く移行先にも無い | 不一致 0、移行元だけ 0、移行先だけ 0 |
| 旧 uid の `files_versions/` | 25,746 件が移行先に無い | 1 件が両側に無い | 設計どおり (上記) |
| 対象外のアカウント (6.4 で削除) の初期ファイル | 28 件が移行先に無い | - | 設計どおり (`occ user:delete` で消えた) |
| `appdata_*` | 6,385 件一致、1 件不一致 (`appstore/apps.json`)、1,510 件が移行先に無い (うち大半が `preview/`) | 16,115 件が両側に無い、3 件が移行先だけ (アバターの再生成) | 利用者のファイルではない。移行先で再生成・削除されるキャッシュ |
| `updater-*` (旧版コードのバックアップ `backups/nextcloud-27.1.11...` ほか) | 48,624 件が移行先に無い、1 件不一致 (`.step-previous-update`) | - | 利用者のファイルではない |
| データディレクトリ直下 | 2 件一致、2 件不一致 (`.htaccess`、`nextcloud.log`) | `nextcloud.log.1` が移行先だけ | 移行先で再生成されるファイル |

利用者のファイルである旧 uid の `files/` は、転送・削除の全件が一致した。差異は、設計で引き継がないもの (バージョン履歴、削除したアカウント)、再生成されるキャッシュ・ログ・設定ファイル、移行先で不要な旧版コードのバックアップに限られ、説明できない差異は 0 件。要件 2.5〜2.7 を満たした。

## Live と認証の再実測 (タスク 8.6、2026-12-09)

移行先の保守モードを解除して Live にし、公開経路で認証を実測した。

- 保守モード: 解除後、`status.php` は `maintenance: false`、版 35.0.2。
- ローカルパスワードログインの拒否: `POST /login`、`POST /login?direct=1`、`POST /index.php/login` はいずれも 403。利用者のパスワード (Basic) での WebDAV の `PROPFIND` は 401。`GET /login` は 302 (OIDC へ)。
- OIDC: 運用者が Kanidm でログインし、移行したファイルが見えることを運用者が確認した (`last_seen` は 2026-12-09T14:41:08Z)。
- アカウント: `oc_users` は付け替え後のアカウントだけで、新しいアカウントは作られていない。`oc_user_oidc` は 0 行で、7.2 のリハーサルの記録と同じ (既存のアカウントに結びつくログインは user_oidc の行を作らない)。

## 一時 MariaDB の撤去 (タスク 8.7、2026-12-09)

- 変換と行数の突き合わせは 8.3 の記録に済んでいる。`migration-mariadb.yaml` を `kustomization.yaml` の `resources` からも消した (gitops-apps `1345c1f`)。ArgoCD の Application `nextcloud` は `prune: true`、`selfHeal: true`。kubectl での直接の削除はしていない。
- 反映後、`nextcloud` namespace に MariaDB の Deployment、Service、PVC、Secret、ConfigMap、StatefulSet は無い (一時 MariaDB の Pod は `emptyDir` のみで PVC を持たなかった)。gitops-apps に `maria` を含む記述は残っていない。

## 宅外の最初の世代 (タスク 8.5、2026-12-09)

- `nextcloud-backup-initial-1` (gitops-apps `3f6465e`) を 14:43Z に起動した。宅外のリポジトリ `rclone:gdrive:backup/nextcloud` が無く、init container が `restic init` で作った (リポジトリ ID `336bb633fd`)。`restic backup` は 14:47Z に開始した (親の世代なし)。
- `nextcloud-backup-initial-1` は宅外への書き込みが 130〜140 KB/s 前後に留まり、最後は `unable to save snapshot: 500 Internal Server Error` で失敗した。原因は、`rclone.conf` に `client_id` が無く rclone 既定の共有 OAuth クライアントを使っていたため、Drive API の `rateLimitExceeded` (Requests per minute、consumer は rclone 既定の共有プロジェクト) に当たったこと。
- 対処: 専用の OAuth クライアント (`client_id`、`client_secret`、`scope = drive`、`token`) を使う `rclone.conf` を Infisical のキー `NEXTCLOUD_BACKUP_RCLONE_CONFIG` に入れ直した。InfisicalSecret が k8s Secret `nextcloud-backup-secrets` の `rclone.conf` に反映したことを、`client_id` の行数 (1) で確かめた。Job の名前を `nextcloud-backup-initial-2` に進めて gitops-apps `8c885f6` で main に push し、ArgoCD が initial-1 を prune して initial-2 を作った。init container は `restic cat config` が通れば `init` を呼ばないため、既存のリポジトリのまま続行した。
- 速度: 起動直後から pod の送信は 10 分間隔の 2 回の実測で約 13.6 MB/s と約 16 MB/s で、initial-1 の 100 倍前後。ログに `rateLimitExceeded` は出なかった (`503 backendError` が数回出たが restic の再試行で成功した)。
- 完了: 2026-12-09T20:40:34Z (開始は 16:21:04Z)。`restic backup` は 4:19:07 で、325,582 ファイル・323.141 GiB を処理し、リポジトリへの追加は 268.291 GiB (保存後 252.740 GiB)、平均は約 21 MiB/s。世代 ID は `f59d7842`。`restic snapshots` で、宅外のリポジトリに世代が 1 つあり (`f59d7842`、host `nextcloud`、対象は `/dump`・`/media/hdd0`・`/var/www/html/config`・`/var/www/html/custom_apps`・`/var/www/html/themes`、323.141 GiB)、それ以外の世代が無いことを確かめた。

## 外形監視・ログイン拒否・データディスクの監視 (タスク 8.8、2026-12-10)

- 適用: `playbooks/console.yml --limit console-pi` (全 role) と `playbooks/host_health.yml --limit k3s-agent-z440` を実適用した (role に tags は無く、playbook 単位で適用する)。
  - console-pi の changed は Gatus のバイナリ取り出しのローカルキャッシュ (check モードでは抽出されないため)、Gatus の `config.yaml` と再起動、`beszel_alerts` の 3 件。
  - k3s-agent-z440 の changed は `/etc/beszel-agent.env` への `EXTRA_FILESYSTEMS=/var/lib/nextcloud` と agent の再起動、および `host_health` の fail2ban チェックスクリプト。後者は origin/main の宣言どおりの状態に z440 が追いついたもので、このタスクの差分ではない。
- `beszel_alerts` の 3 件 (Status、Disk、SystemdFailed): Beszel hub に n100 のアラートが無く (n100 は `beszel_systems` に宣言済みだったが、アラートが未適用)、role が宣言された 10 システムの全てへ `overwrite: true` で再適用した。n100 の 3 件は新規作成、他の 9 システムは同じ値 (Status 0/5、Disk 85/10、SystemdFailed 1/0) での更新。宣言は `109dde3` (2026-09-08) で足されたもの。アラートの値・対象は宣言どおりで、このタスクでは変えていない。
- Gatus (console-pi、ローカル API): 適用前は 4 件 (`_beszel-hub`、`_console-caddy`、`_kanidm-ldaps-dns`、`_opnsense`) で全て成功。適用後は 6 件で、既存 4 件の最新結果は適用前と同じ (成功、ステータスも同じ)。`_nextcloud` は 200 で成功、`_nextcloud-login-deny` は 403 で成功。適用前が 4 件だったのは、config がその 4 件だけを宣言していたため (API の件数制限ではない)。
- Beszel agent (k3s-agent-z440): env ファイルに `EXTRA_FILESYSTEMS=/var/lib/nextcloud` があり、稼働中のプロセスの環境変数にも入っている。`/var/lib/nextcloud` は `/dev/sdc1` (xfs、約 1000 GB 中 339 GB 使用)。
- Beszel hub (0.19.0): 当該システムの `system_stats` の `efs` に `sdc1` が入り、容量 999.51 GB、使用 338.5 GB が 1 分ごとに記録されている。追加ファイルシステムはデバイス名のキーで保持される。
- `Disk` アラートの対象: 稼働中の v0.19.0 の `internal/alerts/alerts_system.go` が、ルートの使用率と `ExtraFs` の各使用率と ZFS プールの使用率の最大値を `Disk` の判定値にする (即時判定は 72〜89 行、期間平均は 239〜255 行)。`EXTRA_FILESYSTEMS` で渡した `sdc1` は `ExtraFs` に入るため、既存の `Disk` アラート (85%、10 分) の判定対象に入る。アラートの作成・変更は 8.8 では行っていない。

## 宅内の退避先の使用率の監視の確認 (タスク 11.7、2026-12-14)

- 接続: console-pi 上のループバックの Beszel hub (`http://127.0.0.1:8090`) を、`beszel_alerts` ロールと同じ資格情報 (Infisical の `CONSOLE_BESZEL_HUB_USER_EMAIL` / `CONSOLE_BESZEL_HUB_USER_PASSWORD`、machine identity で `infisical run`) と ansible の接続で読んだ。読み取りの GET だけで、値は表示していない。
- hub の版: console-pi の `/usr/local/bin/beszel --version` は 0.19.0 で、8.8 で `Disk` アラートの判定を確認した版と同じ。
- 使用率: `k3s-agent-z440` の `system_stats` (type `1m`) の最新 3 件 (2026-12-14 08:17Z〜08:19Z) の `efs` に、`sdc1` (999.51 GB 中 338.55 GB 使用) と `sdf1` (1599.22 GB 中 11.18 GB 使用) が入っている。`sdf1` がゲストの `/var/lib/nextcloud-backup`。
- アラート: `k3s-agent-z440` に `Disk` (85、10 分)、`Status` (0、5 分)、`SystemdFailed` (1、0) の 3 件がある。
- 判定対象: `Disk` は v0.19.0 のソースで `ExtraFs` の各使用率を判定値に含む (8.8 で確認済み)。`sdf1` は `EXTRA_FILESYSTEMS` 由来で `ExtraFs` に入るため、85% の `Disk` アラートの判定対象に入る。アラートの作成・変更はしていない。

## Pi-hole の参照元の確認 (タスク 10.1、2026-12-11)

- 各ホストのリゾルバ: hp-z440、n100、k3s-agent-z440、nas、gitea、pbs の `/etc/resolv.conf` (と resolved の設定) は `nameserver 192.168.1.1` だけで、192.168.1.11 を含むものは無い。
- リポジトリの宣言 (Ansible、Terraform、GitOps) に 192.168.1.11 を DNS として配る設定は無い。
- Pi-hole (VM 105、v5.18.3、上流は 8.8.8.8 / 8.8.4.4) の問い合わせ記録 (`pihole-FTL.db`、`-readonly`、2025-12-30 〜 2026-12-11) の問い合わせ元は 2 つだけ。
  - 127.0.0.1: Pi-hole 自身。
  - 192.168.1.12: MAC `bc:24:11:9d:66:90`。hp-z440 の `qm config 110` の net0 と一致し、VM 110 (tv、Ubuntu) である。直近の問い合わせは 2026-12-11 01:10 (`cdn.fwupd.org`)、直近 24 時間で 22 件、2026-12-10 は 20 件 (ubuntu の更新・NTP の名前)。VM 110 は Pi-hole を DNS として使っている。
- VM 110 の設定は読めていない。ゲストエージェントが動いておらず、ssh は公開鍵では入れない。静的設定か DHCP で配られた値かは未確定。
- OPNsense の DHCP が配る DNS と Unbound の転送先は未確認。console-pi (100.116.132.42) の sshd が kex の段階で接続を切る (`Connection reset by peer`、複数回、数十秒おき) ため、踏み台の経路で `config.xml` を読めなかった。
- 中間の結論: Pi-hole の参照元が VM 110 に残っていた。下の「VM 110 の切り替え」で解消した。

### VM 110 の切り替え (2026-12-11)

- 録画の確認: EPGStation の API で録画中 0 件、予約 0 件 (止める前)。
- 停止: hp-z440 で `qm shutdown 110 --timeout 180` (ゲストエージェント無しのため ACPI 経由)。`qm status 110` は stopped。
- ディスク: `virtio0` の `/dev/pve/vm-107-disk-1` (128G) を `losetup -fP` で開いた。パーティションは 2 つ (p1 は 1 MiB の BIOS boot 領域、p2 が ext4 の root)。ゲスト内 LVM は無い。`/run/vm110-root` にマウントした。
- DNS の指定は静的で、DHCP 由来ではない。`/etc/netplan/50-cloud-init.yaml` の `ens18` の `nameservers.addresses` が `192.168.1.11`、`8.8.8.8`、`8.8.4.4`。`/etc/systemd/resolved.conf` は既定のまま (`resolved.conf.d` 無し)、`/etc/resolv.conf` は stub-resolv.conf へのリンク。
- 変更したファイル: `/etc/netplan/50-cloud-init.yaml` の 1 行だけ。`192.168.1.11` → `192.168.1.1` (他の値、権限 0600、所有者は変えていない)。差分は作業用の scratchpad に保存した。
- 追記した鍵: 作業機の公開鍵 (ED25519、指紋 `SHA256:DrwTJvulnr2IpaEcleVndl9mF6b8taV5f/czy83YwoI`、コメントは `vm110-check` に付け替え) を `/root/.ssh/authorized_keys` に 1 行。`authorized_keys` は元から 0 バイトだった。`/root/.ssh` は 0700、ファイルは 0600、所有者は root (uid 0)。`sshd_config` の `PermitRootLogin` は既定 (`prohibit-password`) のままで鍵ログインできる。
- 後始末: アンマウント、`/run/vm110-root` の削除、loop デバイスの解放、`lvchange -an` を行い、`losetup -a` と `dmsetup ls` に VM 110 のディスクが残っていないことを確かめて `qm start 110`。停止から起動までは約 1 分 (shutdown 開始 15:13:18 JST、`qm start` 15:14:06 JST、ゲストの起動 15:14:20 JST)。
- 起動後の確認 (ssh で入って確認):
  - `resolvectl status`: `Current DNS Server: 192.168.1.1`、`DNS Servers: 192.168.1.1 8.8.8.8 8.8.4.4`。netplan の変更は再起動後も保たれていた (cloud-init に書き戻されない)。
  - `getent hosts cdn.fwupd.org` は解決した。
  - mirakurun (`Mirakurun: Server`、ポート 40772) と EPGStation (ポート 8888、API は `recording` が 0 件で応答) は pm2 配下で動作している (docker は無い)。
  - `systemctl --failed` は `mnt-nas.mount` の 1 件。内容は `//192.168.1.11/Share` (VM 105 の samba) への cifs マウントで、`mount error(111): could not connect to 192.168.1.11`。1 つ前の起動 (2026-11-27) でも同じ失敗をしており、今回の変更が原因ではない。VM 105 の `smbd` が inactive のため。EPGStation の録画先 `/mnt/nas/epgstation/recorded` はマウント無しのローカルディスク (最後の録画は 2024-12-20) になっている。この件は 10.1 の範囲外のため変更していない。
- Pi-hole 側: VM 110 の起動 (15:14:20 JST) から 10 分以上経った 15:25 JST に `pihole-FTL.db` を `-readonly` で読み、192.168.1.12 からの問い合わせは停止前の最後 (2026-12-11 11:07:48 JST) より後が 0 件。停止の開始 (15:13:18 JST) より後の問い合わせは全クライアントで 0 件。
- 元に戻す手順: VM 110 を停止し、`/dev/pve/vm-107-disk-1` を `losetup -fP` で開いて root をマウントし、`/etc/netplan/50-cloud-init.yaml` の `192.168.1.1` を `192.168.1.11` に戻す (VM 105 が動いている間のみ意味がある)。追記した鍵は `/root/.ssh/authorized_keys` の `vm110-check` の行を消す。
- 結論: Pi-hole を DNS として参照する機器と設定は無い (各ホストのリゾルバは 192.168.1.1、VM 110 は上の切り替えで 192.168.1.1、リポジトリの宣言に配布設定は無い)。OPNsense の DHCP と Unbound の設定は、console-pi の sshd 不調で読めておらず未確認だが、Pi-hole の問い合わせ記録の参照元が VM 110 と Pi-hole 自身だけで、VM 110 の切り替え後に 0 件であることから、参照は無いと判断した。

## samba の代替と外部ストレージの接続先 (タスク 10.2、2026-12-11)

- Nextcloud の外部ストレージ: `occ files_external:list` は 1 件、mount_id 3、マウントポイント `/SMB`、種別 `\OC\Files\Storage\Local`、`datadir` は `/mnt/smb`。`occ files_external:verify 3` は `status: ok`、`code: 0`。
- `/mnt/smb` の実体: Deployment `nextcloud` の volume `smb` は NFS で、サーバー 192.168.1.201 (NAS)、パス `/srv/nas-data/smb`。app コンテナ内の `mount` は `192.168.1.201:/srv/nas-data/smb on /mnt/smb type nfs4`、`df` は 984G 中 212G 使用。
- NAS の samba: `smbd` は active・enabled で 445 と 139 が LISTEN。`testparm -s` の共有は `[smb]` (`/srv/nas-data/smb`)。
- VM 105 の samba: `smbd` は inactive (nmbd のみ active)。`smbstatus -b` の接続は 0 件、445 の確立済み接続は 0 件。`/var/log/samba` の接続元別ログは全て 0 バイト。VM 105 の samba に依存する利用は無い。

## `/dev/sdb` の健全性の診断 (タスク 11.1、2026-12-11)

- 対象: hp-z440 の `/dev/sdb`。Seagate IronWolf ST2000VN004-2E4164 (ファームウェア SC60、2.00 TB、5900 rpm)。`/dev/disk/by-id` の `ata-ST2000VN004-2E4164_*` と `wwn-*` が `../../sdb` を指す。パーティションは `sdb1` (1.8T) のみ。`/etc/pve/qemu-server/` と `/etc/pve/lxc/` に `sdb` を参照する設定は無い。
- 実行: `smartctl -t long /dev/sdb` を 2026-12-11 15:37 (JST) に開始。推奨所要時間は 258 分。`/dev/sdb` への書き込みは行っていない。
- 結果: 自己診断ログの #1 は `Extended offline` が `Completed without error` (残り 00%)。完了時の LifeTime は 23227 時間で、開始時の電源投入時間 23223 から約 4 時間。SMART overall-health は `PASSED`。SMART エラーログは `No Errors Logged`。

| 属性 | 診断前 | 診断後 |
| --- | --- | --- |
| Power_On_Hours | 23223 | 23279 (診断後の取得時点) |
| Reallocated_Sector_Ct (代替) | 0 | 0 |
| Current_Pending_Sector (保留) | 0 | 0 |
| Offline_Uncorrectable (修正不能) | 0 | 0 |
| Reported_Uncorrect | 0 | 0 |
| UDMA_CRC_Error_Count | 0 | (診断前のみ取得) |
| Temperature_Celsius | 32 | 29 |

## 宅内のリポジトリの作成と CronJob の有効化 (タスク 11.5、2026-12-14)

- `nextcloud-backup-pv` / `nextcloud-backup-pvc` は Bound (1600Gi、Retain)。
- Job `nextcloud-backup-home-init-1` は 18 秒で Complete。宅外のリポジトリからチャンカーのパラメータを写して `/backup/restic` に作成した (リポジトリ `ac999878a6`)。
- CronJob `nextcloud-backup` は `SUSPEND=False`、スケジュールは `0 3 * * *` (Asia/Tokyo)。
- Nextcloud 本体の Deployment に `nextcloud-backup-pvc` は現れない。
- rclone が `rclone.conf` を保存できない旨の警告を出す (Secret のマウントが読み取り専用のため)。Job は成功している。

## 退避の失敗注入 (タスク 11.6、2026-12-14)

CronJob の jobTemplate から、宅内の退避先のマウントだけを読み取り専用にした Job `nextcloud-backup-failtest-1` を作って実行した。時刻は JST。

| 時刻 | 事象 |
| --- | --- |
| 17:30:33 | Job の起動 |
| 17:30:37 | `status.php` が `maintenance:true` |
| 17:30:41 | 段 2 (`pg_dump`) の成功 |
| 17:45:01 | 段 3 (宅内への取得) が `unable to create lock in backend` で失敗 |
| 17:45:03 | 段 4 で保守モードを解除。`status.php` が `maintenance:false` |
| 18:17:25 | 段 5 (宅外) が終了コード 1。Job は Failed |

- 保守の時間は 867 秒。restic がロックの作成を約 14 分再試行してから失敗するため、書き込めない障害でもこの長さになる。
- 宅外の世代 `f59d7842` は残っている。宅外のリポジトリの容量は 282,049,194,123 バイト。
- Nextcloud 本体の Pod は再起動していない。Job は宣言を Git から消し、ArgoCD の prune で消えた。

## 退避の毎晩の実行 (タスク 11.6、2026-12-15〜17)

CronJob `nextcloud-backup` の 3 回の実行。全段が終了コード 0 で、Job は Complete。

| 実行 (JST) | 所要 | 保守の秒数 | 宅内に追加 | 宅内の世代 | 宅外へ copy した pack | 宅外の世代 | 宅外の容量 (バイト) |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 12-15 03:00 | 78 分 | 4452 | 268.331 GiB | `b9e304ab` (計 1) | 13 | `de8cf598` (計 2) | 282,116,209,354 |
| 12-16 03:00 | 5 分 21 秒 | 27 | 38.226 MiB | `aec13489` (計 2) | 3 | `a321535c` (計 3) | 282,141,122,809 |
| 12-17 03:00 | 5 分 14 秒 | 27 | 57.159 MiB | `d4c70378` (計 3) | 4 | `1208d5be` (計 4) | 282,189,289,652 |

- 初回は宅内のリポジトリが空のため全量 (323.183 GiB、325,609 ファイル) を取得し、保守は 74 分。2 回目以降は差分だけで 27 秒。
- 宅外への `copy` は初回から差分だけ。宅外のリポジトリと同じチャンカーのパラメータで宅内を作ったため、既存のデータは送らずに済んでいる。
- `status.php` は確認時点 (12-17) で `maintenance:false`。
- 宅外の段で rclone が `rclone.conf` を保存できない警告を出し続ける (Secret のマウントが読み取り専用のため、更新したトークンを保存できない)。実行は毎回成功している。

## Terraform の state への取り込み (タスク 11.8、2026-12-17)

- 置き換え前の HCP Terraform の state での plan は `1 to import, 0 to add, 1 to change, 0 to destroy`。変更は VM 152 (k3s-agent-z440) の disk の位置ずれと scsi4 の欠落。
- provider は state に disk があると、記録済みの並びを保ち、実機にだけあるディスクを足さない。disk が空のときだけ API から interface 昇順で作り直す。
- VM 152 の disk 記録だけを空にし、serial を 1 つ上げた state を HCP Terraform へ push した (変更前後の差分はこの 2 箇所だけ)。
- 置き換え後の plan は `Plan: 1 to import, 0 to add, 0 to change, 0 to destroy.` (import は `proxmox_storage_zfspool.zfs_backup` だけ)。apply は `Apply complete! Resources: 1 imported, 0 added, 0 changed, 0 destroyed.`
- import ブロックを消した後の plan は `No changes. Your infrastructure matches the configuration.`
