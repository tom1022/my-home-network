#!/usr/bin/env bash
# 常駐構成 (18.1-18.4, 18.6, 18.7, 18.14, 18.16, 18.17)、推論バックエンド (6.12, 18.5,
# 18.15)、チャット連携とアクセス制御 (12.1, 12.2, 12.8, 14.10, 14.11, 18.8, 18.9) の検証。
set -uo pipefail

fail=0
check() { # check <説明> <期待値> <実際値>
  if [ "$2" != "$3" ]; then
    echo "$1: 期待 '$2' 実際 '$3'"
    fail=1
  fi
}
# yq は kislyuk/yq (jq ラッパー)。複数ドキュメントは -s で配列に束ねてから絞る。
q() { yq -s -r "$1" "$RENDERED"; }

sts='.[] | select(.kind=="StatefulSet")'
ctr="$sts | .spec.template.spec.containers[0]"

# --- 9.1 常駐 ---
check "StatefulSet が 1 つだけレンダリングされる" "1" "$(q "[$sts] | length")"
check "単一インスタンス (18.2)" "1" "$(q "$sts | .spec.replicas")"
# 同一 ordinal を停止してから起動し直すため、新旧 Pod が同時に /opt/data を掴まない (18.3)。
check "更新は RollingUpdate (18.3)" "RollingUpdate" "$(q "$sts | .spec.updateStrategy.type")"
check "猶予時間が設定される (18.4)" "true" "$(q "$sts | .spec.template.spec.terminationGracePeriodSeconds != null")"

check "永続データは単一 PVC (18.6)" "1" "$(q '[.[] | select(.kind=="PersistentVolumeClaim")] | length')"
check "PVC は削除保護される (17.5 と同様)" "Prune=false,Delete=false" \
  "$(q '.[] | select(.kind=="PersistentVolumeClaim") | .metadata.annotations["argocd.argoproj.io/sync-options"]')"
check "PVC を /opt/data へマウント (18.6)" "/opt/data" \
  "$(q "$ctr | .volumeMounts[] | select(.name==\"data\") | .mountPath")"
check "data ボリュームは PVC 由来" "true" \
  "$(q "$sts | .spec.template.spec.volumes[] | select(.name==\"data\") | .persistentVolumeClaim != null")"
# volumeClaimTemplates だと Pod 削除では消えないが chart 外の命名になり、削除保護の
# アノテーションを付ける先が無くなる。
check "PVC は volumeClaimTemplates ではない" "true" "$(q "$sts | .spec.volumeClaimTemplates == null")"

check "CPU requests (18.14)" "true" "$(q "$ctr | .resources.requests.cpu != null")"
check "メモリ requests (18.14)" "true" "$(q "$ctr | .resources.requests.memory != null")"
check "メモリ limits (18.14)" "true" "$(q "$ctr | .resources.limits.memory != null")"

# 可変タグ (latest / main) は毎日動くため不変参照にならない (18.16)。
image="$(q "$ctr | .image")"
case "$image" in
  *:latest|*:main|*:latest@*|*:main@*) echo "イメージが可変タグ (18.16): $image"; fail=1 ;;
  *:*) ;;
  *) echo "イメージにタグが無い (18.16): $image"; fail=1 ;;
esac

check "書き込み可能な状態は PVC のみ (UID 10000 で動く)" "10000" "$(q "$sts | .spec.template.spec.securityContext.runAsUser")"
check "fsGroup で PVC の所有権を合わせる" "10000" "$(q "$sts | .spec.template.spec.securityContext.fsGroup")"
# s6-overlay が /run と /var/run へ書くため、root を読み取り専用にすると起動しない。
check "readOnlyRootFilesystem を設定しない" "true" "$(q "$ctr | .securityContext.readOnlyRootFilesystem == null")"
check "配置ノードを明示 (15.8)" "true" "$(q "$sts | .spec.template.spec.nodeSelector != null")"

# --- 9.3 受信ポートを開けない ---
# 受信経路はダッシュボード有効時の 9119 / Service / Ingress だけ (18.9)。
check "コンテナポートはダッシュボードの 9119 だけ (18.9)" "dashboard:9119" \
  "$(q "$ctr | [.ports[] | \"\(.name):\(.containerPort)\"] | join(\",\")")"
check "Service は 1 つで 9119 を dashboard へ向ける" "9119:dashboard" \
  "$(q '[.[] | select(.kind=="Service")] | if length==1 then .[0].spec.ports[0] | "\(.port):\(.targetPort)" else "n/a" end')"
