#!/usr/bin/env bash
# gitops-apps 検証: 全 Kustomize/Helm 定義のレンダリングと、ApplicationSet が
# apps/* から自動生成する Application 名と、独立した Application マニフェストとの
# 名前重複を検出する。
#
# Gitea Actions は本インスタンスで無効 (app.ini に [actions] 節が無く、runner も
# 未登録) なため CI では実行できない。pre-commit hook 経由でコミット毎にローカル
# 実行することで自動化する (.pre-commit-config.yaml 参照)。
set -uo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root" || exit 1

fail=0

echo "== kustomize build =="
for d in apps/*/; do
  [ -f "${d}kustomization.yaml" ] || continue
  name="$(basename "$d")"
  if ! out="$(kubectl kustomize "$d" 2>&1)"; then
    echo "FAIL kustomize: $name"
    echo "$out" | sed 's/^/  /'
    fail=1
  elif [ -z "$out" ]; then
    echo "FAIL kustomize: $name (empty output)"
    fail=1
  else
    echo "OK   kustomize: $name"
  fi
done

echo "== helm dependency build + template (Chart.lock に基づき依存を毎回取得) =="
for d in apps/*/; do
  [ -f "${d}Chart.yaml" ] || continue
  name="$(basename "$d")"
  # Chart.lock が git 追跡対象でない場合、ローカルに残った生成物は「依存を
  # 取得していないクローン」の状態と食い違う (home-assistant は依存元がプレーン
  # HTTP のため意図的に Chart.lock を追跡除外している。ローカルに残った lock が
  # あると repository 未登録エラーで誤って落ちるため、クローン相当まで戻す)。
  if ! git -C "$repo_root" ls-files --error-unmatch "${d}Chart.lock" >/dev/null 2>&1; then
    rm -f "${d}Chart.lock"
  fi
  if ! out="$(helm dependency build "$d" 2>&1)"; then
    echo "FAIL helm dependency build: $name"
    echo "$out" | sed 's/^/  /'
    fail=1
    continue
  fi
  if ! out="$(helm template "$name" "$d" 2>&1 1>/dev/null)"; then
    echo "FAIL helm template: $name"
    echo "$out" | sed 's/^/  /'
    fail=1
  else
    echo "OK   helm: $name"
  fi
done

echo "== Application 名の重複検出 (ApplicationSet 生成分 vs 独立 Application 定義) =="
appset_names="$(for d in apps/*/; do basename "$d"; done | sort -u)"
standalone_files="$(grep -rlP '^kind: Application\r?$' --include='*.yaml' . 2>/dev/null | grep -v '^\./apps/')"
if [ -n "$standalone_files" ]; then
  standalone_names="$(echo "$standalone_files" | xargs -r -I{} yq -r '.metadata.name' {} | sort -u)"
  dupes="$(comm -12 <(echo "$appset_names") <(echo "$standalone_names"))"
  if [ -n "$dupes" ]; then
    echo "FAIL: ApplicationSet (apps/*) と独立 Application 定義で名前が重複:"
    echo "$dupes" | sed 's/^/  /'
    fail=1
  fi
fi

echo
if [ "$fail" -ne 0 ]; then
  echo "検証失敗"
  exit 1
fi
echo "検証成功"
