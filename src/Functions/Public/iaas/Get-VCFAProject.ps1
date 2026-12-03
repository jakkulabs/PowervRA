# VCFA-API: GET /iaas/api/projects
# VCFA-API: GET /iaas/api/projects/{id}
function Get-VCFAProject {
<#
    .SYNOPSIS
    Get VCF Automation projects

    .DESCRIPTION
    Get projects as VCFAProject objects.
    Methods: GetDeployments(), GetMachines(), Refresh()

    .PARAMETER Id
    The Id of the project

    .PARAMETER Name
    The name of the project. Wildcards (*, ?) are matched on the client.

    .PARAMETER Server
    The connection to use. Defaults to the default connection.

    .OUTPUTS
    VCFAProject

    .EXAMPLE
    Get-VCFAProject

    .EXAMPLE
    Get-VCFAProject -Name 'Engineering'

    .EXAMPLE
    (Get-VCFAProject -Name 'Engineering').GetDeployments()
#>
[CmdletBinding(DefaultParameterSetName="Standard")][OutputType([VCFAProject])]

    Param (
        [Parameter(Mandatory=$true, ValueFromPipeline=$true, ParameterSetName="ById")]
        [Alias('ProjectId')]
        [ValidateNotNullOrEmpty()]
        [String[]]$Id,

        [Parameter(Mandatory=$true, ParameterSetName="ByName", Position=0)]
        [ValidateNotNullOrEmpty()]
        [String[]]$Name,

        [Parameter()]
        [Object]$Server
    )

    Begin {
        $Connection = Resolve-VCFAConnection -Server $Server
    }

    Process {
        try {
            switch ($PSCmdlet.ParameterSetName) {
                'ById' {
                    foreach ($Item in $Id) {
                        try { [VCFAProject]::Get($Connection, $Item) }
                        catch { $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_ -TargetObject $Item)) }
                    }
                }
                'ByName' {
                    foreach ($Item in $Name) {
                        if ([WildcardPattern]::ContainsWildcardCharacters($Item)) {
                            [VCFAProject]::Query($Connection, $null) | Where-Object { $_.Name -like $Item }
                        }
                        else {
                            [VCFAProject]::Query($Connection, "name eq '$([VCFAObject]::EscapeOData($Item))'")
                        }
                    }
                }
                'Standard' {
                    [VCFAProject]::Query($Connection, $null)
                }
            }
        }
        catch {
            $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_))
        }
    }
}
