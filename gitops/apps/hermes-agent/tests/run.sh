#!/usr/bin/env bash
# apps/hermes-agent/tests/*.sh を順に実行する。CI が稼働しないリモートのため、
# scripts/validate-manifests.sh (レンダリングが通るか) より一段細かい
# 「レンダリング結果が要件どおりか」の検証をここに置く。
set -uo pipefail

tests_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$tests_dir/../../.." && pwd)"
cd "$repo_root" || exit 1

# 各アサーションが同じ出力を読むよう、レンダリングは 1 回だけ行う。
rendered="$(mktemp)"
trap 'rm -f "$rendered"' EXIT
if ! helm template hermes-agent apps/hermes-agent >"$rendered" 2>"$rendered.err"; then
  echo "FAIL helm template:"
  sed 's/^/  /' "$rendered.err"
  rm -f "$rendered.err"
  exit 1
fi
rm -f "$rendered.err"

fail=0
for t in "$tests_dir"/*.sh; do
  [ "$t" = "$tests_dir/run.sh" ] && continue
  name="$(basename "$t" .sh)"
  if out="$(RENDERED="$rendered" bash "$t" 2>&1)"; then
    echo "OK   $name"
  else
    echo "FAIL $name"
    echo "$out" | sed 's/^/  /'
    fail=1
  fi
done

echo
if [ "$fail" -ne 0 ]; then
  echo "検証失敗"
  exit 1
fi
echo "検証成功"
