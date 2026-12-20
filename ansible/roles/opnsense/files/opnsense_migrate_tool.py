#!/usr/bin/env python3
"""P2 (legacy 規則の移行) の作業機側の処理。標準ライブラリだけで動く。

  rows CSV                   データ行の数を表示する
  describe CSV               説明が空・重複の行があれば表示して失敗する。行数を表示する
  sequence CSV OUT MAXSEQ    sequence を MAXSEQ の後ろへ、元の順のまま振り直して OUT に書く
  pfcompare BEFORE AFTER TBEFORE TAFTER  pfctl の出力を正規化して比べる (無名テーブルは中身へ置き換える)
"""
import csv
import difflib
import re
import sys

# 26.7.11 のエクスポートは ; 区切り
DELIM = ";"
# pf が規則ごとに振る識別子。移行で必ず変わる
VOLATILE = re.compile(r'\s*(label "[^"]*"|rlabel "[^"]*"|ridentifier \d+)')
AUTO = re.compile(r"<(__automatic_[0-9a-f]+_\d+)>")
ON = re.compile(r"\bon (! )?(\S+)")


def read(path):
    with open(path, newline="", encoding="utf-8") as f:
        rows = list(csv.reader(f, delimiter=DELIM))
    if len(rows) < 2:
        sys.exit(f"{path}: データ行が無い")
    return rows[0], rows[1:]


def tables(path):
    """無名テーブル名 -> 並べ替えた要素。名前の行の後ろにタブ始まりの要素が続く。"""
    out, cur = {}, None
    with open(path, encoding="utf-8") as f:
        for line in f:
            if line.startswith("\t"):
                out[cur].append(line.strip())
            elif line.strip():
                cur = line.strip()
                out[cur] = []
    return {k: ",".join(sorted(v)) for k, v in out.items()}


def normalize(path, tbl):
    """インタフェースごとの順序付きの並び。on の無い行 (floating) は '' の並び。"""
    groups = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = AUTO.sub(lambda m: f"<{tbl.get(m.group(1), m.group(1))}>", line)
            line = " ".join(VOLATILE.sub("", line).split())
            if not line:
                continue
            m = ON.search(line)
            groups.setdefault(m.group(0) if m else "", []).append(line)
    return groups


def main(argv):
    cmd = argv[1]
    if cmd == "rows":
        print(len(read(argv[2])[1]))
    elif cmd == "describe":
        head, rows = read(argv[2])
        d = [r[head.index("description")] for r in rows]
        bad = [i + 2 for i, x in enumerate(d) if not x.strip()]
        dup = sorted({x for x in d if x.strip() and d.count(x) > 1})
        if bad or dup:
            sys.exit(f"{argv[2]}: 説明が空の行 {bad}、重複する説明 {dup}")
        print(len(rows))
    elif cmd == "sequence":
        head, rows = read(argv[2])
        i = head.index("sequence")
        # 同じ sequence の行は CSV の並びを保つ (sorted は安定)
        order = sorted(range(len(rows)), key=lambda n: int(rows[n][i] or 0))
        for rank, n in enumerate(order, 1):
            rows[n][i] = str(int(argv[4]) + rank)
        with open(argv[3], "w", newline="", encoding="utf-8") as f:
            csv.writer(f, delimiter=DELIM, lineterminator="\n").writerows([head] + rows)
        print(len(rows))
    elif cmd == "pfcompare":
        a, b = normalize(argv[2], tables(argv[4])), normalize(argv[3], tables(argv[5]))
        if a == b:
            print(f"一致 ({sum(map(len, a.values()))} 行、{len(a)} 区分)")
            return
        for k in sorted(set(a) | set(b)):
            if a.get(k) != b.get(k):
                print(f"[{k or 'floating'}]")
                print("\n".join(difflib.unified_diff(a.get(k, []), b.get(k, []), "before", "after", lineterm="", n=1)))
        sys.exit(1)
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv)
