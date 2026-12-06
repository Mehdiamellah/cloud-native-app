# Affiche le plan Terraform sans appliquer.
$ErrorActionPreference = "Stop"
Push-Location "$PSScriptRoot\..\terraform"
try {
    terraform init -input=false
    terraform validate
    terraform plan -input=false -out=tfplan
}
finally {
    Pop-Location
}
