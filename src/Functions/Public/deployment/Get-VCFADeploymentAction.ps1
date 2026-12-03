# VCFA-API: GET /deployment/api/deployments/{deploymentId}/actions
# VCFA-API: GET /deployment/api/deployments/{deploymentId}/actions/{actionId}
# VCFA-API: GET /deployment/api/deployments/{deploymentId}/resources/{resourceId}/actions
# VCFA-API: GET /deployment/api/deployments/{deploymentId}/resources/{resourceId}/actions/{actionId}
function Get-VCFADeploymentAction {
<#
    .SYNOPSIS
    List the day-2 actions available on deployments or deployment resources

    .DESCRIPTION
    Day-2 actions differ per deployment and resource type, and include custom and ABX actions, so they
    are read from the server. Each VCFADeploymentAction knows its target; run it with its Invoke()
    method or with Invoke-VCFADeploymentAction. InputSchema describes the inputs the action takes.

    .PARAMETER Deployment
    Deployments from Get-VCFADeployment. Accepts pipeline input.

    .PARAMETER Resource
    Resources from Get-VCFADeploymentResource. Accepts pipeline input.

    .PARAMETER ActionId
    Return only this action, e.g. Deployment.PowerOff or Cloud.vSphere.Machine.Resize

    .PARAMETER IncludeInvalid
    Also return actions that are not currently valid for the target

    .OUTPUTS
    VCFADeploymentAction

    .EXAMPLE
    Get-VCFADeployment -Name 'my-app' | Get-VCFADeploymentAction

    .EXAMPLE
    $Action = Get-VCFADeployment -Name 'my-app' | Get-VCFADeploymentAction -ActionId Deployment.ChangeLease
    $Action.InputSchema
    $Action.Invoke(@{ Lease = 30 })
#>
[CmdletBinding(DefaultParameterSetName="ByDeployment")][OutputType([VCFADeploymentAction])]

    Param (
        [Parameter(Mandatory=$true, ValueFromPipeline=$true, ParameterSetName="ByDeployment", Position=0)]
        [VCFADeployment[]]$Deployment,

        [Parameter(Mandatory=$true, ValueFromPipeline=$true, ParameterSetName="ByResource")]
        [VCFADeploymentResource[]]$Resource,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [String]$ActionId,

        [Parameter()]
        [Switch]$IncludeInvalid
    )

    Process {
        $Targets = if ($PSCmdlet.ParameterSetName -eq 'ByDeployment') { $Deployment } else { $Resource }
        foreach ($Item in $Targets) {
            try {
                if ($ActionId) {
                    $Item.GetAction($ActionId)
                }
                else {
                    $Item.GetActions() | Where-Object { $IncludeInvalid.IsPresent -or $_.Valid }
                }
            }
            catch {
                $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_ -TargetObject $Item))
            }
        }
    }
}
