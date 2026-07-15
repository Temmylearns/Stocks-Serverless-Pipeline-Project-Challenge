terraform {
  backend "s3" {
    bucket       = "tfstate-stock-movers-099623381517"
    key          = "stock-movers/terraform.tfstate"
    region       = "us-east-2"
    use_lockfile = true
  }
}
