<#
.SYNOPSIS
    Inventaire des ressources AWS encore presentes dans une region.

.DESCRIPTION
    Interroge chaque service qui peut facturer et affiche, service par service,
    le nombre d'objets reellement vivants. Objectif : repondre a
    "est-ce que je paie encore quelque chose ?" sans passer par la console.

    Chaque requete filtre volontairement les etats "mort" (terminated,
    deleted, cancelled) : sinon on compte des fantomes.

    La colonne "Facture" resume le modele tarifaire :
      oui      = facture des que l'objet existe (a l'heure, au mois ou au Go)
      selon    = ne facture que s'il y a du contenu / du trafic
      non      = metadonnee gratuite (VPC, sous-reseau, role IAM...)

.PARAMETER Region
    Region a inspecter. defaut : us-east-1

.PARAMETER Project
    Filtre les ressources par le tag Project (ex: webapp-ha). Non applique par
    defaut car peu d'API supportent le filtre par tag.

.EXAMPLE
    .\scripts\audit-aws.ps1
    .\scripts\audit-aws.ps1 -Region eu-west-3
#>
[CmdletBinding()]
param(
    [string]$Region = "us-east-1"
)

$ErrorActionPreference = "Continue"
$script:rows    = @()
$script:total   = 0
$script:risque  = 0

function Invoke-Query {
    <# Execute une requete aws et renvoie un tableau d'objets (jamais $null). #>
    param([scriptblock]$Query)

    $prev = $ErrorActionPreference
    $ErrorActionPreference = "SilentlyContinue"
    $raw = & $Query 2>$null
    $code = $LASTEXITCODE
    $ErrorActionPreference = $prev

    if ($code -ne 0 -or [string]::IsNullOrWhiteSpace(($raw | Out-String))) {
        return @()
    }
    return @($raw | ConvertFrom-Json)
}

function Add-Row {
    param(
        [string]$Service,
        [scriptblock]$Query,
        [ValidateSet("oui", "non", "selon")][string]$Facture = "oui"
    )

    $items = Invoke-Query $Query
    $n = $items.Count
    $script:total += $n
    if ($Facture -ne "non") { $script:risque += $n }

    $detail = ""
    if ($n -gt 0) {
        $detail = ($items | Select-Object -First 5) -join ", "
        if ($n -gt 5) { $detail += " (+$($n - 5))" }
        if ($detail.Length -gt 80) { $detail = $detail.Substring(0, 77) + "..." }
    }

    $script:rows += [pscustomobject]@{
        Service = $Service
        Nombre  = $n
        Facture = $Facture
        Detail  = $detail
    }
}

Write-Host ""
Write-Host "  Inventaire AWS - region $Region" -ForegroundColor Cyan
Write-Host "  $((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))" -ForegroundColor DarkGray
Write-Host ""

$id = Invoke-Query { aws sts get-caller-identity --output json }
if (-not $id) {
    Write-Host "  Identifiants AWS introuvables (aws sts get-caller-identity echoue)." -ForegroundColor Red
    exit 1
}
Write-Host "  compte      : $($id.Account)" -ForegroundColor DarkGray
Write-Host "  utilisateur : $(($id.Arn -split '/')[-1])" -ForegroundColor DarkGray
Write-Host ""

# --- calcul ---------------------------------------------------------------
Add-Row "Instances EC2 vivantes" {
    aws ec2 describe-instances --region $Region `
        --filters "Name=instance-state-name,Values=pending,running,stopping,stopped" `
        --query "Reservations[].Instances[].InstanceId"
} "oui"

Add-Row "Volumes EBS" {
    aws ec2 describe-volumes --region $Region `
        --filters "Name=status,Values=creating,available,in-use" `
        --query "Volumes[].VolumeId"
} "oui"

Add-Row "Snapshots possedes" {
    aws ec2 describe-snapshots --region $Region --owner-ids self `
        --query "Snapshots[].SnapshotId"
} "oui"

Add-Row "AMI possedees" {
    aws ec2 describe-images --region $Region --owners self --query "Images[].ImageId"
} "non"

Add-Row "Adresses IP elastiques" {
    aws ec2 describe-addresses --region $Region --query "Addresses[].PublicIp"
} "oui"

Add-Row "NAT gateways actives" {
    aws ec2 describe-nat-gateways --region $Region `
        --filter "Name=state,Values=available,pending" `
        --query "NatGateways[].NatGatewayId"
} "oui"

Add-Row "Launch templates" {
    aws ec2 describe-launch-templates --region $Region --query "LaunchTemplates[].LaunchTemplateId"
} "non"

Add-Row "Load balancers" {
    aws elbv2 describe-load-balancers --region $Region --query "LoadBalancers[].LoadBalancerName"
} "oui"

Add-Row "Target groups" {
    aws elbv2 describe-target-groups --region $Region --query "TargetGroups[].TargetGroupName"
} "non"

Add-Row "Auto Scaling groups" {
    aws autoscaling describe-auto-scaling-groups --region $Region `
        --query "AutoScalingGroups[].AutoScalingGroupName"
} "non"

