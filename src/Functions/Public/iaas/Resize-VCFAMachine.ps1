# VCFA-API: POST /iaas/api/machines/{id}/operations/resize
# VCFA-API: GET /deployment/api/deployments/{deploymentId}/resources
# VCFA-API: GET /deployment/api/deployments/{deploymentId}/resources/{resourceId}/actions
# VCFA-API: POST /deployment/api/deployments/{deploymentId}/resources/{resourceId}/requests
function Resize-VCFAMachine {
<#
    .SYNOPSIS
    Resize machines to a CPU and memory size, or to a flavor

    .DESCRIPTION
    A machine that belongs to a deployment is resized through its day-2 Resize action, so day-2
    policies and approvals apply and a VCFADeploymentRequest is returned. The action's input names
    are read from its schema. A machine outside a deployment uses the iaas API. See -Route.

    .PARAMETER Machine
    Machines from Get-VCFAMachine. Accepts pipeline input.

    .PARAMETER Id
    The Id of the machine

    .PARAMETER Name
    The name of the machine

    .PARAMETER CPU
    The number of CPUs

    .PARAMETER Memory
    The memory in MB

    .PARAMETER Flavor
    The flavor (flavor mapping name)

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
    Get-VCFAMachine -Name 'web01' | Resize-VCFAMachine -CPU 4 -Memory 8192 -Confirm:$false

    .EXAMPLE
    Resize-VCFAMachine -Name 'web01' -Flavor 'large' -WaitForCompletion

    .EXAMPLE
    $Machine.Resize(4, 8192).Wait()
    $Machine.Resize('large')
#>
[CmdletBinding(DefaultParameterSetName="SizeByMachine", SupportsShouldProcess, ConfirmImpact='High')][OutputType([VCFADeploymentRequest], [VCFAIaasRequest], [VCFAMachine])]

    Param (
        [Parameter(Mandatory=$true, ValueFromPipeline=$true, ParameterSetName="SizeByMachine")]
        [Parameter(Mandatory=$true, ValueFromPipeline=$true, ParameterSetName="FlavorByMachine")]
        [VCFAMachine[]]$Machine,

        [Parameter(Mandatory=$true, ParameterSetName="SizeById")]
        [Parameter(Mandatory=$true, ParameterSetName="FlavorById")]
        [Alias('MachineId')]
        [ValidateNotNullOrEmpty()]
        [String[]]$Id,

        [Parameter(Mandatory=$true, ParameterSetName="SizeByName")]
        [Parameter(Mandatory=$true, ParameterSetName="FlavorByName")]
        [ValidateNotNullOrEmpty()]
        [String[]]$Name,

        [Parameter(Mandatory=$true, ParameterSetName="SizeByMachine")]
        [Parameter(Mandatory=$true, ParameterSetName="SizeById")]
        [Parameter(Mandatory=$true, ParameterSetName="SizeByName")]
        [ValidateRange(1, 1024)]
        [Int]$CPU,

        [Parameter(Mandatory=$true, ParameterSetName="SizeByMachine")]
        [Parameter(Mandatory=$true, ParameterSetName="SizeById")]
        [Parameter(Mandatory=$true, ParameterSetName="SizeByName")]
        [ValidateRange(1, [Int]::MaxValue)]
        [Int]$Memory,

        [Parameter(Mandatory=$true, ParameterSetName="FlavorByMachine")]
        [Parameter(Mandatory=$true, ParameterSetName="FlavorById")]
        [Parameter(Mandatory=$true, ParameterSetName="FlavorByName")]
        [ValidateNotNullOrEmpty()]
        [String]$Flavor,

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
        $Change = if ($Flavor) { "Resize to flavor $Flavor" } else { "Resize to $CPU CPU, $Memory MB" }

        foreach ($Target in (Resolve-VCFAMachine -Machine $Machine -Id $Id -Name $Name -Server $Server)) {

            if (-not ($Force.IsPresent -or $PSCmdlet.ShouldProcess($Target.ToString(), $Change))) { continue }

            try {
                $Request = if ($Flavor) { $Target.Resize($Flavor, $Route) } else { $Target.Resize($CPU, $Memory, $Route) }
                Complete-VCFARequest -Request $Request -Wait:$WaitForCompletion -TimeoutSeconds $CompletionTimeout -Target $Target
            }
            catch {
                $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_ -TargetObject $Target))
            }
        }
    }
}
