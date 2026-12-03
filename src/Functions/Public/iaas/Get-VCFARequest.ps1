# VCFA-API: GET /iaas/api/request-tracker
# VCFA-API: GET /iaas/api/request-tracker/{id}
function Get-VCFARequest {
<#
    .SYNOPSIS
    Get iaas request trackers

    .DESCRIPTION
    Get iaas request trackers (machine and disk operations) as VCFAIaasRequest objects.
    For catalog, day-2 and delete requests use Get-VCFADeploymentRequest.

    .PARAMETER RequestId
    The Id of the request. Without it, every request tracker is returned.

    .PARAMETER Server
    The connection to use. Defaults to the default connection.

    .OUTPUTS
    VCFAIaasRequest

    .EXAMPLE
    Get-VCFARequest

    .EXAMPLE
    Get-VCFARequest -RequestId 'ac5c4c1d-6ea9-4a61-9dd4-d3d2b8d6bd61'
#>
[CmdletBinding(DefaultParameterSetName="Standard")][OutputType([VCFAIaasRequest])]

    Param (
        [Parameter(Mandatory=$true, ValueFromPipeline=$true, ValueFromPipelineByPropertyName=$true, ParameterSetName="ById", Position=0)]
        [Alias('Id')]
        [ValidateNotNullOrEmpty()]
        [String[]]$RequestId,

        [Parameter()]
        [Object]$Server
    )

    Begin {
        $Connection = Resolve-VCFAConnection -Server $Server
    }

    Process {
        try {
            if ($PSCmdlet.ParameterSetName -eq 'Standard') {
                return [VCFAIaasRequest]::List($Connection)
            }
            foreach ($Item in $RequestId) {
                try { [VCFAIaasRequest]::Get($Connection, $Item) }
                catch { $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_ -TargetObject $Item)) }
            }
        }
        catch {
            $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_))
        }
    }
}
