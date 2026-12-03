# VCFA-API: GET /deployment/api/deployments
# VCFA-API: GET /deployment/api/deployments/{deploymentId}
function Get-VCFADeployment {
<#
    .SYNOPSIS
    Get VCF Automation deployments

    .DESCRIPTION
    Get deployments as VCFADeployment objects. Every page of results is returned.

    Methods: GetResources(), GetMachines(), GetProject(), GetRequests(), GetActions(), GetAction(id),
    InvokeAction(id[, inputs[, reason]]), PowerOn(), PowerOff(), Delete(), Refresh()

    .PARAMETER Id
    The Id of the deployment

    .PARAMETER Name
    The name of the deployment. Wildcards (*, ?) are matched on the client.

    .PARAMETER Project
    Return the deployments of these projects. Accepts pipeline input.

    .PARAMETER ProjectId
    Return the deployments of these projects

    .PARAMETER Status
    Only deployments with these statuses, e.g. CREATE_FAILED, UPDATE_SUCCESSFUL

    .PARAMETER Search
    Free-text search across name, description and other fields

    .PARAMETER Server
    The connection to use. Defaults to the default connection; ignored for -Project.

    .OUTPUTS
    VCFADeployment

    .EXAMPLE
    Get-VCFADeployment

    .EXAMPLE
    Get-VCFADeployment -Name 'my-app'

    .EXAMPLE
    Get-VCFADeployment -Status CREATE_FAILED | Remove-VCFADeployment

    .EXAMPLE
    Get-VCFAProject -Name 'Engineering' | Get-VCFADeployment

    .EXAMPLE
    (Get-VCFADeployment -Name 'my-app').PowerOff().Wait()
#>
[CmdletBinding(DefaultParameterSetName="Standard")][OutputType([VCFADeployment])]

    Param (
        [Parameter(Mandatory=$true, ValueFromPipeline=$true, ParameterSetName="ById")]
        [Alias('DeploymentId')]
        [ValidateNotNullOrEmpty()]
        [String[]]$Id,

        [Parameter(Mandatory=$true, ParameterSetName="ByName", Position=0)]
        [ValidateNotNullOrEmpty()]
        [String[]]$Name,

        [Parameter(Mandatory=$true, ValueFromPipeline=$true, ParameterSetName="ByProject")]
        [VCFAProject[]]$Project,

        [Parameter(ParameterSetName="Standard")]
        [ValidateNotNullOrEmpty()]
        [String[]]$ProjectId,

        [Parameter(ParameterSetName="Standard")]
        [Parameter(ParameterSetName="ByProject")]
        [ValidateNotNullOrEmpty()]
        [String[]]$Status,

        [Parameter(ParameterSetName="Standard")]
        [ValidateNotNullOrEmpty()]
        [String]$Search,

        [Parameter()]
        [Object]$Server
    )

    Begin {
        if ($PSCmdlet.ParameterSetName -ne 'ByProject') {
            $Connection = Resolve-VCFAConnection -Server $Server
        }
    }

    Process {
        try {
            switch ($PSCmdlet.ParameterSetName) {
                'ById' {
                    foreach ($Item in $Id) {
                        try { [VCFADeployment]::Get($Connection, $Item) }
                        catch { $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_ -TargetObject $Item)) }
                    }
                }
                'ByName' {
                    foreach ($Item in $Name) {
                        if ([WildcardPattern]::ContainsWildcardCharacters($Item)) {
                            [VCFADeployment]::Query($Connection, $null) | Where-Object { $_.Name -like $Item }
                        }
                        else {
                            [VCFADeployment]::Query($Connection, @{ '$filter' = "name eq '$([VCFAObject]::EscapeOData($Item))'" })
                        }
                    }
                }
                'ByProject' {
                    foreach ($Item in $Project) {
                        $Query = @{ projects = $Item.Id }
                        if ($Status) { $Query.status = $Status }
                        [VCFADeployment]::Query($Item.Connection, $Query)
                    }
                }
                'Standard' {
                    $Query = @{}
                    if ($ProjectId) { $Query.projects = $ProjectId }
                    if ($Status) { $Query.status = $Status }
                    if ($Search) { $Query.search = $Search }
                    [VCFADeployment]::Query($Connection, $Query)
                }
            }
        }
        catch {
            $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_))
        }
    }
}
