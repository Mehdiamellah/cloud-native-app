<#
.SYNOPSIS
    Cree le bucket S3 qui heberge le state Terraform.

.DESCRIPTION
    A executer une seule fois, avant le premier « terraform init » du backend
    distant. Le script est idempotent : le relancer ne detruit rien et ne
    recree pas le bucket s'il existe deja.

    Il configure :
      - le versioning (retour arriere possible sur le state)
      - le chiffrement SSE-S3
      - le blocage total de l'acces public
      - la propriete des objets au compte (ACL desactivees)
      - un cycle de vie (purge des versions anciennes apres 90 jours)
      - des tags de suivi

    Aucune autre ressource n'est creee. Cout : quelques centimes par mois.

.PARAMETER Bucket
    Nom du bucket. Doit correspondre a « bucket » dans terraform/backend.tf.

.PARAMETER Region
    Region du bucket. Doit correspondre a « region » dans terraform/backend.tf.

.PARAMETER Profile
    Profil AWS CLI a utiliser. Vide = profil par defaut.

.EXAMPLE
    .\scripts\bootstrap-state.ps1

.EXAMPLE
    .\scripts\bootstrap-state.ps1 -Bucket mon-autre-bucket -Region eu-west-3
#>
[CmdletBinding()]
param(
    [string]$Bucket  = "webapp-ha-tfstate-mehdiamellah",
    [string]$Region  = "us-east-1",
    [string]$Profile = ""
)

$ErrorActionPreference = "Stop"

function Invoke-Aws {
    <# Execute une commande aws et leve une erreur si le code retour n'est pas 0. #>
    param([string[]]$AwsArgs)

    $common = @("--region", $Region)
    if ($Profile) { $common += @("--profile", $Profile) }

    # PowerShell 5.1 : avec $ErrorActionPreference = "Stop", la moindre ligne
    # ecrite sur stderr par un programme natif devient une erreur terminante.
    # aws ecrit ses erreurs et ses progres sur stderr : on abaisse la
    # preference pendant l'appel et on decide sur le code retour.
    $previous = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $output = & aws @AwsArgs @common 2>&1
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previous
    }

    if ($code -ne 0) {
        throw (($output | Out-String).Trim())
    }
    return $output
}

if (-not (Get-Command aws -ErrorAction SilentlyContinue)) {
    throw "AWS CLI introuvable. Installer awscli v2 puis relancer."
}

Write-Host "Bucket   : $Bucket"
Write-Host "Region   : $Region"
Write-Host "Profil   : $(if ($Profile) { $Profile } else { 'defaut' })"
Write-Host ""

# -----------------------------------------------------------------------------
# 1. Existence du bucket
# -----------------------------------------------------------------------------
$exists = $false
$previous = $ErrorActionPreference
$ErrorActionPreference = "Continue"
& aws s3api head-bucket --bucket $Bucket --region $Region 2>&1 | Out-Null
$code = $LASTEXITCODE
$ErrorActionPreference = $previous

if ($code -eq 0) {
    $exists = $true
    Write-Host "[=] Le bucket existe deja, configuration conservee."
}
else {
    Write-Host "[+] Creation du bucket..."
    try {
        if ($Region -eq "us-east-1") {
            Invoke-Aws @("s3api", "create-bucket", "--bucket", $Bucket) | Out-Null
        }
        else {
            Invoke-Aws @(
                "s3api", "create-bucket",
                "--bucket", $Bucket,
                "--create-bucket-configuration", "LocationConstraint=$Region"
            ) | Out-Null
        }
    }
    catch {
        throw "Creation impossible : $($_.Exception.Message)`nSi le nom est deja pris globalement, choisir un autre -Bucket puis mettre a jour terraform/backend.tf."
    }
}

# -----------------------------------------------------------------------------
# 2. Reglages (idempotents : rejouables sans effet de bord)
# -----------------------------------------------------------------------------
Write-Host "[~] Versioning..."
Invoke-Aws @(
    "s3api", "put-bucket-versioning",
    "--bucket", $Bucket,
    "--versioning-configuration", "Status=Enabled"
) | Out-Null

Write-Host "[~] Chiffrement SSE-S3..."
Invoke-Aws @(
    "s3api", "put-bucket-encryption",
    "--bucket", $Bucket,
    "--server-side-encryption-configuration",
    # PowerShell 5.1 retire les guillemets doubles d'un argument natif : on les
    # protege par un antislash pour que l'executable recoive du JSON valide.
    '{\"Rules\":[{\"ApplyServerSideEncryptionByDefault\":{\"SSEAlgorithm\":\"AES256\"},\"BucketKeyEnabled\":true}]}'
) | Out-Null

Write-Host "[~] Blocage de l'acces public..."
Invoke-Aws @(
    "s3api", "put-public-access-block",
    "--bucket", $Bucket,
    "--public-access-block-configuration",
    "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"
) | Out-Null

Write-Host "[~] Propriete des objets (ACL desactivees)..."
try {
    Invoke-Aws @(
        "s3api", "put-bucket-ownership-controls",
        "--bucket", $Bucket,
        "--ownership-controls", '{\"Rules\":[{\"ObjectOwnership\":\"BucketOwnerEnforced\"}]}'
    ) | Out-Null
}
catch {
    Write-Warning "Ownership controls non appliques (non bloquant) : $($_.Exception.Message)"
}

Write-Host "[~] Cycle de vie (purge des anciennes versions a 90 jours)..."
Invoke-Aws @(
    "s3api", "put-bucket-lifecycle-configuration",
    "--bucket", $Bucket,
    "--lifecycle-configuration",
    '{\"Rules\":[{\"ID\":\"expire-noncurrent\",\"Status\":\"Enabled\",\"Filter\":{\"Prefix\":\"\"},\"NoncurrentVersionExpiration\":{\"NoncurrentDays\":90}},{\"ID\":\"abort-multipart\",\"Status\":\"Enabled\",\"Filter\":{\"Prefix\":\"\"},\"AbortIncompleteMultipartUpload\":{\"DaysAfterInitiation\":7}}]}'
) | Out-Null

Write-Host "[~] Tags..."
Invoke-Aws @(
    "s3api", "put-bucket-tagging",
    "--bucket", $Bucket,
    "--tagging", "TagSet=[{Key=Project,Value=webapp-ha},{Key=Purpose,Value=terraform-state},{Key=ManagedBy,Value=bootstrap-state}]"
) | Out-Null

# -----------------------------------------------------------------------------
# 3. Recapitulatif
# -----------------------------------------------------------------------------
Write-Host ""
Write-Host "Bucket pret : s3://$Bucket"
Write-Host "Cle du state : $(if ($env:TF_STATE_KEY) { $env:TF_STATE_KEY } else { 'voir key dans terraform/backend.tf' })"
Write-Host ""
Write-Host "Prochaine etape :"
Write-Host "  cd terraform"
Write-Host "  terraform init -migrate-state"
Write-Host ""
Write-Host "Si Terraform demande de copier le state local, repondre oui."
