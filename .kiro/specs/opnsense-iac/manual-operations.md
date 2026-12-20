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
| 2 | 作業機に、この段の直前 (2026-12-09 23:40 から 2026-12-10 00:00) に取ったファイルは無い。上の 1 件のみ |
| 3 | 作業機に、この段の直前 (00:00 から 00:11) に取ったファイルは無い。上の 1 件のみ |
| 4 | 作業機に、この段の直前 (00:25 から 00:43) に取ったファイルは無い。上の 1 件のみ |

OPNsense 内の `/conf/backup/` は各段で自動的に世代が増えるが、OPNsense の外ではない。
