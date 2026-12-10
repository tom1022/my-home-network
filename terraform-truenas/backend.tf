terraform {
  cloud {
    organization = "fickledev"

    workspaces {
      # 既存の my-home-network / kanidm-identity ワークスペースとは意図的に分離。
      # 理由は README.md の「state の分離」を参照。
      name = "truenas"
    }
  }
}
