function Resolve-VCFAMachine {
<#
    .SYNOPSIS
    Turn the -Machine / -Id / -Name parameters of a machine command into VCFAMachine objects

    .DESCRIPTION
    -Machine objects are returned as they are. -Id and -Name look the machine up, because whether
    an operation runs as a day-2 action depends on the machine's deploymentId. A name that matches
    no machine writes an error.
#>
[CmdletBinding()][OutputType([VCFAMachine])]

    Param (
        [Parameter()]
        [VCFAMachine[]]$Machine,

        [Parameter()]
        [String[]]$Id,

        [Parameter()]
        [String[]]$Name,

        [Parameter()]
        [Object]$Server
    )

    if ($Machine) { return $Machine }

    $Connection = Resolve-VCFAConnection -Server $Server

    foreach ($Item in $Id) {
        try { [VCFAMachine]::Get($Connection, $Item) }
        catch { $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_ -TargetObject $Item)) }
    }

    foreach ($Item in $Name) {
        $Found = [VCFAMachine]::Query($Connection, "name eq '$([VCFAObject]::EscapeOData($Item))'")
        if (-not $Found) {
            Write-Error -Message "No machine named '$Item' was found on $($Connection.Server)" -TargetObject $Item -Category ObjectNotFound
        }
        $Found
    }
}
