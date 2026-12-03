<#
    Offline unit tests for PowerVCFA. Invoke-RestMethod is mocked inside the module: no server needed.

    Run:  Invoke-Pester -Path ./tests/Unit -Output Detailed      (Pester 5, PowerShell 7.4+)

    Note: mocks bind -Uri as [System.Uri]. Use $Uri.OriginalString to see the encoded form,
    because Uri.ToString() decodes %20 back to spaces.
#>

BeforeAll {
    $ModulePath = if ($env:POWERVCFA_TEST_MANIFEST) { $env:POWERVCFA_TEST_MANIFEST } else { "$PSScriptRoot/../../src/PowerVCFA.psd1" }
    Get-Module PowerVCFA | Remove-Module -Force
    Import-Module $ModulePath -Force

    if (-not ('PowerVCFATest.HttpException' -as [type])) {
        Add-Type -TypeDefinition @'
namespace PowerVCFATest {
    public class HttpException : System.Exception {
        public object Response;
        public HttpException(string message, int statusCode) : base(message) {
            System.Collections.Hashtable r = new System.Collections.Hashtable();
            this.Response = new System.Management.Automation.PSObject();
            ((System.Management.Automation.PSObject)this.Response).Properties.Add(new System.Management.Automation.PSNoteProperty("StatusCode", statusCode));
        }
    }
}
'@
    }

    # --- An ErrorRecord shaped like the one Invoke-RestMethod throws for an HTTP error
    function New-HttpError([int]$StatusCode, [string]$Body) {
        $Exception = [PowerVCFATest.HttpException]::new("Response status code $StatusCode", $StatusCode)
        $Record = [System.Management.Automation.ErrorRecord]::new($Exception, 'WebCmdletWebResponseException', 'InvalidOperation', $null)
        if ($Body) { $Record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($Body) }
        $Record
    }

    function New-TestJwt([datetime]$Expires) {
        $Exp = [int64]($Expires.ToUniversalTime() - [datetime]::SpecifyKind([datetime]'1970-01-01', 'Utc')).TotalSeconds
        $Payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("{`"exp`":$Exp}")).TrimEnd('=').Replace('+', '-').Replace('/', '_')
        "eyJhbGciOiJub25lIn0.$Payload.sig"
    }

    function Connect-TestServer {
        param([string]$Server = 'vcfa.test', [datetime]$Expires = (Get-Date).AddHours(8), [switch]$NotDefault)
        $Token = New-TestJwt -Expires $Expires
        InModuleScope PowerVCFA -Parameters @{ Server = $Server; Token = $Token; NotDefault = $NotDefault.IsPresent } {
            param($Server, $Token, $NotDefault)
            $Connection = [VCFAConnection]::new($Server, $false, 'Default')
            $Connection.SetTokens($Token, (ConvertTo-SecureString -String 'refresh-1' -AsPlainText -Force))
            Add-VCFAConnection -Connection $Connection -NotDefault:$NotDefault
            $Connection
        }
    }

    function Reset-TestConnections {
        InModuleScope PowerVCFA { $Script:VCFAConnections.Clear(); $Script:VCFADefaultConnection = $null; Update-VCFAConnectionVariable }
    }

    function New-TestObject([string]$Type, [hashtable]$Data) {
        $Connection = InModuleScope PowerVCFA { $Script:VCFADefaultConnection }
        ($Type -as [type])::new([pscustomobject]$Data, $Connection)
    }
}

AfterAll {
    Get-Module PowerVCFA | Remove-Module -Force
}

# ================================================================================================
Describe 'VCFAConnection: paging, versions, encoding' {

    BeforeEach { Reset-TestConnections; $Script:Connection = Connect-TestServer }

    It 'follows iaas (OData) paging with totalElements and $skip' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA {
            if ($Uri.OriginalString -match '\$skip=2') { return [pscustomobject]@{ content = @(@{ id = 'c' }); totalElements = 3; numberOfElements = 1 } }
            [pscustomobject]@{ content = @(@{ id = 'a' }, @{ id = 'b' }); totalElements = 3; numberOfElements = 2 }
        }

        $Items = $Script:Connection.GetItems('/iaas/api/machines', $null)

        $Items.Count | Should -Be 3
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 2 -Exactly
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Uri.OriginalString -match '\$skip=2&\$top=2' }
    }

    It 'follows Spring paging with last and page' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA {
            if ($Uri.OriginalString -match 'page=1') { return [pscustomobject]@{ content = @(@{ id = 'b' }); last = $true; size = 1 } }
            [pscustomobject]@{ content = @(@{ id = 'a' }); last = $false; size = 1 }
        }

        $Items = $Script:Connection.GetItems('/deployment/api/deployments', $null)

        $Items.id | Should -Be @('a', 'b')
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Uri.OriginalString -match 'page=1&size=1' }
    }

    It 'returns one page when the caller sets $top' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ content = @(@{ id = 'a' }); totalElements = 50; numberOfElements = 1 } }

        $null = $Script:Connection.GetItems('/iaas/api/machines?$top=1', $null)

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly
    }

    It 'pins apiVersion for iaas, not for the deployment API' {
        $Script:Connection.BuildUri('/iaas/api/machines/m1', $null) | Should -Be '/iaas/api/machines/m1?apiVersion=2021-07-15'
        $Script:Connection.BuildUri('/deployment/api/deployments/d1', $null) | Should -Be '/deployment/api/deployments/d1'
    }

    It 'URL-encodes query values and joins arrays' {
        $Script:Connection.BuildUri('/deployment/api/deployments', @{ search = 'a b'; projects = @('p1', 'p2') }) |
            Should -Match '^/deployment/api/deployments\?(?=.*search=a%20b)(?=.*projects=p1%2Cp2)'
    }
}

Describe 'VCFAConnection: tokens and errors' {

    BeforeEach { Reset-TestConnections }

    It 'renews a token that is about to expire before sending the request' {
        $Connection = Connect-TestServer -Expires (Get-Date).AddSeconds(10)
        $NewToken = New-TestJwt -Expires (Get-Date).AddHours(8)
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.OriginalString -like '*/iaas/api/login' } { [pscustomobject]@{ token = $NewToken } }
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ id = 'x' } }

        $null = $Connection.Get('/iaas/api/about')

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Uri.OriginalString -like '*/iaas/api/login' -and $Body -match 'refresh-1' }
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Headers.Authorization -eq "Bearer $NewToken" }
    }

    It 'renews the token and retries once after a 401' {
        $Connection = Connect-TestServer
        $Script:Calls = 0
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.OriginalString -like '*/iaas/api/login' } { [pscustomobject]@{ token = 'new-token' } }
        Mock Invoke-RestMethod -ModuleName PowerVCFA {
            $Script:Calls++
            if ($Script:Calls -eq 1) { throw (New-HttpError -StatusCode 401) }
            [pscustomobject]@{ id = 'x' }
        }

        $Result = $Connection.Get('/iaas/api/about')

        $Result.id | Should -Be 'x'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Uri.OriginalString -like '*/iaas/api/login' }
    }

    It 'turns API errors into VCFAApiException with the server message' {
        Connect-TestServer | Out-Null
        Mock Invoke-RestMethod -ModuleName PowerVCFA { throw (New-HttpError -StatusCode 404 -Body '{"message":"Machine with id m9 not found"}') }

        Get-VCFAMachine -Id 'm9' -ErrorVariable Problems -ErrorAction SilentlyContinue

        # --- -ErrorVariable also collects the exception the cmdlet caught internally (a PowerShell
        # --- quirk); the record the cmdlet wrote is the last one
        $Written = $Problems[-1]
        $Written.Exception.GetType().Name | Should -Be 'VCFAApiException'
        $Written.Exception.StatusCode | Should -Be 404
        $Written.Exception.Message | Should -Match 'Machine with id m9 not found'
        $Written.CategoryInfo.Category | Should -Be 'ObjectNotFound'
        $Written.FullyQualifiedErrorId | Should -BeLike 'VCFA.Api.404*'
    }
}

Describe 'Connections (PowerCLI-style)' {

    BeforeEach { Reset-TestConnections }

    It 'makes the newest connection the default and publishes $DefaultVCFAServer(s)' {
        Connect-TestServer -Server 'a.test' | Out-Null
        Connect-TestServer -Server 'b.test' | Out-Null

        $global:DefaultVCFAServer.Server | Should -Be 'https://b.test'
        $global:DefaultVCFAServers.Count | Should -Be 2
    }

    It 'keeps the default with -NotDefault' {
        Connect-TestServer -Server 'a.test' | Out-Null
        Connect-TestServer -Server 'b.test' -NotDefault | Out-Null

        $global:DefaultVCFAServer.Server | Should -Be 'https://a.test'
    }

    It 'routes -Server by name' {
        Connect-TestServer -Server 'a.test' | Out-Null
        Connect-TestServer -Server 'b.test' | Out-Null
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ content = @(); totalElements = 0 } }

        $null = Get-VCFAMachine -Server 'a.test'

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Uri.OriginalString -like 'https://a.test/*' }
    }

    It 'falls back to the newest remaining connection after a disconnect, and closes the old one' {
        $A = Connect-TestServer -Server 'a.test'
        $B = Connect-TestServer -Server 'b.test'

        Disconnect-VCFAServer -Confirm:$false

        $global:DefaultVCFAServer.Server | Should -Be 'https://a.test'
        $B.IsConnected | Should -BeFalse
        { $B.Get('/iaas/api/about') } | Should -Throw '*Disconnect-VCFAServer*'
    }
}

# ================================================================================================
Describe 'Classes' {

    BeforeEach {
        Reset-TestConnections
        Connect-TestServer | Out-Null
        Mock Start-Sleep -ModuleName PowerVCFA { }
    }

    It 'are usable by name outside the module (type accelerators)' {
        [VCFAMachine].Name | Should -Be 'VCFAMachine'
        [VCFADeployment].BaseType.Name | Should -Be 'VCFAObject'
        [VCFARequestState]::Succeeded | Should -Be 'Succeeded'
    }

    It 'map API data to typed properties and keep the raw data in ExtensionData' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA {
            [pscustomobject]@{ id = 'm1'; name = 'web01'; powerState = 'GUEST_OFF'; createdAt = '2026-05-01T10:00:00Z'
                               tags = @([pscustomobject]@{ key = 'env'; value = 'prod' }); customProperties = [pscustomobject]@{ cpuCount = '2' }; newField = 'x' }
        }

        $Machine = Get-VCFAMachine -Id 'm1'

        $Machine | Should -BeOfType 'VCFAMachine'
        $Machine.PowerState | Should -Be ([VCFAPowerState]::GuestOff)
        $Machine.CreatedAt | Should -BeOfType [datetime]
        $Machine.Tags.env | Should -Be 'prod'
        $Machine.CustomProperties.cpuCount | Should -Be '2'
        $Machine.ExtensionData.newField | Should -Be 'x'
        $Machine.Server | Should -Be 'https://vcfa.test'
    }

    It 'map unknown enum values to Unknown instead of failing' {
        (New-TestObject VCFAMachine @{ id = 'm1'; powerState = 'SOMETHING_NEW' }).PowerState | Should -Be ([VCFAPowerState]::Unknown)
    }

    It 'Machine.PowerOff() posts the operation and returns a VCFAIaasRequest' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ id = 'r1'; status = 'INPROGRESS'; progress = 10 } }

        $Request = (New-TestObject VCFAMachine @{ id = 'm1'; name = 'web01' }).PowerOff()

        $Request | Should -BeOfType 'VCFAIaasRequest'
        $Request.State | Should -Be ([VCFARequestState]::InProgress)
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' -and $Uri.OriginalString -eq 'https://vcfa.test/iaas/api/machines/m1/operations/power-off?apiVersion=2021-07-15' }
    }

    It 'Machine.Resize has (cpu, memory) and (flavor) overloads' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ id = 'r1'; status = 'INPROGRESS' } }
        $Machine = New-TestObject VCFAMachine @{ id = 'm1' }

        $null = $Machine.Resize(4, 8192)
        $null = $Machine.Resize('large')

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Uri.OriginalString -match 'cpuCount=4' -and $Uri.OriginalString -match 'memoryInMB=8192' }
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Uri.OriginalString -match 'flavorName=large' }
    }

    It 'Machine.NewSnapshot sends a snapshot body' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ id = 'r1'; status = 'INPROGRESS' } }

        $null = (New-TestObject VCFAMachine @{ id = 'm1' }).NewSnapshot('before-patching', 'desc', $true)

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter {
            $Sent = $Body | ConvertFrom-Json
            $Uri.OriginalString -like '*/operations/snapshots?*' -and $Sent.name -eq 'before-patching' -and $Sent.snapshotMemory -eq $true
        }
    }

    It 'navigate between objects: Machine.GetDeployment() and Deployment.GetMachines()' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.OriginalString -like '*/deployment/api/deployments/d1*' } { [pscustomobject]@{ id = 'd1'; name = 'app'; project = [pscustomobject]@{ name = 'Eng' } } }
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ content = @([pscustomobject]@{ id = 'm1'; name = 'web01' }); totalElements = 1 } }

        $Deployment = (New-TestObject VCFAMachine @{ id = 'm1'; deploymentId = 'd1' }).GetDeployment()
        $Machines = $Deployment.GetMachines()

        $Deployment | Should -BeOfType 'VCFADeployment'
        $Deployment.ProjectName | Should -Be 'Eng'
        $Machines[0] | Should -BeOfType 'VCFAMachine'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.OriginalString -match "deploymentId%20eq%20'd1'" }
    }

    It 'Deployment.InvokeAction looks the action up, then posts actionId, inputs and reason' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'GET' } { [pscustomobject]@{ id = 'Deployment.ChangeLease'; valid = $true } }
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'POST' } { [pscustomobject]@{ id = 'q1'; status = 'APPROVAL_PENDING' } }

        $Request = (New-TestObject VCFADeployment @{ id = 'd1'; name = 'app' }).InvokeAction('Deployment.ChangeLease', @{ Lease = 30 }, 'extended')

        $Request | Should -BeOfType 'VCFADeploymentRequest'
        $Request.State | Should -Be ([VCFARequestState]::AwaitingApproval)
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Method -eq 'GET' -and $Uri.OriginalString -eq 'https://vcfa.test/deployment/api/deployments/d1/actions/Deployment.ChangeLease' }
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            if (-not $Body) { return $false }
            $Sent = $Body | ConvertFrom-Json
            $Uri.OriginalString -eq 'https://vcfa.test/deployment/api/deployments/d1/requests' -and $Sent.actionId -eq 'Deployment.ChangeLease' -and $Sent.inputs.Lease -eq 30 -and $Sent.reason -eq 'extended'
        }
    }

    It 'Request.Wait() polls until the request finishes' {
        $Script:Polls = 0
        Mock Invoke-RestMethod -ModuleName PowerVCFA {
            $Script:Polls++
            [pscustomobject]@{ id = 'r1'; status = $(if ($Script:Polls -ge 2) { 'FINISHED' } else { 'INPROGRESS' }) }
        }

        $Request = (New-TestObject VCFAIaasRequest @{ id = 'r1'; status = 'INPROGRESS' }).Wait(60, 1)

        $Request.IsSuccessful() | Should -BeTrue
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 2 -Exactly -ParameterFilter { $Uri.OriginalString -like '*/iaas/api/request-tracker/r1*' }
    }

    It 'maps deployment request statuses to one state model' -TestCases @(
        @{ Status = 'CHECKING_APPROVAL'; State = 'Pending' }
        @{ Status = 'INPROGRESS'; State = 'InProgress' }
        @{ Status = 'SUCCESSFUL'; State = 'Succeeded' }
        @{ Status = 'ABORTED'; State = 'Cancelled' }
        @{ Status = 'APPROVAL_REJECTED'; State = 'Rejected' }
    ) {
        (New-TestObject VCFADeploymentRequest @{ id = 'q1'; status = $Status }).State | Should -Be $State
    }
}

# ================================================================================================
Describe 'Machine operations as day-2 actions' {

    BeforeEach {
        Reset-TestConnections
        Connect-TestServer | Out-Null
        Mock Start-Sleep -ModuleName PowerVCFA { }

        # --- Deployment d1 holds machine m1 as resource r1 (Cloud.vSphere.Machine)
        $Script:Resources = @(
            [pscustomobject]@{ id = 'n1'; name = 'net'; type = 'Cloud.vSphere.Network'; properties = [pscustomobject]@{ resourceName = 'net' } }
            [pscustomobject]@{ id = 'r1'; name = 'Cloud_vSphere_Machine_1'; type = 'Cloud.vSphere.Machine'; properties = [pscustomobject]@{ resourceId = 'm1'; resourceName = 'web01' } }
        )
        $Script:Actions = @(
            [pscustomobject]@{ id = 'Cloud.vSphere.Machine.PowerOff'; valid = $true }
            [pscustomobject]@{ id = 'Cloud.vSphere.Machine.Resize'; valid = $true }
            [pscustomobject]@{ id = 'Cloud.vSphere.Machine.Snapshot.Create'; valid = $true }
        )
        $Script:Schemas = @{
            'Cloud.vSphere.Machine.Resize'          = [pscustomobject]@{ properties = [pscustomobject]@{ cpuCount = @{}; totalMemoryMB = @{} } }
            'Cloud.vSphere.Machine.Snapshot.Create' = [pscustomobject]@{ properties = [pscustomobject]@{ name = @{}; description = @{}; saveMemory = @{} } }
        }
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ id = 'r9'; status = 'INPROGRESS' } }
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'GET' -and $Uri.AbsolutePath -eq '/deployment/api/deployments/d1/resources' } {
            [pscustomobject]@{ content = $Script:Resources; last = $true }
        }
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'GET' -and $Uri.AbsolutePath -eq '/deployment/api/deployments/d1/resources/r1/actions' } {
            , $Script:Actions
        }
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'GET' -and $Uri.AbsolutePath -like '/deployment/api/deployments/d1/resources/r1/actions/*' } {
            $ActionId = $Uri.AbsolutePath.Split('/')[-1]
            [pscustomobject]@{ id = $ActionId; valid = $true; schema = $Script:Schemas[$ActionId] }
        }
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'POST' -and $Uri.AbsolutePath -eq '/deployment/api/deployments/d1/resources/r1/requests' } {
            [pscustomobject]@{ id = 'q1'; status = 'APPROVAL_PENDING' }
        }
    }

    It 'PowerOff() on a deployed machine posts the resource day-2 action and returns a VCFADeploymentRequest' {
        $Request = (New-TestObject VCFAMachine @{ id = 'm1'; name = 'web01'; deploymentId = 'd1' }).PowerOff()

        $Request | Should -BeOfType 'VCFADeploymentRequest'
        $Request.State | Should -Be ([VCFARequestState]::AwaitingApproval)
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'POST' -and $Uri.AbsolutePath -eq '/deployment/api/deployments/d1/resources/r1/requests' -and ($Body | ConvertFrom-Json).actionId -eq 'Cloud.vSphere.Machine.PowerOff'
        }
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 0 -Exactly -ParameterFilter { $Uri.AbsolutePath -like '/iaas/api/machines/*/operations/*' }
    }

    It 'uses the iaas API for a machine outside a deployment' {
        $Request = (New-TestObject VCFAMachine @{ id = 'm2'; name = 'loose' }).PowerOff()

        $Request | Should -BeOfType 'VCFAIaasRequest'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Uri.AbsolutePath -eq '/iaas/api/machines/m2/operations/power-off' }
    }

    It 'uses the iaas API with the IaasApi route, even for a deployed machine' {
        $Request = (New-TestObject VCFAMachine @{ id = 'm1'; deploymentId = 'd1' }).PowerOff([VCFAMachineOperationRoute]::IaasApi)

        $Request | Should -BeOfType 'VCFAIaasRequest'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 0 -Exactly -ParameterFilter { $Uri.AbsolutePath -like '/deployment/*' }
    }

    It 'refuses the DeploymentAction route for a machine outside a deployment' {
        { (New-TestObject VCFAMachine @{ id = 'm2' }).PowerOff([VCFAMachineOperationRoute]::DeploymentAction) } | Should -Throw '*does not belong to a deployment*'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 0 -Exactly
    }

    It 'does not fall back to the iaas API when the resource cannot be found' {
        $Script:Resources = @([pscustomobject]@{ id = 'n1'; type = 'Cloud.vSphere.Network'; properties = [pscustomobject]@{} })

        { (New-TestObject VCFAMachine @{ id = 'm1'; deploymentId = 'd1' }).PowerOff() } | Should -Throw '*Could not find the resource*IaasApi*'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 0 -Exactly -ParameterFilter { $Method -eq 'POST' }
    }

    It 'does not fall back to the iaas API when the action is not available (not entitled)' {
        $Script:Actions = @([pscustomobject]@{ id = 'Cloud.vSphere.Machine.PowerOn'; valid = $true })

        { (New-TestObject VCFAMachine @{ id = 'm1'; deploymentId = 'd1' }).PowerOff() } | Should -Throw '*PowerOff*not entitle*Cloud.vSphere.Machine.PowerOn*'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 0 -Exactly -ParameterFilter { $Method -eq 'POST' }
    }

    It 'maps Resize inputs to the names in the action schema' {
        $null = (New-TestObject VCFAMachine @{ id = 'm1'; deploymentId = 'd1' }).Resize(4, 8192)

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            if ($Method -ne 'POST') { return $false }
            $Sent = $Body | ConvertFrom-Json
            $Sent.actionId -eq 'Cloud.vSphere.Machine.Resize' -and $Sent.inputs.cpuCount -eq 4 -and $Sent.inputs.totalMemoryMB -eq 8192
        }
    }

    It 'maps snapshot inputs to the names in the action schema' {
        $null = (New-TestObject VCFAMachine @{ id = 'm1'; deploymentId = 'd1' }).NewSnapshot('before-patching', 'desc', $true)

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            if ($Method -ne 'POST') { return $false }
            $Sent = $Body | ConvertFrom-Json
            $Sent.actionId -eq 'Cloud.vSphere.Machine.Snapshot.Create' -and $Sent.inputs.name -eq 'before-patching' -and $Sent.inputs.description -eq 'desc' -and $Sent.inputs.saveMemory -eq $true
        }
    }

    It 'says which inputs an action has when a value cannot be mapped' {
        $Script:Schemas['Cloud.vSphere.Machine.Resize'] = [pscustomobject]@{ properties = [pscustomobject]@{ vcpus = @{}; ram = @{} } }

        { (New-TestObject VCFAMachine @{ id = 'm1'; deploymentId = 'd1' }).Resize(4, 8192) } | Should -Throw '*vcpus, ram*'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 0 -Exactly -ParameterFilter { $Method -eq 'POST' }
    }

    It 'matches a machine to its resource by <Signal>' -TestCases @(
        @{ Signal = 'resourceId';   Properties = @{ resourceId = 'm1' } }
        @{ Signal = 'resourceLink'; Properties = @{ resourceLink = '/resources/compute/m1' } }
        @{ Signal = 'resourceName'; Properties = @{ resourceName = 'web01' } }
    ) {
        $Other = [pscustomobject]@{ id = 'r2'; type = 'Cloud.vSphere.Machine'; properties = [pscustomobject]@{ resourceId = 'm9'; resourceName = 'db01' } }
        $Script:Resources = @($Other, [pscustomobject]@{ id = 'r1'; type = 'Cloud.vSphere.Machine'; properties = [pscustomobject]$Properties })

        (New-TestObject VCFAMachine @{ id = 'm1'; name = 'web01'; deploymentId = 'd1' }).GetDeploymentResource().Id | Should -Be 'r1'
    }

    It 'matches the only machine resource in a deployment' {
        $Script:Resources = @($Script:Resources[0], [pscustomobject]@{ id = 'r1'; type = 'Cloud.Machine'; properties = [pscustomobject]@{} })

        (New-TestObject VCFAMachine @{ id = 'm1'; name = 'web01'; deploymentId = 'd1' }).GetDeploymentResource().Id | Should -Be 'r1'
    }

    It 'does not guess between several machine resources' {
        $Script:Resources = @(
            [pscustomobject]@{ id = 'r1'; type = 'Cloud.vSphere.Machine'; properties = [pscustomobject]@{} }
            [pscustomobject]@{ id = 'r2'; type = 'Cloud.vSphere.Machine'; properties = [pscustomobject]@{} }
        )

        (New-TestObject VCFAMachine @{ id = 'm1'; name = 'web01'; deploymentId = 'd1' }).GetDeploymentResource() | Should -BeNullOrEmpty
    }

    It 'cmdlets look up -Id machines, so deployed machines use the day-2 action' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'GET' -and $Uri.AbsolutePath -eq '/iaas/api/machines/m1' } {
            [pscustomobject]@{ id = 'm1'; name = 'web01'; deploymentId = 'd1' }
        }

        $Result = Stop-VCFAMachine -Id 'm1' -Force

        $Result | Should -BeOfType 'VCFADeploymentRequest'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' -and $Uri.AbsolutePath -eq '/deployment/api/deployments/d1/resources/r1/requests' }
    }

    It 'cmdlets pass -Route through' {
        $Machine = New-TestObject VCFAMachine @{ id = 'm1'; deploymentId = 'd1' }

        $null = $Machine | Resize-VCFAMachine -CPU 2 -Memory 4096 -Route IaasApi -Force

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Uri.AbsolutePath -eq '/iaas/api/machines/m1/operations/resize' }
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 0 -Exactly -ParameterFilter { $Uri.AbsolutePath -like '/deployment/*' }
    }

    It 'wait for the deployment request with -WaitForCompletion and return the refreshed machine' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'GET' -and $Uri.AbsolutePath -eq '/deployment/api/requests/q1' } { [pscustomobject]@{ id = 'q1'; status = 'SUCCESSFUL' } }
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'GET' -and $Uri.AbsolutePath -eq '/iaas/api/machines/m1' } { [pscustomobject]@{ id = 'm1'; name = 'web01'; deploymentId = 'd1'; powerState = 'OFF' } }

        $Result = New-TestObject VCFAMachine @{ id = 'm1'; name = 'web01'; deploymentId = 'd1'; powerState = 'ON' } | Stop-VCFAMachine -Force -WaitForCompletion

        $Result | Should -BeOfType 'VCFAMachine'
        $Result.PowerState | Should -Be ([VCFAPowerState]::Off)
    }
}

# ================================================================================================
Describe 'Cmdlets' {

    BeforeEach {
        Reset-TestConnections
        Connect-TestServer | Out-Null
        Mock Start-Sleep -ModuleName PowerVCFA { }
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ id = 'r1'; status = 'INPROGRESS' } }
    }

    It 'bind piped machine objects to -Machine' {
        $null = New-TestObject VCFAMachine @{ id = 'm7'; name = 'web07' } | Stop-VCFAMachine -Force
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Uri.OriginalString -like '*/machines/m7/operations/power-off*' }
    }

    It 'take ids through -Id' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'GET' -and $Uri.AbsolutePath -eq '/iaas/api/machines/m8' } { [pscustomobject]@{ id = 'm8'; name = 'web08' } }
        $null = Stop-VCFAMachine -Id 'm8' -Force
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Uri.OriginalString -like '*/machines/m8/operations/power-off*' }
    }

    # --- Commands that change state only take objects from the pipeline. A string or another object
    # --- type must not be converted into a machine id (by property name or by ToString()).
    It 'never act on a piped object of another type' {
        $Deployment = New-TestObject VCFADeployment @{ id = 'd1'; name = 'app' }
        { $Deployment | Stop-VCFAMachine -Force -ErrorAction Stop } | Should -Throw
        { 'm8' | Stop-VCFAMachine -Force -ErrorAction Stop } | Should -Throw
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 0 -Exactly
    }

    It 'honour -WhatIf' {
        $null = New-TestObject VCFAMachine @{ id = 'm1'; name = 'web01' } | Stop-VCFAMachine -WhatIf
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 0 -Exactly
    }

    It 'return the refreshed machine with -WaitForCompletion' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.OriginalString -like '*/request-tracker/*' } { [pscustomobject]@{ id = 'r1'; status = 'FINISHED' } }
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'GET' -and $Uri.OriginalString -like '*/iaas/api/machines/m1?*' } { [pscustomobject]@{ id = 'm1'; name = 'web01'; powerState = 'ON' } }

        $Result = New-TestObject VCFAMachine @{ id = 'm1'; name = 'web01'; powerState = 'OFF' } | Start-VCFAMachine -WaitForCompletion

        $Result | Should -BeOfType 'VCFAMachine'
        $Result.PowerState | Should -Be ([VCFAPowerState]::On)
    }

    It 'unwrap errors from class methods' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA { throw (New-HttpError -StatusCode 409 -Body '{"message":"Machine is busy"}') }

        New-TestObject VCFAMachine @{ id = 'm1'; name = 'web01' } | Stop-VCFAMachine -Force -ErrorVariable Problems -ErrorAction SilentlyContinue

        $Problems[-1].Exception.GetType().Name | Should -Be 'VCFAApiException'
        $Problems[-1].Exception.Message | Should -Match 'Machine is busy'
    }

    It 'pipe deployments into Get-VCFAMachine' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ content = @(); totalElements = 0 } }

        $null = New-TestObject VCFADeployment @{ id = 'd9'; name = 'app' } | Get-VCFAMachine

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.OriginalString -match "deploymentId%20eq%20'd9'" }
    }

    It 'match wildcard names on the client' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA {
            [pscustomobject]@{ content = @([pscustomobject]@{ id = '1'; name = 'web01' }, [pscustomobject]@{ id = '2'; name = 'db01' }); totalElements = 2 }
        }

        (Get-VCFAMachine -Name 'web*').Name | Should -Be 'web01'
    }

    It 'Wait-VCFARequest writes an error for a failed request and still returns it' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ id = 'q1'; status = 'FAILED'; details = 'quota exceeded' } }
        $Request = New-TestObject VCFADeploymentRequest @{ id = 'q1'; status = 'INPROGRESS' }

        $Final = $Request | Wait-VCFARequest -PollIntervalSeconds 1 -ErrorVariable Problems -ErrorAction SilentlyContinue

        $Final.State | Should -Be ([VCFARequestState]::Failed)
        "$Problems" | Should -Match 'quota exceeded'
    }

    It 'Invoke-VCFARestMethod returns raw pages and adds no apiVersion' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA {
            if ($Uri.OriginalString -match '\$skip=1') { return [pscustomobject]@{ content = @(@{ id = 'b' }); totalElements = 2 } }
            [pscustomobject]@{ content = @(@{ id = 'a' }); totalElements = 2 }
        }

        $Pages = Invoke-VCFARestMethod -Method GET -URI '/iaas/api/zones'

        @($Pages).Count | Should -Be 2
        @($Pages.content).Count | Should -Be 2
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 0 -ParameterFilter { $Uri.OriginalString -match 'apiVersion' }
    }

    It 'keep inherited PowervRA functions working through Invoke-VCFARestMethod' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA {
            [pscustomobject]@{ content = @([pscustomobject]@{ id = 'ca1'; name = 'vcenter'; cloudAccountType = 'vsphere' }); totalElements = 1; numberOfElements = 1 }
        }

        $Result = Get-VCFACloudAccount

        @($Result).Count | Should -Be 1
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.OriginalString -like 'https://vcfa.test/iaas/api/cloud-accounts*' }
    }
}
