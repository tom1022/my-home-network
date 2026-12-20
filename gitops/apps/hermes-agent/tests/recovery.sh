#!/usr/bin/env bash
# 再起動をまたいだ復元と、永続データが読めないときの縮退 (18.10-18.13) の検証。
# 会話履歴が実は揮発していた、という壊れ方は起動しても症状が出ないため、
# 状態の置き場が PVC の上から動いていないことをここで固定する。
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
probe="$pod | .initContainers[] | select(.name==\"data-integrity\")"

# --- 18.11 再起動時の復元 ---
# 復元の実体は「同じ PVC を同じ場所へ戻すこと」だけで、上流はそこに置かれた state.db を
# 開き直して会話履歴とセッション同一性を復元する。したがって守るべき不変条件は、
# HERMES_HOME が PVC のマウント先と一致していること。ここがずれると起動も動作もするのに
# 履歴だけが毎回消えるため、テストでなければ気づけない。
home="$(q "$ctr | .env[] | select(.name==\"HERMES_HOME\") | .value")"
data_mount="$(q "$ctr | .volumeMounts[] | select(.name==\"data\") | .mountPath")"
check "HERMES_HOME が永続ボリュームの上にある (18.11)" "$home" "$data_mount"

check "state の置き場は PVC (18.6/18.11)" "hermes-agent-data" \
  "$(q "$pod | .volumes[] | select(.name==\"data\") | .persistentVolumeClaim.claimName")"
# volumeClaimTemplates だと PVC 名が <claim>-<sts>-0 になり、削除保護の注釈を chart が
# 付けられなくなる。独立 PVC のままであることを固定する。
check "volumeClaimTemplates を使わない (18.6)" "null" \
  "$(q "$sts | .spec.volumeClaimTemplates")"

