#!/usr/bin/env bash
# 依頼の振り分け・進捗集約・セッションへの到達 (6.1-6.11, 3.5-3.8, 19.7) の検証。
# スキルは配備物なので、要件が課す禁止事項と実値がレンダリング結果に残っているかを見る。
# 文言そのものではなく、外部契約 (エンドポイント名・phase 名・閾値) の一致を確かめる。
set -uo pipefail

fail=0
check() { # check <説明> <期待値> <実際値>
  if [ "$2" != "$3" ]; then
    echo "$1: 期待 '$2' 実際 '$3'"
    fail=1
  fi
}

skill_md() { # skill_md <スキル名>
  yq -s -r \
    ".[] | select(.kind==\"ConfigMap\") | select(.metadata.name==\"hermes-agent-skill-$1\") | .data[\"SKILL.md\"] // empty" \
    "$RENDERED"
}

frontmatter() { # 標準入力の SKILL.md から先頭の YAML frontmatter だけを取り出す
  awk 'NR==1 && $0=="---" {inside=1; next} inside && $0=="---" {exit} inside {print}'
}

has() { # has <スキル本文のファイル> <探す文字列>
  if grep -qF -- "$2" "$1"; then echo true; else echo false; fi
}

ctr='.[] | select(.kind=="StatefulSet") | .spec.template.spec.containers[0]'

for skill in devplatform-dispatch devplatform-progress devplatform-session; do
  body="$(mktemp)"
  skill_md "$skill" >"$body"

  check "$skill の ConfigMap がある" "true" \
    "$([ -s "$body" ] && echo true || echo false)"
  check "$skill を read-only でマウント" "true" \
    "$(yq -s -r "$ctr | .volumeMounts[] | select(.mountPath==\"/opt/skills/devplatform/$skill\") | .readOnly == true" "$RENDERED")"

  # 上流はスキルを frontmatter で識別する。壊れていると索引に載らず黙って無効になる。
  fm="$(mktemp)"
  frontmatter <"$body" >"$fm"
  check "$skill の frontmatter が妥当な YAML" "true" \
    "$(yq -r '.name != null' "$fm" 2>/dev/null || echo invalid)"
  check "$skill の name がディレクトリ名と一致" "$skill" \
    "$(yq -r '.name // empty' "$fm" 2>/dev/null)"
  check "$skill に description がある" "true" \
    "$(yq -r '(.description // "") | length > 0' "$fm" 2>/dev/null || echo invalid)"
  rm -f "$fm"

  eval "body_$(echo "$skill" | tr '-' '_')=$body"
done

dispatch="$body_devplatform_dispatch"
progress="$body_devplatform_progress"
session="$body_devplatform_session"
trap 'rm -f "$dispatch" "$progress" "$session"' EXIT

# --- 9.5 振り分け (6.1-6.5) ---
# 判別結果の 2 値は design.md の WorkKind 契約。別名を使うと後段と噛み合わない。
check "判別結果が SpecDriven (6.2)" "true" "$(has "$dispatch" "SpecDriven")"
check "判別結果が DirectFix (6.2)" "true" "$(has "$dispatch" "DirectFix")"
check "払い出しは Workspace CR (6.3)" "true" "$(has "$dispatch" "kind: Workspace")"
check "Ready を待つ (6.4)" "true" "$(has "$dispatch" "Ready")"
check "セッションへ送出する経路 (6.4)" "true" "$(has "$dispatch" "/input")"
# 分解しないことは要件そのもの (6.5)。書き落とすと Hermes がタスク分解を始める。
check "依頼を分解しない禁止 (6.5)" "true" "$(has "$dispatch" "分解しない")"

# --- 9.6 進捗集約と停滞検知 (6.6-6.8, 6.10, 6.11) ---
check "進捗の情報源にセッション出力 (6.6)" "true" "$(has "$progress" "/output")"
check "進捗の情報源に仕様成果物 (6.6)" "true" "$(has "$progress" ".kiro/specs/")"
# 構造化された実行記録からターン完了を判定する (6.7)。
check "ターン完了は /turn から (6.7)" "true" "$(has "$progress" "/turn")"
check "画面表示の走査を禁止 (6.7)" "true" "$(has "$progress" "画面表示")"
# D-4 の実値。ここが設計と食い違うと停滞判定が別物になる。
check "ターン停滞の閾値 15 分 (6.8)" "true" "$(has "$progress" "15 分")"
check "依頼停滞の閾値 2 時間 (6.11)" "true" "$(has "$progress" "2 時間")"
for phase in Pending Running Verifying HumanIntervention Completed Failed; do
  check "依頼状態が TaskRequest の $phase に写る (6.10)" "true" "$(has "$progress" "$phase")"
done
check "状態の置き場は TaskRequest (6.10)" "true" "$(has "$progress" "TaskRequest")"

# --- 9.7 セッションへの到達と排他 (3.5-3.8, 6.9, 19.7) ---
check "送出前に接続状態を確認 (3.5)" "true" "$(has "$session" "/clients")"
# Supervisor が返す機構的な拒否。文字列が違うと待機へ入れない。
check "WritableClientPresent を扱う (3.6)" "true" "$(has "$session" "WritableClientPresent")"
check "409 を待機として扱う (3.7)" "true" "$(has "$session" "409")"
check "引き継ぎを HumanIntervention として記録 (3.8)" "true" "$(has "$session" "HumanIntervention")"
# 切断後に送出を再開する側の記録 (3.6)。戻し先を書き落とすと HumanIntervention のまま残る。
check "切断後に Running へ戻す (3.6)" "true" "$(has "$session" "Running")"
# 到達は自身のコンテナ外での実行に限る (6.9/19.7)。
check "到達は kubectl exec 経由 (6.9)" "true" "$(has "$session" "exec")"
check "自コンテナでの Claude Code 実行を禁止 (19.7)" "true" "$(has "$session" "コンテナの中で実行しない")"

exit "$fail"
