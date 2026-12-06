# Détruit toute l'infrastructure créée par ce projet.
# Attention : action irréversible. Vérifier le bon compte AWS avec aws sts get-caller-identity.
$ErrorActionPreference = "Stop"
Push-Location "$PSScriptRoot\..\terraform"
try {
    terraform destroy
}
finally {
    Pop-Location
}
