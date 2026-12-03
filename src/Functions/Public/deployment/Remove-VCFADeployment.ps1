# VCFA-API: DELETE /deployment/api/deployments/{deploymentId}
function Remove-VCFADeployment {
<#
    .SYNOPSIS
    Delete VCF Automation deployments

    .DESCRIPTION
    Submits a delete request for each deployment and its resources.

    .PARAMETER Deployment
    Deployments from Get-VCFADeployment. Accepts pipeline input.

    .PARAMETER Id
    The Id of the deployment

    .PARAMETER ForceDelete
    Ask the server to remove the deployment even if deleting its resources fails.
    The resources may be left behind on the endpoint.

    .PARAMETER WaitForCompletion
    Wait for the delete request to finish and return the final request

    .PARAMETER CompletionTimeout
    Seconds to wait with -WaitForCompletion. Default 1800.

    .PARAMETER Force
    Do not ask for confirmation

    .PARAMETER Server
    The connection to use with -Id. Defaults to the default connection.

    .OUTPUTS
    VCFADeploymentRequest

    .EXAMPLE
    Get-VCFADeployment -Name 'old-app' | Remove-VCFADeployment

    .EXAMPLE
    Get-VCFADeployment -Status CREATE_FAILED | Remove-VCFADeployment -WaitForCompletion -Confirm:$false

    .EXAMPLE
    $Deployment.Delete()
#>
[CmdletBinding(DefaultParameterSetName="ByDeployment", SupportsShouldProcess, ConfirmImpact='High')][OutputType([VCFADeploymentRequest])]

    Param (
        [Parameter(Mandatory=$true, ValueFromPipeline=$true, ParameterSetName="ByDeployment")]
        [VCFADeployment[]]$Deployment,

        [Parameter(Mandatory=$true, ParameterSetName="ById")]
        [ValidateNotNullOrEmpty()]
        [String[]]$Id,

        [Parameter()]
        [Switch]$ForceDelete,

        [Parameter()]
        [Switch]$WaitForCompletion,

        [Parameter()]
        [Int]$CompletionTimeout = 1800,

        [Parameter()]
        [Switch]$Force,

        [Parameter(ParameterSetName="ById")]
        [Object]$Server
    )

    Process {
        $Targets = if ($PSCmdlet.ParameterSetName -eq 'ById') {
            $Connection = Resolve-VCFAConnection -Server $Server
            foreach ($Item in $Id) { [VCFADeployment]::new([pscustomobject]@{ id = $Item; name = $Item }, $Connection) }
        }
        else {
            $Deployment
        }

        foreach ($Target in $Targets) {
            if (-not ($Force.IsPresent -or $PSCmdlet.ShouldProcess($Target.ToString(), 'Delete deployment'))) { continue }
            try {
                $Request = $Target.Delete($ForceDelete.IsPresent)
                Complete-VCFARequest -Request $Request -Wait:$WaitForCompletion -TimeoutSeconds $CompletionTimeout
            }
            catch {
                $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_ -TargetObject $Target))
            }
        }
    }
}
