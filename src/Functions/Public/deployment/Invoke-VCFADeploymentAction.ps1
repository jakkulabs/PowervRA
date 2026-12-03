# VCFA-API: POST /deployment/api/deployments/{deploymentId}/requests
# VCFA-API: POST /deployment/api/deployments/{deploymentId}/resources/{resourceId}/requests
function Invoke-VCFADeploymentAction {
<#
    .SYNOPSIS
    Run a day-2 action on deployments or deployment resources

    .DESCRIPTION
    Submits a day-2 action request through Service Broker, so day-2 policies and approvals apply.
    The action is looked up on the target first, so a mistyped id fails with a clear message.
    Press Tab after -ActionId to complete ids when -Deployment or -Resource is a variable.

    .PARAMETER Deployment
    Deployments from Get-VCFADeployment

    .PARAMETER Resource
    Resources from Get-VCFADeploymentResource

    .PARAMETER Action
    Actions from Get-VCFADeploymentAction. They already know their target.

    .PARAMETER ActionId
    The action to run, e.g. Deployment.PowerOff, Deployment.ChangeLease, Cloud.vSphere.Machine.Resize

    .PARAMETER Inputs
    Action inputs. An action's InputSchema property lists them.

    .PARAMETER Reason
    Reason for the request, shown in the request history and to approvers

    .PARAMETER WaitForCompletion
    Wait for the request to finish and return the final request

    .PARAMETER CompletionTimeout
    Seconds to wait with -WaitForCompletion. Default 600.

    .PARAMETER Force
    Do not ask for confirmation

    .OUTPUTS
    VCFADeploymentRequest

    .EXAMPLE
    Get-VCFADeployment -Name 'my-app' | Invoke-VCFADeploymentAction -ActionId Deployment.PowerOff -Confirm:$false

    .EXAMPLE
    Invoke-VCFADeploymentAction -Deployment $Deployment -ActionId Deployment.ChangeLease -Inputs @{ Lease = 30 } -Reason 'Extended' -WaitForCompletion

    .EXAMPLE
    # The same as methods
    $Deployment.InvokeAction('Deployment.ChangeLease', @{ Lease = 30 }, 'Extended').Wait()
#>
[CmdletBinding(DefaultParameterSetName="ByDeployment", SupportsShouldProcess, ConfirmImpact='High')][OutputType([VCFADeploymentRequest])]

    Param (
        [Parameter(Mandatory=$true, ValueFromPipeline=$true, ParameterSetName="ByDeployment")]
        [VCFADeployment[]]$Deployment,

        [Parameter(Mandatory=$true, ValueFromPipeline=$true, ParameterSetName="ByResource")]
        [VCFADeploymentResource[]]$Resource,

        [Parameter(Mandatory=$true, ValueFromPipeline=$true, ParameterSetName="ByAction")]
        [VCFADeploymentAction[]]$Action,

        [Parameter(Mandatory=$true, Position=0, ParameterSetName="ByDeployment")]
        [Parameter(Mandatory=$true, Position=0, ParameterSetName="ByResource")]
        [ValidateNotNullOrEmpty()]
        [String]$ActionId,

        [Parameter()]
        [Hashtable]$Inputs = @{},

        [Parameter()]
        [String]$Reason,

        [Parameter()]
        [Switch]$WaitForCompletion,

        [Parameter()]
        [Int]$CompletionTimeout = 600,

        [Parameter()]
        [Switch]$Force
    )

    Process {
        $Targets = switch ($PSCmdlet.ParameterSetName) {
            'ByDeployment' { $Deployment }
            'ByResource'   { $Resource }
            'ByAction'     { $Action }
        }

        foreach ($Target in $Targets) {
            try {
                $Item = if ($Target -is [VCFADeploymentAction]) { $Target } else { $Target.GetAction($ActionId) }
                $Description = if ($Item.TargetResourceId) { "resource $($Item.TargetResourceId)" } else { "deployment $($Target)" }

                if (-not ($Force.IsPresent -or $PSCmdlet.ShouldProcess($Description, "Run action $($Item.Id)"))) { continue }

                $Request = $Item.Invoke($Inputs, $Reason)
                Complete-VCFARequest -Request $Request -Wait:$WaitForCompletion -TimeoutSeconds $CompletionTimeout
            }
            catch {
                $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_ -TargetObject $Target))
            }
        }
    }
}
