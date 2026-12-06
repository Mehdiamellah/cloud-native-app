param(
    [Parameter(Mandatory = $false)]
    [string]$AsgName = ""
)

# Test de résilience : termine une instance de l'ASG et vérifie son remplacement.
$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($AsgName)) {
    Push-Location "$PSScriptRoot\..\terraform"
    try {
        $AsgName = terraform output -raw autoscaling_group_name
    }
    finally {
        Pop-Location
    }
}

Write-Host "ASG : $AsgName" -ForegroundColor Cyan

$instances = aws autoscaling describe-auto-scaling-groups `
    --auto-scaling-group-names $AsgName `
    --query "AutoScalingGroups[0].Instances[?LifecycleState=='InService'].InstanceId" `
    --output text

$ids = $instances -split "\s+" | Where-Object { $_ -ne "" }
if ($ids.Count -eq 0) {
    throw "Aucune instance InService trouvée dans l'ASG."
}

$target = $ids[0]
Write-Host "Instance ciblée : $target" -ForegroundColor Yellow
Write-Host "Terminaison de l'instance..." -ForegroundColor Yellow
aws ec2 terminate-instances --instance-ids $target | Out-Null

Write-Host "Attente du remplacement par l'ASG (max 5 min)..." -ForegroundColor Cyan
$deadline = (Get-Date).AddMinutes(5)
do {
    Start-Sleep -Seconds 15
    $state = aws autoscaling describe-auto-scaling-groups `
        --auto-scaling-group-names $AsgName `
        --query "AutoScalingGroups[0].Instances[].[InstanceId,LifecycleState,HealthStatus]" `
        --output table
    Write-Host $state
    $inService = aws autoscaling describe-auto-scaling-groups `
        --auto-scaling-group-names $AsgName `
        --query "length(AutoScalingGroups[0].Instances[?LifecycleState=='InService'])" `
        --output text
} while ([int]$inService -lt 2 -and (Get-Date) -lt $deadline)

Write-Host "État final :" -ForegroundColor Green
aws autoscaling describe-auto-scaling-groups `
    --auto-scaling-group-names $AsgName `
    --query "AutoScalingGroups[0].Instances[].[InstanceId,AvailabilityZone,LifecycleState,HealthStatus]" `
    --output table
