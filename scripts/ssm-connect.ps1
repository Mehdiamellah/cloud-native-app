<#
.SYNOPSIS
    Ouvre un shell sur une instance applicative via SSM Session Manager.

.DESCRIPTION
    Remplace le bastion SSH. Aucun port n'est ouvert, aucune cle n'est utilisee.

    Le script interroge l'Auto Scaling Group, affiche ses instances en cours
    d'execution, puis ouvre une session sur celle qui est choisie.

    Pourquoi cela fonctionne sans adresse publique :
      - l'agent SSM est installe par le user_data au demarrage ;
      - il sort par la NAT Gateway vers les endpoints SSM d'AWS ;
      - le role IAM des instances porte AmazonSSMManagedInstanceCore ;
      - l'appel « aws ssm start-session » est authentifie par votre identite IAM.

    Le trafic de la session ne passe pas par votre machine : AWS relie l'agent
    de l'instance au session-manager-plugin local par un canal chiffre.

    Chaque ouverture de session apparait dans CloudTrail (evenement StartSession).

.PARAMETER AsgName
    Nom de l'Auto Scaling Group. Vide = lu dans Terraform
    (output autoscaling_group_name), puis valeur par defaut webapp-ha-dev-asg.

.PARAMETER InstanceId
    ID d'instance explicite (i-...). Court-circuite la liste et le choix.

.PARAMETER Index
    Numero affiche dans la liste (1 = premiere instance). Evite la question
    quand la console n'est pas interactive.

.PARAMETER List
    Affiche les instances joignables et s'arrete, sans ouvrir de session.

.PARAMETER Region
    Region AWS. Defaut : us-east-1

.PARAMETER Profile
    Profil AWS CLI. Vide = profil par defaut.

.EXAMPLE
    .\scripts\ssm-connect.ps1

.EXAMPLE
    .\scripts\ssm-connect.ps1 -List

.EXAMPLE
    .\scripts\ssm-connect.ps1 -Index 2

.EXAMPLE
    .\scripts\ssm-connect.ps1 -InstanceId i-0123456789abcdef0
#>
[CmdletBinding()]
param(
    [string]$AsgName    = "",
    [string]$InstanceId = "",
    [int]$Index         = 0,
    [switch]$List,
    [string]$Region     = "us-east-1",
    [string]$Profile    = ""
)

$ErrorActionPreference = "Stop"

function Invoke-Aws {
    <# Appelle l'AWS CLI et renvoie la sortie. Toute erreur devient une exception. #>
    param([string[]]$AwsArgs)

    $common = @("--region", $Region)
    if ($Profile) { $common += @("--profile", $Profile) }

    $output = & aws @AwsArgs @common 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw (($output | Out-String).Trim())
    }
    return $output
}

function Get-DefaultAsgName {
    <# Lit l'output Terraform. Si Terraform ou le state sont absents, valeur par defaut. #>
    $terraformDir = Join-Path (Split-Path -Parent $PSScriptRoot) "terraform"
    if (Test-Path $terraformDir) {
        Push-Location $terraformDir
        try {
            $previous = $ErrorActionPreference
            $ErrorActionPreference = "Continue"
            $name = (& terraform output -raw autoscaling_group_name 2>$null | Out-String).Trim()
            $ErrorActionPreference = $previous
            if ($name -and $name -notmatch '\s' -and $name -ne "") { return $name }
        }
        catch {
            # Terraform absent ou state non initialise : on garde la valeur par defaut.
        }
        finally {
            Pop-Location
        }
    }
    return "webapp-ha-dev-asg"
}

