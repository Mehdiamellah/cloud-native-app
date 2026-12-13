<#
.SYNOPSIS
    Enregistre les secrets de l'application dans SSM Parameter Store.

.DESCRIPTION
    Cree (ou met a jour) deux parametres SecureString lus par le user_data
    des instances :

      /<project>/<env>/database-url   chaine de connexion PostgreSQL
      /<project>/<env>/jwt-secret     secret de signature des tokens

    Les valeurs ne passent ni par git, ni par Terraform, ni par le state,
    ni par l'historique du terminal. Elles sont ecrites dans un fichier
    temporaire supprime immediatement, pour eviter de les exposer dans la
    ligne de commande (ps) et pour eviter les problemes de quoting avec
    les caracteres & et % des URL.

    Le role IAM des instances autorise deja ssm:GetParameter sur ce prefixe :
    aucune permission supplementaire n'est necessaire.

.PARAMETER Prefix
    Prefixe des parametres. Doit correspondre a /<project_name>/<environment>
    dans terraform.tfvars. Defaut : /webapp-ha/dev

.PARAMETER Region
    Region AWS des parametres. Defaut : us-east-1

.PARAMETER Profile
    Profil AWS CLI. Vide = profil par defaut.

.PARAMETER JwtSecret
    Secret JWT. Vide = generation automatique de 64 octets aleatoires.

.PARAMETER DatabaseUrlFile
    Fichier texte contenant la seule chaine de connexion. Utile quand la
    console n'est pas interactive (bouton Run) ou quand le presse-papiers
    n'est pas partage avec le processus. Le fichier est supprime apres
    ecriture reussie dans SSM.

    Defaut : %TEMP%\neon-database-url.txt

.EXAMPLE
    .\scripts\put-ssm-secrets.ps1

.EXAMPLE
    .\scripts\put-ssm-secrets.ps1 -Prefix /webapp-ha/staging

.EXAMPLE
    # La chaine est dans un fichier (cas d'une console non interactive)
    .\scripts\put-ssm-secrets.ps1 -DatabaseUrlFile C:\Temp\neon.txt
#>
[CmdletBinding()]
param(
    [string]$Prefix    = "/webapp-ha/dev",
    [string]$Region    = "us-east-1",
    [string]$Profile   = "",
    [string]$JwtSecret = "",
    [string]$DatabaseUrlFile = (Join-Path $env:TEMP "neon-database-url.txt")
)

$ErrorActionPreference = "Stop"

function Read-SecretValue {
    <# Lit une valeur sans l'afficher. Echoue proprement si la console est absente. #>
    param([string]$Prompt)

    try {
        $secure = Read-Host -Prompt $Prompt -AsSecureString
    }
    catch {
        throw "Saisie interactive impossible dans cet environnement. Copier la chaine PostgreSQL dans le presse-papiers, puis relancer (le script la lira tout seul)."
    }

    if ($null -eq $secure -or $secure.Length -eq 0) {
        return ""
    }
    return [System.Net.NetworkCredential]::new("", $secure).Password
}

function Get-ClipboardDatabaseUrl {
    <# Renvoie la chaine PostgreSQL presente dans le presse-papiers, ou "" . #>
    try {
        $raw = Get-Clipboard -Raw -ErrorAction Stop
    }
    catch {
        return ""
    }

    if ([string]::IsNullOrWhiteSpace($raw)) { return "" }
    $raw = $raw.Trim()
    if ($raw -match '^(postgresql|postgres)://') { return $raw }
    return ""
}

function Get-FileDatabaseUrl {
    <# Renvoie la chaine PostgreSQL contenue dans un fichier, ou "". #>
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) { return "" }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return "" }

    $raw = (Get-Content -LiteralPath $Path -Raw -ErrorAction SilentlyContinue)
    if ([string]::IsNullOrWhiteSpace($raw)) { return "" }
    # Un seul caractere non-ASCII genant : le BOM ou un retour ligne final.
    $raw = $raw.Trim([char]0xFEFF, ' ', "`t", "`r", "`n")
    if ($raw -match '^(postgresql|postgres)://') { return $raw }
    return ""
}

function Set-SecretParameter {
    <# Ecrit un parametre SSM via --cli-input-json (pas de secret dans argv). #>
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Value
    )

    $payload = [ordered]@{
        Name      = $Name
        Value     = $Value
        Type      = "SecureString"
        Overwrite = $true
    } | ConvertTo-Json -Compress

    $tmp = Join-Path $env:TEMP ("ssm-param-{0}.json" -f ([guid]::NewGuid().ToString("N")))
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($tmp, $payload, $utf8)

    try {
        $awsArgs = @(
            "ssm", "put-parameter",
            "--cli-input-json", ("file://" + ($tmp -replace '\\', '/')),
            "--region", $Region
        )
        if ($Profile) { $awsArgs += @("--profile", $Profile) }

        & aws @awsArgs | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "aws ssm put-parameter a echoue pour $Name"
        }
    }
    finally {
        Remove-Item -Path $tmp -Force -ErrorAction SilentlyContinue
    }
}

