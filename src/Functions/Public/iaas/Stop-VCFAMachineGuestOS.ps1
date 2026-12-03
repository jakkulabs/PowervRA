# VCFA-API: POST /iaas/api/machines/{id}/operations/shutdown
# VCFA-API: GET /deployment/api/deployments/{deploymentId}/resources
# VCFA-API: GET /deployment/api/deployments/{deploymentId}/resources/{resourceId}/actions
# VCFA-API: POST /deployment/api/deployments/{deploymentId}/resources/{resourceId}/requests
function Stop-VCFAMachineGuestOS {
<#
    .SYNOPSIS
    Shut down the guest OS of machines

    .DESCRIPTION
    Ask the guest OS to shut down (needs VMware Tools).

    A machine that belongs to a deployment is acted on through its day-2 action (<type>.Shutdown), so
    day-2 policies and approvals apply and a VCFADeploymentRequest is returned. A machine outside a
    deployment uses the iaas API and returns a VCFAIaasRequest. See -Route.

    .PARAMETER Machine
    Machines from Get-VCFAMachine. Accepts pipeline input.

    .PARAMETER Id
    The Id of the machine

    .PARAMETER Name
    The name of the machine

    .PARAMETER Route
    Auto (default): day-2 action when the machine belongs to a deployment, otherwise the iaas API.
    DeploymentAction: always a day-2 action. IaasApi: always the iaas API, which bypasses day-2
    policies and approvals. Auto never falls back to the iaas API for a deployed machine.

    .PARAMETER WaitForCompletion
    Wait for the request to finish and return the refreshed machine instead of the request

    .PARAMETER CompletionTimeout
    Seconds to wait with -WaitForCompletion. Default 300.

    .PARAMETER Force
    Do not ask for confirmation

    .PARAMETER Server
    The connection to use with -Id or -Name. Defaults to the default connection.

    .OUTPUTS
    VCFADeploymentRequest or VCFAIaasRequest, or VCFAMachine with -WaitForCompletion

    .EXAMPLE
    Get-VCFAMachine -Name 'web01' | Stop-VCFAMachineGuestOS -Confirm:$false

    .EXAMPLE
    Stop-VCFAMachineGuestOS -Name 'web01', 'web02' -WaitForCompletion -Confirm:$false

    .EXAMPLE
    # Bypass day-2 policies (needs the rights to call the iaas API directly)
    Get-VCFAMachine -Name 'web01' | Stop-VCFAMachineGuestOS -Route IaasApi -Confirm:$false

    .EXAMPLE
    # The same as a method
    (Get-VCFAMachine -Name 'web01').Shutdown().Wait()
#>
[CmdletBinding(DefaultParameterSetName="ByMachine", SupportsShouldProcess, ConfirmImpact="High")][OutputType([VCFADeploymentRequest], [VCFAIaasRequest], [VCFAMachine])]

    Param (
        [Parameter(Mandatory=$true, ValueFromPipeline=$true, ParameterSetName="ByMachine", Position=0)]
        [VCFAMachine[]]$Machine,

        [Parameter(Mandatory=$true, ParameterSetName="ById")]
        [Alias('MachineId')]
        [ValidateNotNullOrEmpty()]
        [String[]]$Id,

        [Parameter(Mandatory=$true, ParameterSetName="ByName")]
        [ValidateNotNullOrEmpty()]
        [String[]]$Name,

        [Parameter()]
        [VCFAMachineOperationRoute]$Route = 'Auto',

        [Parameter()]
        [Switch]$WaitForCompletion,

        [Parameter()]
        [Int]$CompletionTimeout = 300,

        [Parameter()]
        [Switch]$Force,

        [Parameter()]
        [Object]$Server
    )

    Process {
        foreach ($Target in (Resolve-VCFAMachine -Machine $Machine -Id $Id -Name $Name -Server $Server)) {

            if (-not ($Force.IsPresent -or $PSCmdlet.ShouldProcess($Target.ToString(), 'Shut down guest OS'))) { continue }

            try {
                $Request = $Target.Shutdown($Route)
                Complete-VCFARequest -Request $Request -Wait:$WaitForCompletion -TimeoutSeconds $CompletionTimeout -Target $Target
            }
            catch {
                $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_ -TargetObject $Target))
            }
        }
    }
}
