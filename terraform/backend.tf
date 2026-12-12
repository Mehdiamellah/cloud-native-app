# -----------------------------------------------------------------------------
# Backend distant : le state Terraform vit dans S3, pas sur un poste.
#
# Pourquoi : GitHub Actions n'a pas acces au fichier local. Sans state partage,
# un runner croit que rien n'existe et recree tout (ou echoue sur des noms deja
# pris).
#
# Ce fichier n'est PAS un fichier de state : c'est la configuration qui indique
# ou le trouver. L'objet S3, lui, est reecrit par Terraform a chaque plan/apply :
# il est toujours a jour et n'est jamais commite.
#
# Creation du bucket (une seule fois, avant le premier init) :
#   .\scripts\bootstrap-state.ps1
# Puis :
#   cd terraform
#   terraform init -migrate-state
# -----------------------------------------------------------------------------
terraform {
  backend "s3" {
    bucket = "webapp-ha-tfstate-mehdiamellah"
    key    = "webapp-ha/dev/terraform.tfstate"
    region = "us-east-1"

    encrypt = true

    # Verrouillage natif S3 (Terraform >= 1.10) : plus besoin de DynamoDB.
    use_lockfile = true
  }
}