if (-not (Get-Command aws -ErrorAction SilentlyContinue)) {
    throw "AWS CLI introuvable. Installer awscli v2 puis relancer."
}

$dbName  = "$Prefix/database-url"
$jwtName = "$Prefix/jwt-secret"

Write-Host "Prefixe : $Prefix"
Write-Host "Region  : $Region"
Write-Host ""

# -----------------------------------------------------------------------------
# 1. Chaine de connexion PostgreSQL
# -----------------------------------------------------------------------------
Write-Host "Chaine de connexion PostgreSQL (Neon)."
Write-Host "  Format attendu : postgresql://user:pass@host/db?sslmode=require"
Write-Host "  Astuce : le host NE doit PAS contenir '-pooler' (utiliser la connexion directe)."
Write-Host ""

$sourceFile = $null
$dbUrl = Get-FileDatabaseUrl $DatabaseUrlFile

if ($dbUrl) {
    $sourceFile = $DatabaseUrlFile
    Write-Host "  [i] Chaine trouvee dans le fichier : $DatabaseUrlFile"
}
else {
    $dbUrl = Get-ClipboardDatabaseUrl
    if ($dbUrl) {
        Write-Host "  [i] Chaine trouvee dans le presse-papiers."
    }
}

if ($dbUrl) {
    $hostName = ([uri]$dbUrl).Host
    Write-Host "  [i] Base : $hostName"
}
else {
    Write-Host "  [i] Aucune chaine dans le fichier ni dans le presse-papiers : saisie manuelle."
    Write-Host "      Si la console n'est pas interactive, ecrire la chaine dans :"
    Write-Host "      $DatabaseUrlFile"
    $dbUrl = Read-SecretValue "DATABASE_URL (saisie masquee)"
}

if ([string]::IsNullOrWhiteSpace($dbUrl)) {
    throw "DATABASE_URL vide : rien n'a ete ecrit."
}

if ($dbUrl -notmatch '^(postgresql|postgres)://') {
    throw "DATABASE_URL invalide : elle doit commencer par postgresql:// ou postgres://"
}

if ($dbUrl -match '\*{3,}') {
    throw "La chaine contient des etoiles (mot de passe masque). Utiliser le bouton Copier de Neon, pas une selection a la souris."
}

if ($dbUrl -match '-pooler\.') {
    throw "Chaine POOLED detectee (-pooler). Dans Neon : decocher 'Connection pooling', recopier la chaine, puis relancer."
}

if ($dbUrl -notmatch 'sslmode=') {
    $sep = if ($dbUrl.Contains("?")) { "&" } else { "?" }
    $dbUrl = "$dbUrl${sep}sslmode=require"
    Write-Host "  [i] sslmode=require ajoute (Neon refuse les connexions non chiffrees)."
}

# -----------------------------------------------------------------------------
# 2. Secret JWT
# -----------------------------------------------------------------------------
if ([string]::IsNullOrWhiteSpace($JwtSecret)) {
    $bytes = New-Object byte[] 64
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $JwtSecret = -join ($bytes | ForEach-Object { $_.ToString("x2") })
    Write-Host "JWT_SECRET : 64 octets aleatoires generes."
}
else {
    Write-Host "JWT_SECRET : valeur fournie en parametre."
}

# -----------------------------------------------------------------------------
# 3. Ecriture dans SSM
# -----------------------------------------------------------------------------
Write-Host ""
Write-Host "[~] Ecriture de $dbName"
Set-SecretParameter -Name $dbName -Value $dbUrl

Write-Host "[~] Ecriture de $jwtName"
Set-SecretParameter -Name $jwtName -Value $JwtSecret

# -----------------------------------------------------------------------------
# 4. Verification (sans afficher les valeurs)
# -----------------------------------------------------------------------------
Write-Host ""
Write-Host "Parametres presents :"

$describeArgs = @(
    "ssm", "describe-parameters",
    "--parameter-filters", "Key=Name,Option=BeginsWith,Values=$Prefix/",
    "--query", "Parameters[].[Name,Type,LastModifiedDate]",
    "--output", "table",
    "--region", $Region
)
if ($Profile) { $describeArgs += @("--profile", $Profile) }
& aws @describeArgs

if ($LASTEXITCODE -ne 0) {
    throw "Verification impossible : describe-parameters a echoue."
}

# Le secret est maintenant dans SSM : on efface sa copie locale.
if ($sourceFile -and (Test-Path -LiteralPath $sourceFile)) {
    Remove-Item -LiteralPath $sourceFile -Force -ErrorAction SilentlyContinue
    Write-Host ""
    Write-Host "[i] Fichier source supprime : $sourceFile"
}

Write-Host ""
Write-Host "Prochaine etape : .\scripts\migrate-db.ps1  (applique le schema Prisma)"