function Get-AsgInstances {
    <#
        Liste les instances running de l'ASG.

        Le filtre utilise le tag que l'ASG pose lui-meme sur chaque instance.
        On ne depend donc pas de l'ordre de l'API, ni du nom des instances.
    #>
    param([string]$Name)

    $filters = @(
        "Name=tag:aws:autoscaling:groupName,Values=$Name",
        "Name=instance-state-name,Values=running"
    )
    $query = "Reservations[].Instances[].[InstanceId,Placement.AvailabilityZone,PrivateIpAddress,LaunchTime,Tags[?Key=='Name']|[0].Value]"

    $raw = Invoke-Aws @("ec2", "describe-instances", "--filters", $filters[0], $filters[1], "--query", $query, "--output", "json")
    $rows = (($raw | Out-String).Trim() | ConvertFrom-Json)

    if ($null -eq $rows) { return @() }

    # Une seule instance renvoie un tableau plat : on force la forme liste de listes.
    $items = @()
    foreach ($row in $rows) {
        if ($row -is [System.Array]) {
            $items += , $row
        }
        elseif ($null -ne $row.InstanceId) {
            $items += , @($row.InstanceId, $row.AvailabilityZone, $row.PrivateIpAddress, $row.LaunchTime, $row.Name)
        }
    }

    return $items | ForEach-Object {
        [pscustomobject]@{
            InstanceId = $_[0]
            Az         = $_[1]
            PrivateIp  = $_[2]
            LaunchTime = $_[3]
            Name       = if ($_[4]) { $_[4] } else { "-" }
            Ping       = "inconnu"
        }
    }
}

function Add-SsmPingStatus {
    <#
        Complete chaque instance avec son etat vu par SSM.

        Online         : l'agent est enregistre, la session aboutira.
        ConnectionLost : l'agent a parle a SSM puis s'est tu (instance arretee,
                         sortie reseau coupee, agent en echec).
        Absent de la liste : l'agent ne s'est jamais enregistre. C'est le cas
                         pendant les 2 a 3 minutes qui suivent le demarrage,
                         ou si le role IAM n'a pas la bonne politique.
    #>
    param([object[]]$Instances)

    if ($Instances.Count -eq 0) { return $Instances }

    $ids = ($Instances | ForEach-Object { $_.InstanceId }) -join ","
    $raw = Invoke-Aws @("ssm", "describe-instance-information", "--filters", "Key=InstanceIds,Values=$ids", "--query", "InstanceInformationList[].[InstanceId,PingStatus]", "--output", "json")
    $rows = (($raw | Out-String).Trim() | ConvertFrom-Json)
    if ($null -eq $rows) { return $Instances }

    $status = @{}
    foreach ($row in $rows) {
        if ($row -is [System.Array]) { $status[$row[0]] = $row[1] }
        elseif ($null -ne $row.InstanceId) { $status[$row.InstanceId] = $row.PingStatus }
    }

    foreach ($instance in $Instances) {
        $instance.Ping = if ($status.ContainsKey($instance.InstanceId)) { $status[$instance.InstanceId] } else { "jamais vu" }
    }
    return $Instances
}

function Show-Instances {
    param([object[]]$Instances)

    Write-Host ""
    Write-Host "Instances running de l'ASG $AsgName :" -ForegroundColor Cyan
    for ($i = 0; $i -lt $Instances.Count; $i++) {
        $it = $Instances[$i]
        $color = if ($it.Ping -eq "Online") { "Green" } else { "Yellow" }
        Write-Host ("  [{0}] {1}  {2}  {3,-15}  SSM: {4}" -f ($i + 1), $it.InstanceId, $it.Az, $it.PrivateIp, $it.Ping) -ForegroundColor $color
    }
    Write-Host ""
}

function Assert-SessionManagerPlugin {
    <# Le plugin local est obligatoire : sans lui, start-session s'arrete net. #>
    if (Get-Command session-manager-plugin -ErrorAction SilentlyContinue) { return }

    throw @"
session-manager-plugin introuvable.

C'est le composant local qui porte la session (AWS CLI ne sait pas le faire seule).
Installer une fois pour toutes :

  https://s3.amazonaws.com/session-manager-downloads/plugin/latest/windows/SessionManagerPluginSetup.exe

Puis rouvrir le terminal et relancer.
"@
}

if ([string]::IsNullOrWhiteSpace($AsgName)) {
    $AsgName = Get-DefaultAsgName
}

