terraform {
  required_version = ">= 1.11"

  required_providers {
    truenas = {
      source = "truenas/truenas"
      # 完全一致で固定 (意図しないマイナー更新を自動適用しない)。
      version = "1.9.3"
    }
  }
}
