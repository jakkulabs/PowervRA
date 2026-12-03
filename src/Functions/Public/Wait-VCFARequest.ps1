# VCFA-API: GET /iaas/api/request-tracker/{id}
# VCFA-API: GET /deployment/api/requests/{requestId}
function Wait-VCFARequest {
<#
    .SYNOPSIS
    Wait for VCF Automation requests to finish

    .DESCRIPTION
    Polls requests until they reach a final state, like PowerCLI's Wait-Task. Works with both kinds:
      VCFAIaasRequest        machine power, resize, snapshot, ...
      VCFADeploymentRequest  catalog requests, day-2 actions, deletes

    Returns each request in its final state. A request that does not succeed also writes an error;
    one still running at the timeout writes a warning.

    .PARAMETER Request
    Requests returned by other commands. Accepts pipeline input.

    .PARAMETER TimeoutSeconds
    How long to wait for each request. Default 600.

    .PARAMETER PollIntervalSeconds
    Seconds between checks. Default 5.

    .OUTPUTS
    VCFARequest

    .EXAMPLE
    Get-VCFAMachine -Name web01 | Stop-VCFAMachine -Confirm:$false | Wait-VCFARequest

    .EXAMPLE
    $Request = $Deployment.PowerOff()
    $Request | Wait-VCFARequest -TimeoutSeconds 1800
#>
[CmdletBinding()][OutputType([VCFARequest])]

    Param (
        [Parameter(Mandatory=$true, ValueFromPipeline=$true, Position=0)]
        [VCFARequest[]]$Request,

        [Parameter()]
        [ValidateRange(1, 86400)]
        [Int]$TimeoutSeconds = 600,

        [Parameter()]
        [ValidateRange(1, 300)]
        [Int]$PollIntervalSeconds = 5
    )

    Process {
        foreach ($Item in $Request) {
            try {
                $null = $Item.Wait($TimeoutSeconds, $PollIntervalSeconds)
            }
            catch {
                $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_ -TargetObject $Item))
                continue
            }

            if (-not $Item.IsComplete()) {
                Write-Warning -Message "Request $($Item.Id) was still $($Item.State) after $TimeoutSeconds seconds"
            }
            elseif (-not $Item.IsSuccessful()) {
                $Exception = [System.InvalidOperationException]::new("Request $($Item.Id) ended $($Item.State): $($Item.Message)")
                $PSCmdlet.WriteError([System.Management.Automation.ErrorRecord]::new($Exception, 'VCFA.RequestFailed', 'OperationStopped', $Item))
            }
            $Item
        }
    }
}
