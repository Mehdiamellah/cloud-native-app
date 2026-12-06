# Applique l'infrastructure. Attention : des ressources AWS facturables sont créées.
$ErrorActionPreference = "Stop"
Push-Location "$PSScriptRoot\..\terraform"
try {
    terraform init -input=false
    terraform validate
    terraform plan -input=false -out=tfplan
    terraform apply -input=false tfplan
    terraform output
}
finally {
    Pop-Location
}
