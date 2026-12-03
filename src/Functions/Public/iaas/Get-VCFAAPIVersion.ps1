function Get-VCFAAPIVersion {
<#
    .SYNOPSIS
    Retrieve VCFA API version information

    .DESCRIPTION
    Retrieve VCFA API version information

    .OUTPUTS
    System.Management.Automation.PSObject.

    .EXAMPLE
    Get-VCFAAPIVersion

#>
[CmdletBinding()][OutputType('System.Management.Automation.PSObject')]

    Param ()

    try {

        $URI = "/iaas/api/about"
        $Response = Invoke-VCFARestMethod -URI $URI -Method GET

        [pscustomobject] @{

            APIVersion = $Response.latestApiVersion
            SupportedAPIs = $Response.supportedApis.apiversion
        }
    }
    catch [Exception]{

        throw
    }
}