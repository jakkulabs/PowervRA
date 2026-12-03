# ------------------------------------------------------------------------------------------------
# VCFAConnection: a session with one VCF Automation server, and the only place that makes HTTP calls.
#
#   Request()   one HTTP call: headers, TLS options, token refresh, one retry after 401, API errors
#   GetPages()  follows both paging styles the API uses and returns the page envelopes
#   GetItems()  the items of every page (or the single object, for non-list responses)
#
# Objects keep a reference to the connection they came from, so methods on them always go back to
# the right server, even with several servers connected.
# ------------------------------------------------------------------------------------------------

class VCFAConnection {

    [string]$Server
    [string]$User
    [string]$ApiVersion
    [Nullable[datetime]]$TokenExpiresAt
    [bool]$IsConnected
    [bool]$SkipCertificateCheck
    [string]$SslProtocol

    hidden [string]$AccessToken
    hidden [securestring]$RefreshToken

    # --- apiVersion pinned per service, from the info.version of each service's OpenAPI document.
    # --- Services not listed do not take apiVersion. Without it a versioned service answers with its
    # --- default version, so pinning keeps response shapes predictable.
    static [hashtable]$ApiVersions = @{
        '/iaas/api/'            = '2021-07-15'
        '/blueprint/api/'       = '2019-09-12'
        '/content/api/'         = '2019-01-15'
        '/project-service/api/' = '2019-01-15'
    }

    # --- Seconds before expiry at which the access token is renewed
    static [int]$RefreshMarginSeconds = 60

    VCFAConnection([string]$Server, [bool]$SkipCertificateCheck, [string]$SslProtocol) {
        $Url = $Server.Trim().TrimEnd('/')
        if ($Url -notmatch '^https?://') { $Url = "https://$Url" }
        $this.Server = $Url
        $this.SkipCertificateCheck = $SkipCertificateCheck
        $this.SslProtocol = $SslProtocol
    }

    [string] ToString() { return $this.Server }

    # ============================================================================ tokens

    [void] SetTokens([string]$AccessToken, [securestring]$RefreshToken) {
        $this.AccessToken = $AccessToken
        if ($null -ne $RefreshToken) { $this.RefreshToken = $RefreshToken }
        $this.TokenExpiresAt = [VCFAConnection]::ReadTokenExpiry($AccessToken)
        $this.IsConnected = $true
    }

