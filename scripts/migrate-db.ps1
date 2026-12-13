<#
.SYNOPSIS
    Applique le schema Prisma sur la base de donnees, depuis le poste.

.DESCRIPTION
    Lit la chaine de connexion dans SSM Parameter Store (jamais sur le disque,
    jamais dans l'historique du terminal), puis execute « prisma migrate deploy »
    dans app/backend.

    Pourquoi depuis le poste et pas depuis les instances :
      - l'image de production ne contient pas la CLI Prisma (volontairement,
        elle est plus legere et plus sure) ;
      - plusieurs instances lanceraient la migration en parallele au demarrage.

    Le schema doit exister avant le premier demarrage du backend, sinon
    Prisma trouve des tables absentes et les routes echouent.

.PARAMETER Prefix
    Prefixe des parametres SSM. Defaut : /webapp-ha/dev

.PARAMETER Region
    Region AWS. Defaut : us-east-1

.PARAMETER Profile
    Profil AWS CLI. Vide = profil par defaut.

.PARAMETER Seed
    Charge aussi les donnees de demonstration (npm run seed).

.EXAMPLE
    .\scripts\migrate-db.ps1

.EXAMPLE
    .\scripts\migrate-db.ps1 -Seed
#>
[CmdletBinding()]
param(
    [string]$Prefix  = "/webapp-ha/dev",
    [string]$Region  = "us-east-1",
    [string]$Profile = "",
    [switch]$Seed
)

$ErrorActionPreference = "Stop"

function Invoke-Aws {
    param([string[]]$AwsArgs)

    $common = @("--region", $Region)
    if ($Profile) { $common += @("--profile", $Profile) }

    $output = & aws @AwsArgs @common 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw (($output | Out-String).Trim())
    }
    return $output
}

function Invoke-Native {
    <#
        Lance un executable et transforme un code retour non nul en erreur.

        Necessaire sous PowerShell 5.1 : avec $ErrorActionPreference = "Stop",
        la moindre ligne ecrite sur stderr par un programme natif (un simple
        "npm warn deprecated" suffit) est traitee comme une erreur terminante.
        On abaisse donc temporairement la preference pendant l'appel.
    #>
    param(
        [Parameter(Mandatory)][string]$Command,
        [Parameter(ValueFromRemainingArguments = $true)][string[]]$CommandArgs
    )

    $previous = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & $Command @CommandArgs 2>&1 | ForEach-Object { "$_" }
        if ($LASTEXITCODE -ne 0) {
            throw "$Command s'est termine avec le code $LASTEXITCODE"
        }
    }
    finally {
        $ErrorActionPreference = $previous
    }
}

$repoRoot = Split-Path -Parent $PSScriptRoot
$backend  = Join-Path $repoRoot "app\backend"

if (-not (Test-Path $backend)) {
    throw "Dossier introuvable : $backend"
}

Write-Host "[~] Lecture de $Prefix/database-url"
$dbUrl = (Invoke-Aws @(
    "ssm", "get-parameter",
    "--name", "$Prefix/database-url",
    "--with-decryption",
    "--query", "Parameter.Value",
    "--output", "text"
) | Out-String).Trim()

if ([string]::IsNullOrWhiteSpace($dbUrl)) {
    throw "Parametre vide ou introuvable. Lancer d'abord scripts/put-ssm-secrets.ps1"
}

$hostName = ([uri]$dbUrl).Host
Write-Host "    base : $hostName"
if ($hostName -match '-pooler\.') {
    Write-Warning "Connexion pooled detectee : les migrations peuvent echouer. Preferer la connexion directe."
}

Push-Location $backend
$previousUrl = $env:DATABASE_URL
try {
    if (-not (Test-Path (Join-Path $backend "node_modules"))) {
        Write-Host "[~] node_modules absent : npm ci (peut prendre une minute)"
        Invoke-Native npm ci --no-fund --no-audit
    }

    $env:DATABASE_URL = $dbUrl

    Write-Host "[~] prisma migrate deploy"
    Invoke-Native npx prisma migrate deploy

    Write-Host "[~] prisma generate"
    Invoke-Native npx prisma generate

    if ($Seed) {
        Write-Host "[~] npm run seed"
        Invoke-Native npm run seed
    }
}
finally {
    $env:DATABASE_URL = $previousUrl
    Pop-Location
}

Write-Host ""
Write-Host "Schema applique sur $hostName"
Write-Host "Verifier ensuite : prisma studio, ou GET /health une fois le backend demarre."
