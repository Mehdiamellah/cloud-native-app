param(
    [Parameter(Mandatory = $false)]
    [string]$KeyName = "webapp-ha-dev-key",

    [Parameter(Mandatory = $false)]
    [string]$Region = "us-east-1",

    [Parameter(Mandatory = $false)]
    [string]$OutDir = "$HOME\.ssh"
)

# Génère une paire de clés locale, importe uniquement la clé publique dans AWS,
# et affiche les variables à renseigner dans terraform.tfvars.
$ErrorActionPreference = "Stop"

if (-not (Get-Command ssh-keygen -ErrorAction SilentlyContinue)) {
    throw "ssh-keygen introuvable. Installer 'Client OpenSSH' via Paramètres > Applications > Fonctionnalités facultatives."
}

if (-not (Get-Command aws -ErrorAction SilentlyContinue)) {
    throw "AWS CLI introuvable. Installer AWS CLI v2 puis relancer."
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$privateKey = Join-Path $OutDir $KeyName
$publicKey = "$privateKey.pub"

if (Test-Path $privateKey) {
    throw "La clé privée existe déjà : $privateKey. Choisir un autre -KeyName ou supprimer le fichier."
}

if (Test-Path $publicKey) {
    throw "La clé publique existe déjà : $publicKey."
}

Write-Host "Génération de la paire de clés ed25519..." -ForegroundColor Cyan
ssh-keygen -t ed25519 -f $privateKey -N '""' -C $KeyName

Write-Host "Import de la clé publique dans AWS (région $Region)..." -ForegroundColor Cyan
$publicKeyMaterial = (Get-Content -LiteralPath $publicKey -Raw).Trim()
aws ec2 import-key-pair `
    --key-name $KeyName `
    --public-key-material $publicKeyMaterial `
    --region $Region | Out-Null

# Restreindre les permissions Windows sur la clé privée.
try {
    icacls $privateKey /inheritance:r /grant:r "$($env:USERNAME):(R)" | Out-Null
}
catch {
    Write-Warning "Impossible de restreindre les permissions de $privateKey. Vérifier manuellement."
}

Write-Host ""
Write-Host "Clé importée dans AWS : $KeyName" -ForegroundColor Green
Write-Host "Clé privée locale     : $privateKey"
Write-Host "Clé publique          : $publicKey"
Write-Host ""
Write-Host "Ajoute dans terraform.tfvars :" -ForegroundColor Cyan
Write-Host "  key_name   = `"$KeyName`""
Write-Host "  admin_cidr = `"<ton-ip-publique>/32`""
Write-Host ""
Write-Host "Récupérer son IP publique :" -ForegroundColor Cyan
Write-Host "  (Invoke-RestMethod https://checkip.amazonaws.com)"
Write-Host ""
Write-Host "Puis : terraform apply" -ForegroundColor Cyan
