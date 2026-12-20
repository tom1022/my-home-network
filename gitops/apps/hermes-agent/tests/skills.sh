#!/usr/bin/env bash
# コーディング環境操作能力の供給機構 (14.1-14.3, 19.1-19.6) の検証。
# 「後から付けられ、外せば他機能が残る」ことをレンダリング結果から確かめる。
set -uo pipefail

tests_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$tests_dir/../../.." && pwd)"

fail=0
check() { # check <説明> <期待値> <実際値>
  if [ "$2" != "$3" ]; then
    echo "$1: 期待 '$2' 実際 '$3'"
    fail=1
  fi
}
q() { yq -s -r "$1" "$RENDERED"; }

sts='.[] | select(.kind=="StatefulSet")'
pod="$sts | .spec.template.spec"
ctr="$pod | .containers[0]"

# スキルはディレクトリを 1 つ置くだけで増える。期待値をリポジトリ側から数えることで、
# 後続タスクがスキルを足してもこのテストを書き換えずに済む。
shopt -s nullglob
skill_dirs=("$repo_root"/apps/hermes-agent/skills/*/SKILL.md)
skill_count="${#skill_dirs[@]}"
check "スキルが 1 つ以上ある (19.2)" "true" "$([ "$skill_count" -ge 1 ] && echo true || echo false)"

# --- 19.1/19.3 スキルの供給 ---
check "スキル 1 つにつき ConfigMap 1 つ (19.1)" "$skill_count" \
  "$(q '[.[] | select(.kind=="ConfigMap") | select(.data["SKILL.md"] != null)] | length')"

for path in "${skill_dirs[@]}"; do
  name="$(basename "$(dirname "$path")")"
  # 上流はスキルの同一性をディレクトリ名で決め、external_dirs も
  # <dir>/<category>/<skill>/SKILL.md として走査する。
  mount="/opt/skills/devplatform/$name"
  check "$name を read-only でマウント (19.3)" "true" \
    "$(q "$ctr | .volumeMounts[] | select(.mountPath==\"$mount\") | .readOnly == true")"
done

check "external_dirs にマウント先の親を宣言 (19.1)" "true" \
  "$(q '[.[] | select(.kind=="ConfigMap") | .data["config.yaml"] | select(. != null)] | join("") | contains("/opt/skills")')"

# --- 14.1/14.2 権限の範囲 ---
check "ServiceAccount を専用に持つ (14.1)" "1" \
  "$(q '[.[] | select(.kind=="ServiceAccount")] | length')"
check "Pod は専用 SA で動く (14.3)" "true" \
  "$(q "$pod | .serviceAccountName != null")"
# クラスタ全体の権限を一切与えない (14.2)。
check "ClusterRole を作らない (14.2)" "0" \
  "$(q '[.[] | select(.kind=="ClusterRole" or .kind=="ClusterRoleBinding")] | length')"
check "Role は 1 つ (14.1)" "1" "$(q '[.[] | select(.kind=="Role")] | length')"
check "Role はワークスペース専用 namespace に束縛 (14.1)" "devplatform-workspaces" \
  "$(q '.[] | select(.kind=="Role") | .metadata.namespace')"
check "RoleBinding も同じ namespace (14.1)" "devplatform-workspaces" \
  "$(q '.[] | select(.kind=="RoleBinding") | .metadata.namespace')"
# セッションへの到達は kubectl exec で行う。これが無いと 6.9/19.7 の経路が成立しない。
check "pods/exec の create を持つ (6.9)" "true" \
  "$(q '.[] | select(.kind=="Role") | [.rules[] | select(.resources | index("pods/exec")) | .verbs[]] | index("create") != null')"
# 権限を広げすぎない歯止め。ワークスペース以外の資源を触る動詞は持たせない。
check "Role に secrets を含めない (14.2)" "true" \
  "$(q '.[] | select(.kind=="Role") | [.rules[].resources[]] | index("secrets") == null')"

# --- kubectl の配布 (18.7) ---
# 上流イメージに kubectl は無い。到達手段が動く形で配られていること。
check "kubectl を配る初期化コンテナがある (18.7)" "true" \
  "$(q "$pod | (.initContainers // []) | any(.name == \"kubectl-install\")")"
check "kubectl の置き場を本体へマウント (18.7)" "true" \
  "$(q "$ctr | [.volumeMounts[].mountPath] | index(\"/opt/kubectl\") != null")"
check "kubectl の絶対パスを env で渡す (18.7)" "true" \
  "$(q "$ctr | [.env[].name] | index(\"KUBECTL\") != null")"

# --- 19.4 取り外し ---
disabled="$(mktemp)"
trap 'rm -f "$disabled"' EXIT
if ! helm template hermes-agent "$repo_root/apps/hermes-agent" \
  --set codingSkills.enabled=false >"$disabled" 2>&1; then
  echo "codingSkills.enabled=false のレンダリングが失敗した (19.4)"
  sed 's/^/  /' "$disabled"
  exit 1
fi
d() { yq -s -r "$1" "$disabled"; }

check "外すとスキル ConfigMap が消える (19.4)" "0" \
  "$(d '[.[] | select(.kind=="ConfigMap") | select(.data["SKILL.md"] != null)] | length')"
check "外すと RBAC が消える (19.4)" "0" \
  "$(d '[.[] | select(.kind=="Role" or .kind=="RoleBinding" or .kind=="ServiceAccount")] | length')"
check "外すと kubectl の配布も消える (19.4)" "false" \
  "$(d "$pod | (.initContainers // []) | any(.name == \"kubectl-install\")")"
# 外した状態で kube の資格情報を一切持たない (14.3)。
check "外すと SA トークンを持たない (14.3)" "false" \
  "$(d "$pod | .automountServiceAccountToken")"
# 取り外しても常駐とチャット応答は動き続ける (19.4)。
check "外しても StatefulSet は残る (19.4)" "1" \
  "$(d '[.[] | select(.kind=="StatefulSet")] | length')"
check "外してもチャット連携は残る (19.4)" "true" \
  "$(d "$ctr | [.env[].name] | index(\"SLACK_BOT_TOKEN\") != null")"
check "外しても推論バックエンドは残る (19.4)" "true" \
  "$(d "$ctr | [.env[].name] | index(\"ANTHROPIC_API_KEY\") != null")"

exit "$fail"
