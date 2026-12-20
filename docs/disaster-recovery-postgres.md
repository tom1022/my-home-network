# PostgreSQL 災害復旧手順書 (Disaster Recovery)

本文書は、CNPG (CloudNativePG) と Garage (S3互換ストレージ) を使用したバックアップ構成における、データの復旧手順を記述します。

## 1. バックアップの概要
- **方式**: WALアーカイブ (継続的増分) + 物理バックアップ (12時間周期)
- **保存先**: Garage S3 (`s3://cnpg-backups/`)
- **保持期間**: 3日間 (Retention Policy: 3d)
- **復旧可能範囲**: バックアップが存在する過去3日以内の任意の時点 (PITR)

## 2. 復旧が必要なケース
- 誤操作によるデータベース/テーブルの削除
- PVC の消失（ノード故障やマニフェスト再作成によるデータ全ロス）
- アプリケーションによるデータの破損

---

## 3. 復旧手順 (PITR: Point-In-Time Recovery)

既存のクラスターを削除して作り直すか、新しい名前で復元クラスターを作成します。

### ステップ 1: 復元用マニフェストの作成
以下のテンプレートを使用して、新しい `Cluster` リソースを定義します。

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: postgres-cluster-restore
  namespace: postgres
spec:
  instances: 1
  storage:
    size: 20Gi
    storageClass: local-path

  # 復元元（S3）の指定
  bootstrap:
    recovery:
      source: postgres-cluster
      # 復元したい時点を指定（日本時間の場合はオフセットに注意）
      # targetTime: "2026-04-08 10:00:00.000000+00" 

  # 以前のクラスターと同じ外部リポジトリ設定
  externalClusters:
    - name: postgres-cluster
      barmanObjectStore:
        destinationPath: s3://cnpg-backups/main/
        endpointURL: http://garage.garage.svc.cluster.local:3900
        s3Credentials:
          accessKeyId:
            name: cnpg-garage-backup
            key: ACCESS_KEY_ID
          secretAccessKey:
            name: cnpg-garage-backup
            key: ACCESS_SECRET_KEY
```

### ステップ 2: 適用
マニフェストを適用します。CNPG オペレーターが S3 からデータをダウンロードし、指定された時点まで WAL を再生して自動的に復旧します。

```bash
kubectl apply -f restore-manifest.yaml
```

### ステップ 3: 動作確認
ポッドが起動し、`Cluster in healthy state` になるのを待ちます。

```bash
kubectl get cluster -n postgres postgres-cluster-restore
```

---

## 4. バックアップ状況の確認コマンド

現在のバックアップが正常に取得されているかを確認するコマンドです。

### 全体的なステータス確認
```bash
kubectl cnpg status postgres-cluster -n postgres
```

### バックアップ一覧の確認
```bash
kubectl get backup -n postgres
```

### S3(Garage) 内のカタログ確認
```bash
# 稼働中のポッドから確認する場合
kubectl exec -it -n postgres postgres-cluster-1 -- barman-cloud-backup-list \
  --endpoint-url http://garage.garage.svc.cluster.local:3900 \
  s3://cnpg-backups/main/ postgres-cluster
```

## 5. 注意事項
- **Secret**: `cnpg-garage-backup` シークレット（Infisical 起点で同期）がクラスターに存在している必要があります。
- **名前の重複**: 同じ名前のクラスターが既に存在する場合は、まず既存のものを削除するか、`metadata.name` を変更して復元してください。
- **データ不整合**: 復旧後は当該データベースを利用するアプリケーションを再起動し、新しい DB インスタンスに接続し直すようにしてください。