ing='.[] | select(.kind=="Ingress")'
check "Ingress は 1 つ" "1" "$(q "[$ing] | length")"
check "Ingress の host" "hermes.fickledev.com" "$(q "$ing | .spec.rules[0].host")"
check "Ingress の tls" "hermes.fickledev.com:tls-fickledev-com" \
  "$(q "$ing | .spec.tls[0] | \"\(.hosts[0]):\(.secretName)\"")"
check "Ingress に forward-auth-chain" "argocd-forward-auth-chain@kubernetescrd" \
  "$(q "$ing | .metadata.annotations[\"traefik.ingress.kubernetes.io/router.middlewares\"]")"
check "IngressRoute は作らない" "0" "$(q '[.[] | select(.kind=="IngressRoute")] | length')"

# --- 9.2 推論バックエンド ---
env_names="$(q "$ctr | [.env[].name] | join(\" \")")"
for v in ANTHROPIC_API_KEY HERMES_HOME; do
  case " $env_names " in
    *" $v "*) ;;
    *) echo "$v が env に無い (6.12/18.5)"; fail=1 ;;
  esac
done
# 鍵はマニフェストに書かず Secret 参照で渡す (14.4)。
check "API キーは Secret 参照 (14.4)" "true" \
  "$(q "$ctr | .env[] | select(.name==\"ANTHROPIC_API_KEY\") | .valueFrom.secretKeyRef.key == \"inference-api-key\"")"
check "API キーの値をマニフェストに書かない (14.4)" "true" \
  "$(q "$ctr | .env[] | select(.name==\"ANTHROPIC_API_KEY\") | .value == null")"
check "OPENAI_* は出さない" "false" \
  "$(q "$ctr | [.env[].name] | any(startswith(\"OPENAI_\"))")"
check "推論バックエンドを config.yaml で宣言 (18.5)" "true" \
  "$(q '[.[] | select(.kind=="ConfigMap") | .data["config.yaml"] | select(. != null)] | length > 0')"
# 18.15: 疎通しない状態で gateway を起動させない。
check "起動前にバックエンド疎通を確認 (18.15)" "true" \
  "$(q "$sts | (.spec.template.spec.initContainers // []) | any(.name == \"inference-probe\")")"

# --- 9.3 チャット連携とアクセス制御 ---
for v in SLACK_BOT_TOKEN SLACK_APP_TOKEN; do
  case " $env_names " in
    *" $v "*) ;;
    *) echo "$v が env に無い (18.8)"; fail=1 ;;
  esac
done
check "Bot トークンは Secret 参照 (14.4)" "true" \
  "$(q "$ctr | .env[] | select(.name==\"SLACK_BOT_TOKEN\") | .valueFrom.secretKeyRef != null")"
# 許可リスト未設定なら上流が全件拒否する。opt-in 変数を出した時点でその既定が壊れる (14.11)。
for v in GATEWAY_ALLOW_ALL_USERS SLACK_ALLOW_ALL_USERS DISCORD_ALLOW_ALL_USERS; do
  case " $env_names " in
    *" $v "*) echo "$v を出してはならない (14.11)"; fail=1 ;;
  esac
done
# API server は既定で無効 (14.10)。ダッシュボードは Basic 認証を使わず OIDC で守る。
case " $env_names " in
  *" API_SERVER_ENABLED "*) echo "API_SERVER_ENABLED が既定で出力されている (14.10)"; fail=1 ;;
esac
for v in HERMES_DASHBOARD HERMES_DASHBOARD_OIDC_ISSUER HERMES_DASHBOARD_OIDC_CLIENT_ID HERMES_DASHBOARD_PUBLIC_URL; do
  case " $env_names " in
    *" $v "*) ;;
    *) echo "$v が出力されていない (14.10)"; fail=1 ;;
  esac
done
for v in HERMES_DASHBOARD_BASIC_AUTH_USERNAME HERMES_DASHBOARD_BASIC_AUTH_PASSWORD; do
  case " $env_names " in
    *" $v "*) echo "$v を出してはならない (OIDC のみ)"; fail=1 ;;
  esac
done

# --- 秘匿情報の同期定義 (14.4/14.5) ---
check "Infisical 同期を宣言" "true" \
  "$(q '[.[] | select(.kind=="InfisicalStaticSecret")] | length > 0')"

exit "$fail"
