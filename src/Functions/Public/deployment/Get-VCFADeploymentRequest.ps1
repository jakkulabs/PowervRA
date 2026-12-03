# VCFA-API: GET /deployment/api/requests/{requestId}
# VCFA-API: GET /deployment/api/deployments/{deploymentId}/requests
function Get-VCFADeploymentRequest {
<#
    .SYNOPSIS
    Get deployment requests: catalog requests, day-2 actions and deletes

    .PARAMETER Id
    The Id of the request

    .PARAMETER Deployment
    Return the request history of these deployments. Accepts pipeline input.

    .PARAMETER Server
    The connection to use with -Id. Defaults to the default connection.

    .OUTPUTS
    VCFADeploymentRequest

    .EXAMPLE
    Get-VCFADeployment -Name 'my-app' | Get-VCFADeploymentRequest

    .EXAMPLE
    Get-VCFADeploymentRequest -Id '0b1a8c3e-5a5c-4d0f-8f3c-2d8d2f0b9a11'

    .EXAMPLE
    $Deployment.GetRequests() | Where-Object State -eq Failed
#>
[CmdletBinding(DefaultParameterSetName="ByDeployment")][OutputType([VCFADeploymentRequest])]

    Param (
        [Parameter(Mandatory=$true, ParameterSetName="ById", Position=0)]
        [ValidateNotNullOrEmpty()]
        [String[]]$Id,

        [Parameter(Mandatory=$true, ValueFromPipeline=$true, ParameterSetName="ByDeployment")]
        [VCFADeployment[]]$Deployment,

        [Parameter(ParameterSetName="ById")]
        [Object]$Server
    )

    Process {
        if ($PSCmdlet.ParameterSetName -eq 'ById') {
            $Connection = Resolve-VCFAConnection -Server $Server
            foreach ($Item in $Id) {
                try { [VCFADeploymentRequest]::Get($Connection, $Item) }
                catch { $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_ -TargetObject $Item)) }
            }
            return
        }
        foreach ($Item in $Deployment) {
            try { $Item.GetRequests() }
            catch { $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_ -TargetObject $Item)) }
        }
    }
}