    # --- Read the 'exp' claim of a JWT. Returns $null when the token is not a readable JWT.
    static [Nullable[datetime]] ReadTokenExpiry([string]$Token) {
        try {
            $Payload = $Token.Split('.')[1].Replace('-', '+').Replace('_', '/')
            switch ($Payload.Length % 4) { 2 { $Payload += '==' } 3 { $Payload += '=' } }
            $Claims = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Payload)) | ConvertFrom-Json
            if ($null -eq $Claims.exp) { return $null }
            return [datetime]::SpecifyKind([datetime]'1970-01-01', 'Utc').AddSeconds([double]$Claims.exp)
        }
        catch {
            return $null
        }
    }

    hidden [string] RefreshTokenText() {
        if ($null -eq $this.RefreshToken) { return $null }
        return [System.Net.NetworkCredential]::new('', $this.RefreshToken).Password
    }

    # --- Exchange the refresh token (or API token) for a new access token
    [void] RefreshAccessToken() {
        $Refresh = $this.RefreshTokenText()
        if (-not $Refresh) {
            throw "The session token for $($this.Server) has expired and no refresh token is available. Run Connect-VCFAServer again"
        }
        Write-Verbose -Message "Renewing the access token for $($this.Server)"
        $Params = $this.BaseParams('POST', "$($this.Server)/iaas/api/login")
        $Params.Body = @{ refreshToken = $Refresh } | ConvertTo-Json
        $Response = Invoke-RestMethod @Params
        $this.SetTokens($Response.token, $null)
    }

    hidden [bool] TokenNeedsRefresh() {
        if ($null -eq $this.RefreshToken -or $null -eq $this.TokenExpiresAt) { return $false }
        return [datetime]::UtcNow.AddSeconds([VCFAConnection]::RefreshMarginSeconds) -ge $this.TokenExpiresAt.ToUniversalTime()
    }

    # ============================================================================ HTTP

    hidden [hashtable] BaseParams([string]$Method, [string]$Uri) {
        $Params = @{
            Method  = $Method
            Uri     = $Uri
            Headers = @{ 'Accept' = 'application/json'; 'Content-Type' = 'application/json' }
        }
        if ($this.SkipCertificateCheck) { $Params.SkipCertificateCheck = $true }
        if ($this.SslProtocol -and $this.SslProtocol -ne 'Default') { $Params.SslProtocol = $this.SslProtocol }
        return $Params
    }

    # --- Path and query to a URI. Values in $Query are URL-encoded; arrays become comma-separated lists.
    # --- A query string already in $Path is kept as written.
    [string] BuildUri([string]$Path, [System.Collections.IDictionary]$Query) { return $this.BuildUri($Path, $Query, $true) }

    # --- $PinApiVersion = $false sends no apiVersion (used by Invoke-VCFARestMethod for raw calls)
    [string] BuildUri([string]$Path, [System.Collections.IDictionary]$Query, [bool]$PinApiVersion) {
        $BasePath, $Inline = $Path -split '\?', 2
        $Parts = [System.Collections.Generic.List[string]]::new()
        $Keys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

        if ($Inline) {
            foreach ($Token in $Inline -split '&') {
                if (-not $Token) { continue }
                $Parts.Add($Token)
                [void]$Keys.Add(($Token -split '=', 2)[0])
            }
        }
        if ($Query) {
            foreach ($Key in $Query.Keys) {
                $Value = $Query[$Key]
                if ($null -eq $Value) { continue }
                if ($Value -is [array]) { $Value = $Value -join ',' }
                elseif ($Value -is [bool]) { $Value = "$Value".ToLowerInvariant() }
                $Parts.Add("$Key=$([Uri]::EscapeDataString([string]$Value))")
                [void]$Keys.Add($Key)
            }
        }
        if ($PinApiVersion -and -not $Keys.Contains('apiVersion')) {
            foreach ($Prefix in [VCFAConnection]::ApiVersions.Keys) {
                if ("$BasePath/".StartsWith($Prefix)) { $Parts.Add("apiVersion=$([VCFAConnection]::ApiVersions[$Prefix])") }
            }
        }
        if ($Parts.Count -eq 0) { return $BasePath }
        return "$($BasePath)?$($Parts -join '&')"
    }

    # --- Invoke-RestMethod / Invoke-WebRequest parameters with a current token, for callers that need
    # --- something Send() does not do (downloads, raw web responses, custom headers)
    [hashtable] NewRequestParameters([string]$Method, [string]$PathAndQuery) {
        if (-not $this.IsConnected) {
            throw "The connection to $($this.Server) was closed with Disconnect-VCFAServer. Run Connect-VCFAServer again"
        }
        if ($this.TokenNeedsRefresh()) { $this.RefreshAccessToken() }
        $Params = $this.BaseParams($Method, "$($this.Server)$PathAndQuery")
        $Params.Headers.Authorization = "Bearer $($this.AccessToken)"
        return $Params
    }

    # --- One HTTP call. $PathAndQuery is relative to the server and already built (see BuildUri).
    [object] Send([string]$Method, [string]$PathAndQuery, [object]$Body) {

        if (-not $this.IsConnected) {
            throw "The connection to $($this.Server) was closed with Disconnect-VCFAServer. Run Connect-VCFAServer again"
        }
        if ($this.TokenNeedsRefresh()) { $this.RefreshAccessToken() }

        $Uri = "$($this.Server)$PathAndQuery"
        $Json = $null
        if ($null -ne $Body) {
            if ($Body -is [string]) { $Json = $Body } else { $Json = ConvertTo-Json -InputObject $Body -Depth 32 }
            Write-Debug -Message $Json
        }

        for ($Attempt = 1; $Attempt -le 2; $Attempt++) {

            $Params = $this.BaseParams($Method, $Uri)
            $Params.Headers.Authorization = "Bearer $($this.AccessToken)"
            if ($null -ne $Json) { $Params.Body = $Json }

            Write-Verbose -Message "$Method $Uri"
            try {
                return Invoke-RestMethod @Params
            }
            catch {
                $Failure = $_
                $StatusCode = 0
                if ($Failure.Exception.Response) { $StatusCode = [int]$Failure.Exception.Response.StatusCode }

                if ($StatusCode -eq 401 -and $Attempt -eq 1 -and $null -ne $this.RefreshToken) {
                    $this.RefreshAccessToken()
                    continue
                }

                $ApiMessage = $null
                if ($Failure.ErrorDetails -and $Failure.ErrorDetails.Message) {
                    $ApiMessage = $Failure.ErrorDetails.Message
                    try {
                        $ErrorBody = $ApiMessage | ConvertFrom-Json
                        $Candidates = @(@($ErrorBody.message, (@($ErrorBody.errors) -join "; ")) | Where-Object { $_ })
                        if ($Candidates) { $ApiMessage = $Candidates[0] }
                    }
                    catch { }
                }
                $Text = "VCF Automation returned $StatusCode for $Method $PathAndQuery"
                if ($ApiMessage) { $Text = "$($Text): $ApiMessage" }
                elseif ($StatusCode -eq 0) { $Text = "$($Text): $($Failure.Exception.Message)" }

                throw [VCFAApiException]::new($Text, $StatusCode, $Method, $PathAndQuery, $ApiMessage, $Failure.Exception)
            }
        }
        throw "Unreachable"
    }

    [object] Request([string]$Method, [string]$Path, [System.Collections.IDictionary]$Query, [object]$Body) {
        return $this.Send($Method, $this.BuildUri($Path, $Query), $Body)
    }

    [object] Get([string]$Path) {
        return $this.Request('GET', $Path, $null, $null)
    }

    # --- Every page of a GET, as the API returned them.
    # --- Spring style (deployment, catalog, abx, approval, ...): content + last, next page via page/size.
    # --- OData style (iaas): content + totalElements and no 'last', next page via $skip/$top.
    # --- An explicit page, $top or $skip from the caller is a deliberate limit: only that page is returned.
    [object[]] GetPages([string]$Path, [System.Collections.IDictionary]$Query) { return $this.GetPages($Path, $Query, $true) }

    [object[]] GetPages([string]$Path, [System.Collections.IDictionary]$Query, [bool]$PinApiVersion) {

        $BaseUri = $this.BuildUri($Path, $Query, $PinApiVersion)
        $Explicit = $BaseUri -match '[?&](page|\$top|\$skip)='
        $Pages = [System.Collections.Generic.List[object]]::new()
        $Next = $BaseUri
        $Fetched = 0
        $PageNumber = 0

        while ($true) {
            $Response = $this.Send('GET', $Next, $null)
            $Pages.Add($Response)

            if ($Explicit -or -not [VCFAConnection]::IsPage($Response)) { break }

            $Count = @($Response.content).Count
            $Fetched += $Count
            $PageNumber++
            $Names = $Response.PSObject.Properties.Name

            if ($Names -contains 'last') {
                if ($Response.last -or $Count -eq 0) { break }
                $Next = "$BaseUri$(if ($BaseUri.Contains('?')) { '&' } else { '?' })page=$PageNumber"
                if ($Response.size) { $Next += "&size=$($Response.size)" }
            }
            else {
                if ($Count -eq 0 -or $Fetched -ge [int64]$Response.totalElements) { break }
                $Next = "$BaseUri$(if ($BaseUri.Contains('?')) { '&' } else { '?' })`$skip=$Fetched&`$top=$Count"
            }
        }
        return $Pages.ToArray()
    }

    # --- The items of every page. A response that is not a page is returned as the single item.
    [object[]] GetItems([string]$Path, [System.Collections.IDictionary]$Query) {
        $Items = [System.Collections.Generic.List[object]]::new()
        foreach ($Page in $this.GetPages($Path, $Query)) {
            if ([VCFAConnection]::IsPage($Page)) {
                foreach ($Item in @($Page.content)) { if ($null -ne $Item) { $Items.Add($Item) } }
            }
            elseif ($Page -is [array]) {
                # --- A plain JSON array response (e.g. a list of day-2 actions)
                foreach ($Item in $Page) { if ($null -ne $Item) { $Items.Add($Item) } }
            }
            elseif ($null -ne $Page) {
                $Items.Add($Page)
            }
        }
        return $Items.ToArray()
    }

    static [bool] IsPage([object]$Response) {
        if ($Response -isnot [psobject] -or $null -eq $Response.PSObject.Properties['content']) { return $false }
        $Names = $Response.PSObject.Properties.Name
        return ($Names -contains 'last') -or ($Names -contains 'totalElements')
    }
}
