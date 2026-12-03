function Invoke-VCFARestMethod {
<#
    .SYNOPSIS
    Call any VCF Automation API endpoint

    .DESCRIPTION
    Sends a request with the connection's token and returns the response as the API sent it.
    Use it for endpoints that do not have a PowerVCFA command yet, like Get-View in PowerCLI.

    For GET requests every page is fetched and each page envelope is returned, so read the items
    from .content. Both paging styles the API uses are followed. An explicit page, $top or $skip in
    the URI returns just that page.

    .PARAMETER Method
    HTTP method: GET, POST, PUT, PATCH, DELETE

    .PARAMETER URI
    Path relative to the server, with any query string, e.g. /iaas/api/about

    .PARAMETER Body
    Request body: a JSON string, or an object which is converted to JSON

    .PARAMETER Headers
    Custom headers. They replace the default headers, so include Authorization yourself.

    .PARAMETER OutFile
    Save the response to a file

    .PARAMETER WebRequest
    Return the raw web response (Invoke-WebRequest) instead of parsed content

    .PARAMETER ApiVersion
    Add apiVersion=<value> to the request. By default none is added; PowerVCFA commands pin their own.

    .PARAMETER Server
    The connection to use. Defaults to the default connection.

    .EXAMPLE
    Invoke-VCFARestMethod -Method GET -URI '/iaas/api/about'

    .EXAMPLE
    (Invoke-VCFARestMethod -Method GET -URI '/iaas/api/zones').content

    .EXAMPLE
    Invoke-VCFARestMethod -Method POST -URI '/relocation/onboarding/plan' -Body @{ name = 'Plan1'; endpointId = $EndpointId; projectId = $ProjectId }
#>
[CmdletBinding(DefaultParameterSetName="Standard")][OutputType([psobject])]

    Param (
        [Parameter(Mandatory=$true, Position=0)]
        [ValidateSet("GET", "PATCH", "POST", "PUT", "DELETE")]
        [String]$Method,

        [Parameter(Mandatory=$true, Position=1)]
        [ValidateNotNullOrEmpty()]
        [String]$URI,

        [Parameter()]
        [Object]$Body,

        [Parameter()]
        [System.Collections.IDictionary]$Headers,

        [Parameter(ParameterSetName="OutFile")]
        [ValidateNotNullOrEmpty()]
        [String]$OutFile,

        [Parameter(ParameterSetName="WebRequest")]
        [Switch]$WebRequest,

        [Parameter()]
        [String]$ApiVersion,

        [Parameter()]
        [Object]$Server
    )

    try {
        $Connection = Resolve-VCFAConnection -Server $Server

        $Query = @{}
        if ($ApiVersion) { $Query.apiVersion = $ApiVersion }
        $PathAndQuery = $Connection.BuildUri($URI, $Query, $false)

        # --- Anything Send() does not do: build the call here with a current token
        if ($OutFile -or $WebRequest.IsPresent -or $Headers) {
            $Params = $Connection.NewRequestParameters($Method, $PathAndQuery)
            if ($Headers) { $Params.Headers = $Headers }
            if ($PSBoundParameters.ContainsKey('Body')) {
                $Params.Body = if ($Body -is [string]) { $Body } else { ConvertTo-Json -InputObject $Body -Depth 32 }
            }
            if ($OutFile) { $Params.OutFile = $OutFile }
            if ($WebRequest.IsPresent) { return Invoke-WebRequest @Params }
            return Invoke-RestMethod @Params
        }

        if ($Method -eq 'GET') {
            return $Connection.GetPages($PathAndQuery, $null, $false)
        }
        return $Connection.Send($Method, $PathAndQuery, $Body)
    }
    catch {
        $PSCmdlet.ThrowTerminatingError((ConvertTo-VCFAErrorRecord -ErrorRecord $_ -TargetObject $URI))
    }
}
