# Requirements Document

## Project Description (Input)
Keycloak を k3s に構築し、spec `unified-identity-directory` の Samba AD を LDAP federation で参照させて、Web サービスの OIDC と Passkey を担わせる。範囲は次のとおり。

- Keycloak(k3s)の構築と、Samba AD への LDAP federation
- OIDC と Passkey
- Web の連携先の移し替え(Kanidm の OIDC クライアントと Cloudflare Access の識別提供元)
- Home Assistant の OIDC 化
- Proxmox VE の OIDC realm
- Proxmox VE のシステム用アカウント
- ArgoCD のローカル `admin` の無効化
- ArgoCD と Cloudflare Access のグループによる認可の撤去
- Kanidm の撤去(最後に行う)
- 全経路でのパスワードの一元性の確認(最後に行う)

前提: `unified-identity-directory` の Samba AD が稼働していること。Kanidm の撤去は、`unified-identity-directory` の NAS の移行とメール認証の切り替えの完了後に行う。

旧条文の参照先: origin/main の commit e7b40f7 時点の `unified-identity-directory` の requirements.md 要件 4・6・7・9 と design.md。

## Requirements
<!-- Will be generated in /kiro-spec-requirements phase -->