if (-not [string]::IsNullOrWhiteSpace($InstanceId)) {
    if ($InstanceId -notmatch '^i-[0-9a-f]{8,17}$') {
        throw "ID d'instance invalide : $InstanceId (format attendu i-0123456789abcdef0)"
    }
}

$instances = @(Add-SsmPingStatus -Instances @(Get-AsgInstances -Name $AsgName))

if ($instances.Count -eq 0) {
    throw @"
Aucune instance running dans l'ASG $AsgName.

Verifier :
  aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names $AsgName --query "AutoScalingGroups[0].Instances[].[InstanceId,LifecycleState]" --output table

Si l'ASG est vide, l'infrastructure n'est pas encore appliquee ou a ete detruite.
"@
}

Show-Instances -Instances $instances

if ($List) {
    Write-Host "Mode -List : aucune session ouverte." -ForegroundColor DarkGray
    return
}

# Choix de la cible : parametre explicite, puis index, puis question.
$target = $null
if (-not [string]::IsNullOrWhiteSpace($InstanceId)) {
    $target = $instances | Where-Object { $_.InstanceId -eq $InstanceId } | Select-Object -First 1
    if (-not $target) {
        Write-Warning "$InstanceId n'appartient pas a $AsgName. La session sera tentee quand meme."
        $target = [pscustomobject]@{ InstanceId = $InstanceId; Az = "-"; PrivateIp = "-"; Ping = "inconnu" }
    }
}
elseif ($Index -gt 0) {
    if ($Index -gt $instances.Count) {
        throw "Index $Index hors limites : $AsgName compte $($instances.Count) instance(s)."
    }
    $target = $instances[$Index - 1]
}
else {
    try {
        $answer = Read-Host "Numero de l'instance (Entree = 1)"
    }
    catch {
        throw "Console non interactive. Utiliser -Index 1 ou -InstanceId i-..."
    }
    $choice = if ([string]::IsNullOrWhiteSpace($answer)) { 1 } else { [int]$answer }
    if ($choice -lt 1 -or $choice -gt $instances.Count) {
        throw "Choix invalide : $answer"
    }
    $target = $instances[$choice - 1]
}

if ($target.Ping -ne "Online" -and $target.Ping -ne "inconnu") {
    Write-Warning "SSM voit cette instance comme '$($target.Ping)'. La session risque d'echouer avec « target not connected »."
    Write-Warning "Attendre la fin du user_data (2 a 3 min apres le demarrage) ou verifier la politique IAM."
}

Assert-SessionManagerPlugin

Write-Host ""
Write-Host "Session vers $($target.InstanceId) ($($target.Az), IP privee $($target.PrivateIp))" -ForegroundColor Cyan
Write-Host "Taper 'exit' pour fermer la session." -ForegroundColor DarkGray
Write-Host ""

$awsArgs = @("ssm", "start-session", "--target", $target.InstanceId, "--region", $Region)
if ($Profile) { $awsArgs += @("--profile", $Profile) }

$previous = $ErrorActionPreference
$ErrorActionPreference = "Continue"
try {
    # Appel direct, sans capture : la session est interactive (stdin/stdout du terminal).
    & aws @awsArgs
    $code = $LASTEXITCODE
}
finally {
    $ErrorActionPreference = $previous
}

if ($code -ne 0) {
    Write-Host ""
    Write-Warning "La session s'est fermee avec le code $code."
    Write-Host @"
Pistes, dans l'ordre :

  1. « target not connected »
     L'agent ne joint pas SSM : instance trop recente, role IAM sans
     AmazonSSMManagedInstanceCore, ou sortie NAT absente.
     Verifier l'etat :  .\scripts\ssm-connect.ps1 -List

  2. AccessDeniedException
     Votre identite IAM n'a pas ssm:StartSession. Utiliser un profil autorise.

  3. SessionManagerPlugin is not found
     Installer le plugin (voir message ci-dessus).

  4. Timeout / Unable to connect
     Verifier que l'instance est running et que son Security Group autorise
     les sorties (regle app_egress_all, port 443 vers 0.0.0.0/0).
"@
    exit $code
}

Write-Host ""
Write-Host "Session terminee." -ForegroundColor Green
