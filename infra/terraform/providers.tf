provider "aws" {
  region = var.region

  # Tag every resource so the whole stack is easy to find and `terraform destroy` is verifiable.
  default_tags {
    tags = {
      Project   = var.name_prefix
      ManagedBy = "terraform"
    }
  }
}