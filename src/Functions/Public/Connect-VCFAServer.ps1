function Connect-VCFAServer {
<#
    .SYNOPSIS
    Connect to a VCF Automation server

    .DESCRIPTION
    Log in to a VCF Automation server and return a VCFAConnection.

    Several servers can be connected at once. The most recent connection is the default (unless
    -NotDefault is used) and is available as $DefaultVCFAServer; all connections are in
    $DefaultVCFAServers, as with PowerCLI's $DefaultVIServer(s). Commands take -Server to choose one.

    The access token is renewed automatically from the refresh token (or API token) before it expires.

    .PARAMETER Server
    Server name or URL, e.g. vcfa01.corp.local

    .PARAMETER Credential
    Credential to log in with. For domain accounts use username@domain, not DOMAIN\username.
    A username without a domain logs in to the 'System Domain' (local accounts).

    .PARAMETER Username
    Username to log in with (with -Password)

    .PARAMETER Password
    Password to log in with (with -Username)

    .PARAMETER APIToken
    An API (refresh) token generated in VCF Automation

    .PARAMETER SkipCertificateCheck
    Do not validate the server's certificate (self-signed lab certificates)

    .PARAMETER SslProtocol
    Restrict the TLS version, e.g. Tls12

    .PARAMETER NotDefault
    Do not make this connection the default

    .OUTPUTS
    VCFAConnection

    .EXAMPLE
    Connect-VCFAServer -Server vcfa01.corp.local -Credential (Get-Credential)

    .EXAMPLE
    $Token = Read-Host -Prompt 'API token' -AsSecureString
    Connect-VCFAServer -Server vcfa01.corp.local -APIToken $Token -SkipCertificateCheck

    .EXAMPLE
    # Two servers. Commands use the default ($DefaultVCFAServer) unless -Server is given.
    $Prod = Connect-VCFAServer -Server vcfa-prod.corp.local -Credential $Cred
    $Lab  = Connect-VCFAServer -Server vcfa-lab.corp.local -Credential $Cred -NotDefault
    Get-VCFADeployment -Server $Lab
#>
[CmdletBinding(DefaultParameterSetName="Credential")][OutputType([VCFAConnection])]

    Param (
        [Parameter(Mandatory=$true, Position=0)]
        [ValidateNotNullOrEmpty()]
        [String]$Server,

        [Parameter(Mandatory=$true, ParameterSetName="Credential")]
        [ValidateNotNull()]
        [PSCredential]$Credential,

        [Parameter(Mandatory=$true, ParameterSetName="Username")]
        [ValidateNotNullOrEmpty()]
        [String]$Username,

        [Parameter(Mandatory=$true, ParameterSetName="Username")]
        [ValidateNotNull()]
        [SecureString]$Password,

        [Parameter(Mandatory=$true, ParameterSetName="APIToken")]
        [ValidateNotNull()]
        [SecureString]$APIToken,

        [Parameter()]
        [Alias('IgnoreCertRequirements')]
        [Switch]$SkipCertificateCheck,

        [Parameter()]
        [ValidateSet('Default', 'Tls12', 'Tls13')]
        [String]$SslProtocol = 'Default',

        [Parameter()]
        [Switch]$NotDefault
    )

    $Connection = [VCFAConnection]::new($Server, $SkipCertificateCheck.IsPresent, $SslProtocol)

    try {
        if ($PSCmdlet.ParameterSetName -eq 'APIToken') {
            # --- An API token is a refresh token: exchange it for an access token
            $RefreshToken = $APIToken
        }
        else {
            if ($PSCmdlet.ParameterSetName -eq 'Username') {
                $Credential = [PSCredential]::new($Username, $Password)
            }
            $LoginName = $Credential.UserName
            if ($LoginName -match '\\') {
                throw "The username format DOMAIN\username is not supported by the VCF Automation API. Use username@domain instead"
            }

            # --- Identity service login returns a refresh token
            if ($LoginName -match '@') {
                $Domain = $LoginName.Split('@')[-1]
                $User = $LoginName.Substring(0, $LoginName.LastIndexOf('@'))
            }
            else {
                $Domain = 'System Domain'
                $User = $LoginName
            }
            $Body = @{ username = $User; password = $Credential.GetNetworkCredential().Password; domain = $Domain }

            $Params = $Connection.BaseParams('POST', "$($Connection.Server)/csp/gateway/am/api/login?access_token")
            $Params.Body = $Body | ConvertTo-Json
            try {
                $Login = Invoke-RestMethod @Params
            }
            catch {
                # --- Some identity sources expect the full UPN as the username
                if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 400 -and $User -ne $LoginName) {
                    $Body.username = $LoginName
                    $Params.Body = $Body | ConvertTo-Json
                    $Login = Invoke-RestMethod @Params
                }
                else {
                    throw
                }
            }
            $RefreshToken = ConvertTo-SecureString -String $Login.refresh_token -AsPlainText -Force
            $Connection.User = $LoginName
        }

        # --- Exchange the refresh token for an iaas bearer token, accepted by every service
        $Connection.SetTokens($null, $RefreshToken)
        $Connection.RefreshAccessToken()
    }
    catch {
        $PSCmdlet.ThrowTerminatingError((ConvertTo-VCFAErrorRecord -ErrorRecord $_ -TargetObject $Server))
    }

    try {
        $Connection.ApiVersion = $Connection.Get('/iaas/api/about').latestApiVersion
    }
    catch {
        Write-Warning -Message "Connected, but could not read the API version from $($Connection.Server)/iaas/api/about"
    }

    Add-VCFAConnection -Connection $Connection -NotDefault:$NotDefault
    $Connection
}
