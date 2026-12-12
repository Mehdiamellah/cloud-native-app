# -----------------------------------------------------------------------------
# Deux dépôts ECR : frontend et backend.
#
# for_each plutôt que count : les clés ("frontend", "backend") sont stables.
# Avec count, supprimer un dépôt au milieu de la liste décalerait tous les
# index et Terraform voudrait recréer les autres.
# -----------------------------------------------------------------------------
locals {
  ecr_repositories = var.enable_ecr ? toset(["frontend", "backend"]) : toset([])
}

resource "aws_ecr_repository" "app" {
  for_each = local.ecr_repositories

  name                 = "${local.name_prefix}/${each.key}"
  image_tag_mutability = "MUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }

  # Permet à terraform destroy de supprimer un dépôt qui contient des images.
  # Sans ça, la destruction échoue et laisse des ressources facturées.
  force_delete = true

  tags = merge(local.common_tags, {
    Name = "${local.name_prefix}-ecr-${each.key}"
  })
}

resource "aws_ecr_lifecycle_policy" "app" {
  for_each = local.ecr_repositories

  repository = aws_ecr_repository.app[each.key].name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Expirer les images non taguées après 14 jours"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = 14
        }
        action = {
          type = "expire"
        }
      },
      {
        rulePriority = 2
        description  = "Ne garder que les 30 dernières images taguées"
        selection = {
          tagStatus     = "tagged"
          tagPrefixList = ["sha-"]
          countType     = "imageCountMoreThan"
          countNumber   = 30
        }
        action = {
          type = "expire"
        }
      }
    ]
  })
}
