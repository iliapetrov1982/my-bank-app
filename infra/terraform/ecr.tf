resource "aws_ecr_repository" "app" {
  for_each = toset(var.ecr_repositories)

  name                 = "${var.name_prefix}-${each.value}"
  image_tag_mutability = "MUTABLE"

  # Allow `terraform destroy` to remove the repo even if it still holds images.
  force_delete = true

  image_scanning_configuration {
    scan_on_push = false
  }
}