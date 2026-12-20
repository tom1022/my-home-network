# Gitea の旧履歴の保管先と復元手順

自宅 Gitea にあった 2 リポジトリの全履歴は、GitHub の private リポジトリに `git push --mirror` で保管している。
履歴には秘密情報が含まれるため、どちらのリポジトリも公開しない。

| Gitea 上のリポジトリ | 保管先 |
|---|---|
| `giteaadmin/gitops-apps` | `https://github.com/tom1022/gitops-apps-archive`(private) |
| `giteaadmin/network` | `https://github.com/tom1022/network-archive`(private) |

GitHub は `refs/pull/*` への push を受け付けないため、Gitea の `refs/pull/*` は `refs/gitea-pull/*` に名前を変えて保管している。
ブランチの ref は名前を変えずに保管している。保管先に tag は無い(Gitea 側に tag が無かったため)。

## 退避時の ref 一覧

Gitea から取得した時点の全 ref。照合ではこの一覧を `refs-src.txt` として使う。

`giteaadmin/gitops-apps`:

```text
44acbd19b1acebb93bee15e015a65731508785bf refs/heads/main
666ac3446e5caedd1e63538243dc683cb2acf413 refs/heads/feat/autonomous-parallel-dev-platform
e48006e4e0c71b6a97206189533825181eb0a54f refs/pull/1/head
```

`giteaadmin/network`:

```text
a80db853677a104bbdc388fd86b9917d4054f7b6 refs/heads/main
```

## 照合

保管先から取った全 ref を、退避時に記録した ref 一覧(`<hash> <refname>` の形式)と突き合わせる。

```bash
git clone --mirror https://github.com/tom1022/gitops-apps-archive.git dst.git
git -C dst.git for-each-ref --format='%(objectname) %(refname)' \
  | sed 's#refs/gitea-pull/#refs/pull/#' | LC_ALL=C sort > refs-dst.txt
LC_ALL=C sort refs-src.txt | diff - refs-dst.txt   # 差分が無ければ一致
```

## 復元

```bash
git clone --mirror https://github.com/tom1022/gitops-apps-archive.git gitops-apps.git
# 必要なら pull の ref を元の名前に戻す
git -C gitops-apps.git for-each-ref --format='%(refname)' refs/gitea-pull/ | while read r; do
  git -C gitops-apps.git update-ref "refs/pull/${r#refs/gitea-pull/}" "$r"
  git -C gitops-apps.git update-ref -d "$r"
done
# 作業用の clone が必要なときは、mirror から通常の clone を作る
git clone gitops-apps.git gitops-apps
```

`network-archive` も同じ手順で復元する(`refs/gitea-pull/*` は無い)。