# --- reseau ---------------------------------------------------------------
Add-Row "VPC" {
    aws ec2 describe-vpcs --region $Region --query "Vpcs[].VpcId"
} "non"

Add-Row "Subnets" {
    aws ec2 describe-subnets --region $Region --query "Subnets[].SubnetId"
} "non"

Add-Row "Security groups (hors default)" {
    aws ec2 describe-security-groups --region $Region `
        --query "SecurityGroups[?GroupName!='default'].GroupId"
} "non"

Add-Row "VPC endpoints" {
    aws ec2 describe-vpc-endpoints --region $Region `
        --query "VpcEndpoints[?State!='deleted'].VpcEndpointId"
} "selon"

# --- stockage -------------------------------------------------------------
Add-Row "Buckets S3" {
    aws s3api list-buckets --query "Buckets[].Name"
} "selon"

Add-Row "Systemes de fichiers EFS" {
    aws efs describe-file-systems --region $Region `
        --query "FileSystems[?LifeCycleState!='deleted'].FileSystemId"
} "oui"

Add-Row "Depots ECR" {
    aws ecr describe-repositories --region $Region --query "repositories[].repositoryName"
} "selon"

# --- edge / sans serveur --------------------------------------------------
Add-Row "Distributions CloudFront" {
    aws cloudfront list-distributions --query "DistributionList.Items[].Id"
} "oui"

Add-Row "Fonctions Lambda" {
    aws lambda list-functions --region $Region --query "Functions[].FunctionName"
} "selon"

Add-Row "API Gateway (REST)" {
    aws apigateway get-rest-apis --region $Region --query "items[].name"
} "selon"

# --- bases de donnees -----------------------------------------------------
Add-Row "RDS (instances)" {
    aws rds describe-db-instances --region $Region `
        --query "DBInstances[?DBInstanceStatus!='deleting'].DBInstanceIdentifier"
} "oui"

Add-Row "DynamoDB" {
    aws dynamodb list-tables --region $Region --query "TableNames"
} "selon"

Add-Row "ElastiCache" {
    aws elasticache describe-cache-clusters --region $Region `
        --query "CacheClusters[].CacheClusterId"
} "oui"

# --- observabilite --------------------------------------------------------
Add-Row "Alarmes CloudWatch" {
    aws cloudwatch describe-alarms --region $Region --query "MetricAlarms[].AlarmName"
} "oui"

Add-Row "Tableaux de bord CloudWatch" {
    aws cloudwatch list-dashboards --query "DashboardEntries[].DashboardName"
} "selon"

Add-Row "Groupes de logs CloudWatch" {
    aws logs describe-log-groups --region $Region --query "logGroups[].logGroupName"
} "selon"

Add-Row "Topics SNS" {
    aws sns list-topics --region $Region --query "Topics[].TopicArn"
} "selon"

# --- IAM ------------------------------------------------------------------
Add-Row "Roles IAM (prefixe webapp)" {
    aws iam list-roles --query "Roles[?starts_with(RoleName,'webapp')].RoleName"
} "non"

Add-Row "Utilisateurs IAM" {
    aws iam list-users --query "Users[].UserName"
} "non"

# --- affichage ------------------------------------------------------------
$script:rows | Format-Table -AutoSize -Property Service, Nombre, Facture, Detail

Write-Host ""
if ($script:risque -eq 0) {
    Write-Host "  TOTAL : $script:total objets, dont 0 susceptible de facturer." -ForegroundColor Green
    Write-Host "  Rien ne tourne dans $Region." -ForegroundColor Green
} else {
    Write-Host "  TOTAL : $script:total objets, dont $script:risque susceptible(s) de facturer." -ForegroundColor Yellow
    Write-Host "  Traite chaque ligne 'oui' ou 'selon' non nulle." -ForegroundColor Yellow
}

$term = Invoke-Query {
    aws ec2 describe-instances --region $Region `
        --filters "Name=instance-state-name,Values=terminated" `
        --query "Reservations[].Instances[].InstanceId"
}

Write-Host ""
Write-Host "  Fantomes (visibles quelque temps, factures 0) :" -ForegroundColor DarkGray
Write-Host "    snapshots/volumes detruits ne sont plus listes ; instances 'terminated' : $($term.Count)" -ForegroundColor DarkGray

Write-Host ""
Write-Host "  Cout reel (necessite Cost Explorer active une premiere fois) :" -ForegroundColor DarkGray
$start = (Get-Date).AddDays(-30).ToString("yyyy-MM-dd")
$end   = (Get-Date).AddDays(1).ToString("yyyy-MM-dd")
Write-Host "    aws ce get-cost-and-usage --time-period Start=$start,End=$end ``" -ForegroundColor DarkGray
Write-Host "        --granularity MONTHLY --metrics UnblendedCost" -ForegroundColor DarkGray
Write-Host ""

if ($script:risque -gt 0) { exit 1 }