# 上流は明示的な gateway stop を受けたときだけ停止状態を記録し、それ以外の終了は
# running のまま残して次回起動で自動復帰する。停止を記録させる操作を混ぜないこと自体が
# 18.11 の実装なので、混入を検出する。
check "停止状態を記録する操作を含めない (18.11)" "false" \
  "$(q "$pod | [(.initContainers // [])[], .containers[]] | any((((.command // []) + (.args // [])) | join(\" \")) | test(\"gateway\\\\s+stop\"))")"

# --- 18.12 永続データが読めないときは受付を始めない ---
check "整合性を確かめる初期化コンテナがある (18.12)" "true" \
  "$(q "$pod | (.initContainers // []) | any(.name == \"data-integrity\")")"
check "永続ボリュームをマウントして確かめる (18.12)" "$data_mount" \
  "$(q "$probe | .volumeMounts[] | select(.name==\"data\") | .mountPath")"
# 上流イメージの python3 は、上流が WAL リセットの不具合を避けるために差し替えた
# SQLite へリンクしている。別イメージの sqlite3 CLI では判定に使う実装がずれるため、
# 本体と同じイメージで確かめていることを固定する。
check "本体と同じイメージで確かめる (18.12)" "$(q "$ctr | .image")" "$(q "$probe | .image")"
# /opt/data へ書く config-sync より前に置く。壊れた・書けないボリュームへ書き込んでから
# 気づくのでは、確認の意味が無い。
check "ボリュームへ書く初期化コンテナより前に走る (18.12)" "true" \
  "$(q "$pod | ([.initContainers[].name] | index(\"data-integrity\")) < ([.initContainers[].name] | index(\"config-sync\"))")"

# 確認スクリプトそのものを取り出して実際に走らせる。存在を grep で確かめるだけだと、
# 何も検査しないスクリプトでもテストが通ってしまう。
script="$(q "$probe | .args[0]")"
if [ -z "$script" ] || [ "$script" = "null" ]; then
  echo "確認スクリプトを取り出せない (18.12)"
  fail=1
else
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT

  # 初回起動は state.db がまだ無い。これを異常にすると永久に起動できない。
  mkdir -p "$work/first"
  HERMES_HOME="$work/first" python3 -c "$script" >/dev/null 2>&1
  check "初回起動 (state.db 不在) を異常にしない (18.12)" "0" "$?"

  # 正常な state.db は通す。
  mkdir -p "$work/ok"
  python3 -c "
import sqlite3, sys
db = sqlite3.connect(sys.argv[1] + '/state.db')
db.execute('CREATE TABLE sessions(id TEXT)')
db.execute(\"INSERT INTO sessions VALUES ('s1')\")
db.commit(); db.close()" "$work/ok"
  HERMES_HOME="$work/ok" python3 -c "$script" >/dev/null 2>&1
  check "健全な state.db を通す (18.12)" "0" "$?"

  # WAL が残っているのは SIGKILL 後の正常な姿で、次回オープン時に回復される。
  # これを異常扱いすると強制終了のたびに起動できなくなる (design.md S-5)。
  mkdir -p "$work/wal"
  python3 -c "
import sqlite3, sys
db = sqlite3.connect(sys.argv[1] + '/state.db')
db.execute('PRAGMA journal_mode=WAL')
db.execute('CREATE TABLE sessions(id TEXT)')
db.execute(\"INSERT INTO sessions VALUES ('s1')\")
db.commit()
db.close()" "$work/wal"
  : >"$work/wal/state.db-wal"
  HERMES_HOME="$work/wal" python3 -c "$script" >/dev/null 2>&1
  check "WAL の残骸を異常にしない (18.12)" "0" "$?"

  # 読み取り不能な state.db は止める。これが止まらないなら確認が働いていない。
  mkdir -p "$work/broken"
  head -c 8192 /dev/urandom >"$work/broken/state.db"
  HERMES_HOME="$work/broken" python3 -c "$script" >/dev/null 2>&1
  check "開けない state.db で止まる (18.12)" "1" "$?"

  # 開けはするが中身が壊れている場合。ヘッダだけ見て通す実装ではここを取りこぼす。
  # 上のケースは open の時点で例外になるため、quick_check の結果を見ているかは
  # このケースでしか判定できない。
  mkdir -p "$work/corrupt"
  python3 -c "
import os, sqlite3, sys
p = sys.argv[1] + '/state.db'
db = sqlite3.connect(p)
db.execute('CREATE TABLE sessions(id TEXT, body TEXT)')
db.execute('CREATE INDEX idx_sessions_id ON sessions(id)')
db.executemany('INSERT INTO sessions VALUES (?,?)', [(str(i), 'x' * 200) for i in range(400)])
db.commit(); db.close()
with open(p, 'r+b') as f:
    f.seek(4096 * 3)
    f.write(bytes(400))" "$work/corrupt"
  HERMES_HOME="$work/corrupt" python3 -c "$script" >/dev/null 2>&1
  check "中身が壊れた state.db で止まる (18.12)" "1" "$?"

  # 書けないボリュームも受付を始めてはならない。root では権限が効かないので飛ばす。
  if [ "$(id -u)" -ne 0 ]; then
    mkdir -p "$work/ro"
    chmod 500 "$work/ro"
    HERMES_HOME="$work/ro" python3 -c "$script" >/dev/null 2>&1
    check "書けないボリュームで止まる (18.12)" "1" "$?"
    chmod 700 "$work/ro"
  fi
fi

# --- 18.13 中断された依頼の検知 ---
skill="$repo_root/apps/hermes-agent/skills/devplatform-recovery/SKILL.md"
check "復旧手順のスキルがある (18.13)" "true" "$([ -f "$skill" ] && echo true || echo false)"
check "復旧スキルが ConfigMap になる (18.13)" "1" \
  "$(q '[.[] | select(.kind=="ConfigMap") | select(.metadata.name=="hermes-agent-skill-devplatform-recovery")] | length')"
# 18.10: スキルはディレクトリを 1 つ置くだけで増える。このスキルがテンプレートを一切
# 触らずに載っていること自体が、後から別用途のスキルを足せることの証明になる。
check "復旧スキルを read-only でマウント (18.10/19.3)" "true" \
  "$(q "$ctr | .volumeMounts[] | select(.mountPath==\"/opt/skills/devplatform/devplatform-recovery\") | .readOnly == true")"

if [ -f "$skill" ]; then
  # 中断の判定は TaskRequest の phase から行う。独自の状態ストアを作らない前提が
  # 崩れていないかを、参照している phase 名で確かめる。
  for phase in Running Verifying; do
    check "中断の判定に $phase を使う (18.13)" "true" \
      "$(grep -q "$phase" "$skill" && echo true || echo false)"
  done
  check "TaskRequest を情報源にする (18.13)" "true" \
    "$(grep -qi "taskrequest" "$skill" && echo true || echo false)"
fi

exit "$fail"
