# VCFA-API: POST /iaas/api/machines/{id}/operations/snapshots
# VCFA-API: GET /deployment/api/deployments/{deploymentId}/resources
# VCFA-API: GET /deployment/api/deployments/{deploymentId}/resources/{resourceId}/actions
# VCFA-API: POST /deployment/api/deployments/{deploymentId}/resources/{resourceId}/requests
function New-VCFAMachineSnapshot {
<#
    .SYNOPSIS
    Take a snapshot of machines

    .DESCRIPTION
    A machine that belongs to a deployment is snapshotted through its day-2 snapshot action, so
    day-2 policies and approvals apply and a VCFADeploymentRequest is returned. A machine outside a
    deployment uses the iaas API. See -Route.

    .PARAMETER Machine
    Machines from Get-VCFAMachine. Accepts pipeline input.

    .PARAMETER Id
    The Id of the machine

    .PARAMETER SnapshotName
    Name of the snapshot

    .PARAMETER Description
    Description of the snapshot

    .PARAMETER IncludeMemory
    Include the machine's memory in the snapshot

    .PARAMETER Route
    Auto (default): day-2 action when the machine belongs to a deployment, otherwise the iaas API.
    DeploymentAction: always a day-2 action. IaasApi: always the iaas API, which bypasses day-2
    policies and approvals. Auto never falls back to the iaas API for a deployed machine.

    .PARAMETER WaitForCompletion
    Wait for the request to finish and return the refreshed machine instead of the request

    .PARAMETER CompletionTimeout
    Seconds to wait with -WaitForCompletion. Default 300.

    .PARAMETER Server
    The connection to use with -Id. Defaults to the default connection.

    .OUTPUTS
    VCFADeploymentRequest or VCFAIaasRequest, or VCFAMachine with -WaitForCompletion

    .EXAMPLE
    Get-VCFAMachine -Name 'web*' | New-VCFAMachineSnapshot -SnapshotName 'before-patching'

    .EXAMPLE
    $Machine.NewSnapshot('before-patching').Wait()
#>
[CmdletBinding(DefaultParameterSetName="ByMachine", SupportsShouldProcess, ConfirmImpact='Low')][OutputType([VCFADeploymentRequest], [VCFAIaasRequest], [VCFAMachine])]

    Param (
        [Parameter(Mandatory=$true, ValueFromPipeline=$true, ParameterSetName="ByMachine")]
        [VCFAMachine[]]$Machine,

        [Parameter(Mandatory=$true, ParameterSetName="ById")]
        [Alias('MachineId')]
        [ValidateNotNullOrEmpty()]
        [String[]]$Id,

        [Parameter(Mandatory=$true, Position=0)]
        [ValidateNotNullOrEmpty()]
        [String]$SnapshotName,

        [Parameter()]
        [String]$Description,

        [Parameter()]
        [Switch]$IncludeMemory,

        [Parameter()]
        [VCFAMachineOperationRoute]$Route = 'Auto',

        [Parameter()]
        [Switch]$WaitForCompletion,

        [Parameter()]
        [Int]$CompletionTimeout = 300,

        [Parameter()]
        [Object]$Server
    )

    Process {
        foreach ($Target in (Resolve-VCFAMachine -Machine $Machine -Id $Id -Server $Server)) {

            if (-not $PSCmdlet.ShouldProcess($Target.ToString(), "Snapshot '$SnapshotName'")) { continue }

            try {
                $Request = $Target.NewSnapshot($SnapshotName, $Description, $IncludeMemory.IsPresent, $Route)
                Complete-VCFARequest -Request $Request -Wait:$WaitForCompletion -TimeoutSeconds $CompletionTimeout -Target $Target
            }
            catch {
                $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_ -TargetObject $Target))
            }
        }
    }
}
