function Disconnect-VCFAServer {
<#
    .SYNOPSIS
    Disconnect from VCF Automation servers

    .DESCRIPTION
    Close connections and forget their tokens. Objects retrieved through a closed connection can no
    longer call the server. If the default connection is closed, the most recent remaining connection
    becomes the default.

    .PARAMETER Server
    The connections to close: VCFAConnection objects or server names. Defaults to the default connection.

    .PARAMETER All
    Close every connection

    .EXAMPLE
    Disconnect-VCFAServer

    .EXAMPLE
    $DefaultVCFAServers | Disconnect-VCFAServer -Confirm:$false

    .EXAMPLE
    Disconnect-VCFAServer -All -Confirm:$false
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact="High", DefaultParameterSetName="Server")]

    Param (
        [Parameter(ParameterSetName="Server", ValueFromPipeline=$true, Position=0)]
        [Object[]]$Server,

        [Parameter(Mandatory=$true, ParameterSetName="All")]
        [Switch]$All
    )

    Process {

        $Targets = if ($All.IsPresent) {
            @($Script:VCFAConnections)
        }
        elseif ($Server) {
            foreach ($Item in $Server) { Resolve-VCFAConnection -Server $Item }
        }
        else {
            Resolve-VCFAConnection
        }

        foreach ($Connection in $Targets) {
            if ($PSCmdlet.ShouldProcess($Connection.Server, 'Disconnect')) {
                Remove-VCFAConnection -Connection $Connection
            }
        }
    }
}
