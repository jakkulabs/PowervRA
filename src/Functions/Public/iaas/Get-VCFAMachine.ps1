# VCFA-API: GET /iaas/api/machines
# VCFA-API: GET /iaas/api/machines/{id}
function Get-VCFAMachine {
<#
    .SYNOPSIS
    Get VCF Automation machines

    .DESCRIPTION
    Get machines from the iaas API as VCFAMachine objects. Every page of results is returned.

    Methods: PowerOn(), PowerOff(), Shutdown(), Reboot(), Reset(), Suspend(), Resize(cpu, memoryMB),
    Resize(flavor), NewSnapshot(name), GetDeployment(), GetProject(), Refresh()

    .PARAMETER Id
    The Id of the machine

    .PARAMETER Name
    The name of the machine. Wildcards (*, ?) are matched on the client.

    .PARAMETER Deployment
    Return the machines of these deployments. Accepts pipeline input.

    .PARAMETER Project
    Return the machines of these projects. Accepts pipeline input.

    .PARAMETER Filter
    An OData $filter expression, e.g. "powerState eq 'OFF'"

    .PARAMETER Server
    The connection to use. Defaults to the default connection; ignored for -Deployment and -Project.

    .OUTPUTS
    VCFAMachine

    .EXAMPLE
    Get-VCFAMachine

    .EXAMPLE
    Get-VCFAMachine -Name 'web*' | Where-Object PowerState -eq Off | Start-VCFAMachine

    .EXAMPLE
    Get-VCFADeployment -Name 'my-app' | Get-VCFAMachine

    .EXAMPLE
    $Machine = Get-VCFAMachine -Name 'web01'
    $Machine.Resize(4, 8192).Wait()
#>
[CmdletBinding(DefaultParameterSetName="Standard")][OutputType([VCFAMachine])]

    Param (
        [Parameter(Mandatory=$true, ValueFromPipeline=$true, ParameterSetName="ById")]
        [Alias('MachineId')]
        [ValidateNotNullOrEmpty()]
        [String[]]$Id,

        [Parameter(Mandatory=$true, ParameterSetName="ByName", Position=0)]
        [ValidateNotNullOrEmpty()]
        [String[]]$Name,

        [Parameter(Mandatory=$true, ValueFromPipeline=$true, ParameterSetName="ByDeployment")]
        [VCFADeployment[]]$Deployment,

        [Parameter(Mandatory=$true, ValueFromPipeline=$true, ParameterSetName="ByProject")]
        [VCFAProject[]]$Project,

        [Parameter(ParameterSetName="Standard")]
        [ValidateNotNullOrEmpty()]
        [String]$Filter,

        [Parameter()]
        [Object]$Server
    )

    Begin {
        if ($PSCmdlet.ParameterSetName -notin 'ByDeployment', 'ByProject') {
            $Connection = Resolve-VCFAConnection -Server $Server
        }
    }

    Process {
        try {
            switch ($PSCmdlet.ParameterSetName) {
                'ById' {
                    foreach ($Item in $Id) {
                        try { [VCFAMachine]::Get($Connection, $Item) }
                        catch { $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_ -TargetObject $Item)) }
                    }
                }
                'ByName' {
                    foreach ($Item in $Name) {
                        if ([WildcardPattern]::ContainsWildcardCharacters($Item)) {
                            [VCFAMachine]::Query($Connection, $null) | Where-Object { $_.Name -like $Item }
                        }
                        else {
                            [VCFAMachine]::Query($Connection, "name eq '$([VCFAObject]::EscapeOData($Item))'")
                        }
                    }
                }
                'ByDeployment' { foreach ($Item in $Deployment) { $Item.GetMachines() } }
                'ByProject'    { foreach ($Item in $Project) { $Item.GetMachines() } }
                'Standard'     { [VCFAMachine]::Query($Connection, $Filter) }
            }
        }
        catch {
            $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_))
        }
    }
}
