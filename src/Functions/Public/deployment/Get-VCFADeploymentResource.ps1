# VCFA-API: GET /deployment/api/deployments/{deploymentId}/resources
function Get-VCFADeploymentResource {
<#
    .SYNOPSIS
    Get the resources of VCF Automation deployments

    .DESCRIPTION
    Get the resources (machines, disks, networks, custom resources, ...) of deployments as
    VCFADeploymentResource objects.
    Methods: GetActions(), GetAction(id), InvokeAction(id[, inputs[, reason]]), GetDeployment(), Refresh()

    .PARAMETER Deployment
    Deployments from Get-VCFADeployment. Accepts pipeline input.

    .PARAMETER ResourceType
    Only resources of these types, e.g. Cloud.vSphere.Machine

    .OUTPUTS
    VCFADeploymentResource

    .EXAMPLE
    Get-VCFADeployment -Name 'my-app' | Get-VCFADeploymentResource

    .EXAMPLE
    Get-VCFADeployment -Name 'my-app' | Get-VCFADeploymentResource -ResourceType Cloud.vSphere.Machine
#>
[CmdletBinding()][OutputType([VCFADeploymentResource])]

    Param (
        [Parameter(Mandatory=$true, ValueFromPipeline=$true, Position=0)]
        [VCFADeployment[]]$Deployment,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [String[]]$ResourceType
    )

    Process {
        foreach ($Item in $Deployment) {
            try {
                if ($ResourceType) { $Item.GetResources($ResourceType) } else { $Item.GetResources() }
            }
            catch {
                $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_ -TargetObject $Item))
            }
        }
    }
}
