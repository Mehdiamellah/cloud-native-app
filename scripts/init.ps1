# Initialise Terraform et télécharge les providers.
$ErrorActionPreference = "Stop"
Push-Location "$PSScriptRoot\..\terraform"
try {
    terraform init
    terraform validate
}
finally {
    Pop-Location
}
