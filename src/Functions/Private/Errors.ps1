function ConvertTo-VCFAErrorRecord {
<#
    .SYNOPSIS
    Turn an error from a class method into a clean ErrorRecord for a cmdlet to write

    .DESCRIPTION
    PowerShell wraps exceptions thrown inside class methods in MethodInvocationException
    ("Exception calling "PowerOff" with "0" argument(s): ..."). Cmdlets unwrap them so users see the
    API's message, can catch [VCFAApiException], and get a useful ErrorId and category.

    .EXAMPLE
    try { $Machine.PowerOff() } catch { $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord -ErrorRecord $_ -TargetObject $Machine)) }
#>
[CmdletBinding()][OutputType([System.Management.Automation.ErrorRecord])]

    Param (
        [Parameter(Mandatory=$true)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord,

        [Parameter()]
        [Object]$TargetObject
    )

    $Exception = $ErrorRecord.Exception
    while ($Exception -is [System.Management.Automation.MethodInvocationException] -and $Exception.InnerException) {
        $Exception = $Exception.InnerException
    }
    if ($Exception -is [System.Management.Automation.RuntimeException] -and $Exception.InnerException -is [VCFAApiException]) {
        $Exception = $Exception.InnerException
    }

    if ($Exception -is [VCFAApiException]) {
        $Category = switch ($Exception.StatusCode) {
            400 { 'InvalidArgument' }
            401 { 'AuthenticationError' }
            403 { 'PermissionDenied' }
            404 { 'ObjectNotFound' }
            409 { 'ResourceExists' }
            default { 'InvalidOperation' }
        }
        $ErrorId = "VCFA.Api.$($Exception.StatusCode)"
    }
    else {
        $Category = $ErrorRecord.CategoryInfo.Category
        $ErrorId = $ErrorRecord.FullyQualifiedErrorId
    }

    if ($null -eq $TargetObject) { $TargetObject = $ErrorRecord.TargetObject }
    [System.Management.Automation.ErrorRecord]::new($Exception, $ErrorId, $Category, $TargetObject)
}

function Complete-VCFARequest {
<#
    .SYNOPSIS
    Shared -WaitForCompletion behaviour for commands that start a request

    .DESCRIPTION
    Without -Wait the request is returned. With -Wait the request is waited for; when it succeeds the
    refreshed target object is returned (or the request, if there is no target). When it does not
    succeed an error is written and the request is returned so the caller can inspect it.
#>
[CmdletBinding()]

    Param (
        [Parameter(Mandatory=$true)]
        [VCFARequest]$Request,

        [Parameter()]
        [Switch]$Wait,

        [Parameter()]
        [Int]$TimeoutSeconds = 600,

        [Parameter()]
        [VCFAObject]$Target
    )

    if (-not $Wait.IsPresent) { return $Request }

    $null = $Request.Wait($TimeoutSeconds)

    if ($Request.IsSuccessful()) {
        if ($Target) { return $Target.Refresh() }
        return $Request
    }

    if ($Request.IsComplete()) {
        Write-Error -Message "Request $($Request.Id) ended $($Request.State): $($Request.Message)" -TargetObject $Request -ErrorId 'VCFA.RequestFailed' -Category OperationStopped
    }
    else {
        Write-Warning -Message "Request $($Request.Id) was still $($Request.State) after $TimeoutSeconds seconds. Use Wait-VCFARequest to keep waiting"
    }
    $Request
}
