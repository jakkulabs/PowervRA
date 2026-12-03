function Resolve-VCFAConnection {
<#
    .SYNOPSIS
    Resolve the -Server value of a command to a VCFAConnection

    .DESCRIPTION
    Accepts a VCFAConnection, a server name (vcfa01.corp.local) or URL (https://vcfa01.corp.local),
    or nothing, which means the default connection: the most recent Connect-VCFAServer.
#>
[CmdletBinding()][OutputType([VCFAConnection])]

    Param (
        [Parameter()]
        [Object]$Server
    )

    if ($Server -is [VCFAConnection]) {
        return $Server
    }

    if ($null -eq $Server -or ($Server -is [string] -and [string]::IsNullOrWhiteSpace($Server))) {
        if ($null -eq $Script:VCFADefaultConnection) {
            throw "Not connected to a VCF Automation server. Run Connect-VCFAServer first"
        }
        return $Script:VCFADefaultConnection
    }

    $Key = "$Server".Trim().TrimEnd('/')
    if ($Key -notmatch '^https?://') { $Key = "https://$Key" }

    foreach ($Connection in $Script:VCFAConnections) {
        if ($Connection.Server -eq $Key) { return $Connection }
    }
    throw "Not connected to '$Server'. Run Connect-VCFAServer -Server $Server first"
}

function Add-VCFAConnection {
<#
    .SYNOPSIS
    Record a new connection, make it the default unless -NotDefault, and update $DefaultVCFAServer(s)
#>
[CmdletBinding()]

    Param (
        [Parameter(Mandatory=$true)]
        [VCFAConnection]$Connection,

        [Parameter()]
        [Switch]$NotDefault
    )

    $Existing = @($Script:VCFAConnections | Where-Object { $_.Server -eq $Connection.Server })
    foreach ($Item in $Existing) { [void]$Script:VCFAConnections.Remove($Item) }
    $Script:VCFAConnections.Add($Connection)

    if (-not $NotDefault.IsPresent -or $null -eq $Script:VCFADefaultConnection -or $Existing -contains $Script:VCFADefaultConnection) {
        $Script:VCFADefaultConnection = $Connection
    }
    Update-VCFAConnectionVariable
}

function Remove-VCFAConnection {
<#
    .SYNOPSIS
    Forget a connection. If it was the default, the most recent remaining connection becomes the default.
#>
[CmdletBinding()]

    Param (
        [Parameter(Mandatory=$true)]
        [VCFAConnection]$Connection
    )

    $Connection.IsConnected = $false
    [void]$Script:VCFAConnections.Remove($Connection)

    if ($Script:VCFADefaultConnection -eq $Connection) {
        $Script:VCFADefaultConnection = if ($Script:VCFAConnections.Count) { $Script:VCFAConnections[-1] } else { $null }
    }
    Update-VCFAConnectionVariable
}

function Update-VCFAConnectionVariable {
    # --- PowerCLI exposes $DefaultVIServer / $DefaultVIServers; these are the PowerVCFA equivalents
    Set-Variable -Name DefaultVCFAServer -Scope Global -Value $Script:VCFADefaultConnection -Force
    Set-Variable -Name DefaultVCFAServers -Scope Global -Value ([VCFAConnection[]]$Script:VCFAConnections.ToArray()) -Force
}
