<#
    Offline unit tests for PowerVCFA. Invoke-RestMethod is mocked inside the module: no server needed.

    Run:  Invoke-Pester -Path ./tests/Unit -Output Detailed      (Pester 5, PowerShell 7.4+)

    Note: mocks bind -Uri as [System.Uri]. Use $Uri.OriginalString to see the encoded form,
    because Uri.ToString() decodes %20 back to spaces.
#>

BeforeAll {
    $ModulePath = if ($env:POWERVCFA_TEST_MANIFEST) { $env:POWERVCFA_TEST_MANIFEST } else { "$PSScriptRoot/../../src/PowerVCFA.psd1" }
    # --- Import once per process. Pester runs every test file in one process, and a second import would
    # --- compile a second set of classes that type names resolved earlier no longer match.
    if (-not (Get-Module PowerVCFA)) { Import-Module $ModulePath }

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
    Reset-TestConnections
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

# ================================================================================================
Describe 'Machine snapshots, disks, network interfaces and changes' {

    BeforeEach {
        Reset-TestConnections
        Connect-TestServer | Out-Null
        Mock Start-Sleep -ModuleName PowerVCFA { }
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ id = 'r9'; status = 'INPROGRESS' } }
        $Script:Machine = New-TestObject VCFAMachine @{
            id = 'm1'; name = 'web01'; tags = @([pscustomobject]@{ key = 'env'; value = 'dev' }, [pscustomobject]@{ key = 'temp'; value = '1' })
            _links = [pscustomobject]@{ 'network-interfaces' = [pscustomobject]@{ hrefs = @('/iaas/api/machines/m1/network-interfaces/n2', '/iaas/api/machines/m1/network-interfaces/n1') } }
        }
    }

    It 'lists snapshots from a plain array response' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.AbsolutePath -eq '/iaas/api/machines/m1/snapshots' } {
            , @([pscustomobject]@{ id = 's1'; name = 'before-patching'; isCurrent = $true }, [pscustomobject]@{ id = 's2'; name = 'other' })
        }

        $Snapshots = $Script:Machine | Get-VCFAMachineSnapshot -SnapshotName 'before-*'

        @($Snapshots).Count | Should -Be 1
        $Snapshots | Should -BeOfType 'VCFAMachineSnapshot'
        $Snapshots.MachineName | Should -Be 'web01'
        $Snapshots.IsCurrent | Should -BeTrue
    }

    It 'reverts and deletes snapshots through the iaas API for a machine outside a deployment' {
        $Snapshot = InModuleScope PowerVCFA -Parameters @{ Machine = $Script:Machine } {
            param($Machine) [VCFAMachineSnapshot]::new([pscustomobject]@{ id = 's1'; name = 'snap' }, $Machine.Connection, $Machine)
        }

        $null = $Snapshot | Restore-VCFAMachineSnapshot -Force
        $null = $Snapshot | Remove-VCFAMachineSnapshot -Force

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' -and $Uri.AbsolutePath -eq '/iaas/api/machines/m1/operations/revert/s1' }
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Method -eq 'DELETE' -and $Uri.AbsolutePath -eq '/iaas/api/machines/m1/snapshots/s1' }
    }

    It 'lists disks and detaches one' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'GET' -and $Uri.AbsolutePath -eq '/iaas/api/machines/m1/disks' } {
            [pscustomobject]@{ content = @([pscustomobject]@{ id = 'd1'; name = 'boot'; capacityInGB = 40 }, [pscustomobject]@{ id = 'd2'; name = 'data'; capacityInGB = 100; persistent = $true }); totalElements = 2 }
        }

        $Disk = $Script:Machine | Get-VCFAMachineDisk -DiskName 'data'
        $null = $Disk | Remove-VCFAMachineAttachedDisk -Force

        $Disk.CapacityGB | Should -Be 100
        $Disk.Persistent | Should -BeTrue
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Method -eq 'DELETE' -and $Uri.AbsolutePath -eq '/iaas/api/machines/m1/disks/d2' }
    }

    It 'attaches block devices with names and descriptions in order' {
        $null = $Script:Machine | New-VCFAMachineAttachedDisk -BlockDeviceId 'b1', 'b2' -DeviceName 'one', 'two' -DeviceDescription 'first' -Force

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            $Sent = if ($Body) { $Body | ConvertFrom-Json }
            $Method -eq 'POST' -and $Uri.AbsolutePath -eq '/iaas/api/machines/m1/disks' -and $Sent.blockDeviceId -eq 'b1' -and $Sent.name -eq 'one' -and $Sent.description -eq 'first'
        }
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            $Sent = if ($Body) { $Body | ConvertFrom-Json }
            $Sent.blockDeviceId -eq 'b2' -and $Sent.name -eq 'two' -and -not $Sent.description
        }
    }

    It 'reads network interfaces from the machine links, in device order' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.AbsolutePath -like '/iaas/api/machines/m1/network-interfaces/*' } {
            $NicId = $Uri.AbsolutePath.Split('/')[-1]
            [pscustomobject]@{ id = $NicId; name = "nic-$NicId"; deviceIndex = $(if ($NicId -eq 'n1') { 0 } else { 1 }); addresses = @('10.0.0.5') }
        }

        $Nics = $Script:Machine | Get-VCFAMachineNetworkInterface

        $Nics.Id | Should -Be @('n1', 'n2')
        $Nics[0].Addresses | Should -Be '10.0.0.5'
    }

    It 'changes the security groups of one interface by device index' {
        $Nic = InModuleScope PowerVCFA -Parameters @{ Machine = $Script:Machine } {
            param($Machine) [VCFAMachineNetworkInterface]::new([pscustomobject]@{ id = 'n2'; deviceIndex = 1 }, $Machine.Connection, $Machine)
        }

        $Result = $Nic | Set-VCFAMachineNetworkInterface -SecurityGroupId 'sg1', 'sg2' -Force

        $Result | Should -BeOfType 'VCFAIaasRequest'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            $Sent = if ($Body) { $Body | ConvertFrom-Json }
            $Uri.AbsolutePath -eq '/iaas/api/machines/m1/operations/change-security-groups' -and $Sent.id -eq 'm1' -and
                $Sent.networkInterfaceSpecifications[0].deviceIndex -eq 1 -and ($Sent.networkInterfaceSpecifications[0].securityGroupIds -join ',') -eq 'sg1,sg2'
        }
    }

    It 'Set-VCFAMachine merges -AddTag and -RemoveTag with the current tags and leaves the description alone' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'PATCH' } { [pscustomobject]@{ id = 'm1'; name = 'web01' } }

        $Result = $Script:Machine | Set-VCFAMachine -AddTag @{ owner = 'team-a' } -RemoveTag 'temp' -Force

        $Result | Should -BeOfType 'VCFAMachine'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            $Sent = $Body | ConvertFrom-Json
            $Keys = @($Sent.tags | ForEach-Object { "$($_.key)=$($_.value)" }) -join ','
            $Method -eq 'PATCH' -and $Uri.AbsolutePath -eq '/iaas/api/machines/m1' -and $Keys -eq 'env=dev,owner=team-a' -and $null -eq $Sent.PSObject.Properties['description']
        }
    }

    It 'Remove-VCFAMachine deletes through the iaas API, with forceDelete, for a machine outside a deployment' {
        $null = $Script:Machine | Remove-VCFAMachine -ForceDelete -Force

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Method -eq 'DELETE' -and $Uri.AbsolutePath -eq '/iaas/api/machines/m1' -and $Uri.Query -match 'forceDelete=true' }
    }

    It 'Unregister-VCFAMachine posts the unregister operation' {
        $null = $Script:Machine | Unregister-VCFAMachine -Force
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' -and $Uri.AbsolutePath -eq '/iaas/api/machines/m1/operations/unregister' }
    }

    It 'New-VCFAMachine builds the specification and returns the new machine with -WaitForCompletion' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'POST' -and $Uri.AbsolutePath -eq '/iaas/api/machines' } {
            [pscustomobject]@{ id = 'r1'; status = 'INPROGRESS' }
        }
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.AbsolutePath -eq '/iaas/api/request-tracker/r1' } {
            [pscustomobject]@{ id = 'r1'; status = 'FINISHED'; resources = @('/iaas/api/machines/m5') }
        }
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.AbsolutePath -eq '/iaas/api/machines/m5' } { [pscustomobject]@{ id = 'm5'; name = 'test01' } }
        $Project = New-TestObject VCFAProject @{ id = 'p1'; name = 'Dev' }

        $Result = New-VCFAMachine -Name 'test01' -Project $Project -Flavor small -Image ubuntu -Tag @{ env = 'dev' } -Constraint 'zone:a', '~ssd:true' -BootConfig '#cloud-config' -WaitForCompletion

        $Result | Should -BeOfType 'VCFAMachine'
        $Result.Id | Should -Be 'm5'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            if ($Method -ne 'POST') { return $false }
            $Sent = $Body | ConvertFrom-Json
            $Sent.name -eq 'test01' -and $Sent.projectId -eq 'p1' -and $Sent.flavor -eq 'small' -and $Sent.image -eq 'ubuntu' -and
                $Sent.tags[0].key -eq 'env' -and $Sent.constraints[0].mandatory -eq $true -and $Sent.constraints[1].mandatory -eq $false -and
                $Sent.constraints[1].expression -eq 'ssd:true' -and $Sent.bootConfig.content -eq '#cloud-config'
        }
    }

    It 'New-VCFAMachine needs a flavor and an image' {
        $Project = New-TestObject VCFAProject @{ id = 'p1'; name = 'Dev' }
        { New-VCFAMachine -Name 'x' -Project $Project -Image ubuntu } | Should -Throw '*Flavor*'
    }
}

# ================================================================================================
Describe 'Machine operations as day-2 actions: snapshots and delete' {

    BeforeEach {
        Reset-TestConnections
        Connect-TestServer | Out-Null
        $Script:Schemas = @{
            'Cloud.vSphere.Machine.Snapshot.Revert' = [pscustomobject]@{ properties = [pscustomobject]@{ snapshotId = @{} } }
            'Cloud.vSphere.Machine.Snapshot.Delete' = [pscustomobject]@{ properties = [pscustomobject]@{ snapshot = @{} } }
        }
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ id = 'r9'; status = 'INPROGRESS' } }
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'GET' -and $Uri.AbsolutePath -eq '/deployment/api/deployments/d1/resources' } {
            [pscustomobject]@{ content = @([pscustomobject]@{ id = 'r1'; type = 'Cloud.vSphere.Machine'; properties = [pscustomobject]@{ resourceId = 'm1' } }); last = $true }
        }
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'GET' -and $Uri.AbsolutePath -eq '/deployment/api/deployments/d1/resources/r1/actions' } {
            , @([pscustomobject]@{ id = 'Cloud.vSphere.Machine.Snapshot.Revert' }, [pscustomobject]@{ id = 'Cloud.vSphere.Machine.Snapshot.Delete' })
        }
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'GET' -and $Uri.AbsolutePath -like '/deployment/api/deployments/d1/resources/r1/actions/*' } {
            $ActionId = $Uri.AbsolutePath.Split('/')[-1]
            [pscustomobject]@{ id = $ActionId; valid = $true; schema = $Script:Schemas[$ActionId] }
        }
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -in 'POST', 'DELETE' -and $Uri.AbsolutePath -like '/deployment/api/deployments/d1/resources/r1*' } {
            [pscustomobject]@{ id = 'q1'; status = 'INPROGRESS' }
        }
        $Script:Machine = New-TestObject VCFAMachine @{ id = 'm1'; name = 'web01'; deploymentId = 'd1' }
    }

    It 'reverts a snapshot with the snapshot id in the input the action schema names' {
        $Request = $Script:Machine.RevertToSnapshot('s1')

        $Request | Should -BeOfType 'VCFADeploymentRequest'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            if ($Method -ne 'POST') { return $false }
            $Sent = $Body | ConvertFrom-Json
            $Sent.actionId -eq 'Cloud.vSphere.Machine.Snapshot.Revert' -and $Sent.inputs.snapshotId -eq 's1'
        }
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 0 -Exactly -ParameterFilter { $Uri.AbsolutePath -like '/iaas/api/machines/m1/operations/*' }
    }

    It 'deletes a snapshot through the day-2 action' {
        $null = $Script:Machine.RemoveSnapshot('s1')

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            if ($Method -ne 'POST') { return $false }
            $Sent = $Body | ConvertFrom-Json
            $Sent.actionId -eq 'Cloud.vSphere.Machine.Snapshot.Delete' -and $Sent.inputs.snapshot -eq 's1'
        }
    }

    It 'deletes a deployed machine by deleting its deployment resource' {
        $Request = $Script:Machine | Remove-VCFAMachine -Force

        $Request | Should -BeOfType 'VCFADeploymentRequest'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Method -eq 'DELETE' -and $Uri.AbsolutePath -eq '/deployment/api/deployments/d1/resources/r1' }
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 0 -Exactly -ParameterFilter { $Method -eq 'DELETE' -and $Uri.AbsolutePath -like '/iaas/*' }
    }

    It 'deletes a deployed machine through the iaas API with -Route IaasApi' {
        $null = $Script:Machine | Remove-VCFAMachine -Route IaasApi -Force

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Method -eq 'DELETE' -and $Uri.AbsolutePath -eq '/iaas/api/machines/m1' }
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 0 -Exactly -ParameterFilter { $Method -eq 'DELETE' -and $Uri.AbsolutePath -like '/deployment/*' }
    }

    It 'lists the requests that targeted the machine through its resource' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.AbsolutePath -eq '/deployment/api/resources/r1/requests' } {
            [pscustomobject]@{ content = @([pscustomobject]@{ id = 'q7'; status = 'SUCCESSFUL' }); last = $true }
        }

        $Requests = $Script:Machine.GetRequests()

        $Requests[0] | Should -BeOfType 'VCFADeploymentRequest'
        $Requests[0].Id | Should -Be 'q7'
    }
}

# ================================================================================================
Describe 'Deployments, resources and request history' {

    BeforeEach {
        Reset-TestConnections
        Connect-TestServer | Out-Null
        Mock Start-Sleep -ModuleName PowerVCFA { }
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ id = 'd1'; name = 'app' } }
        $Script:Deployment = New-TestObject VCFADeployment @{ id = 'd1'; name = 'app'; description = 'old' }
    }

    It 'Set-VCFADeployment patches only the fields given' {
        $null = $Script:Deployment | Set-VCFADeployment -NewName 'app-prod' -Force

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            if ($Method -ne 'PATCH') { return $false }
            $Sent = $Body | ConvertFrom-Json
            $Uri.AbsolutePath -eq '/deployment/api/deployments/d1' -and $Sent.name -eq 'app-prod' -and $null -eq $Sent.PSObject.Properties['description']
        }
    }

    It 'Set-VCFADeployment can clear the description' {
        $null = $Script:Deployment | Set-VCFADeployment -Description '' -Force

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            if ($Method -ne 'PATCH') { return $false }
            $Sent = $Body | ConvertFrom-Json
            $null -ne $Sent.PSObject.Properties['description'] -and $Sent.description -eq ''
        }
    }

    It 'Test-VCFADeploymentName is true for 200 and false for 404' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.AbsolutePath -eq '/deployment/api/deployments/names/taken' } { [pscustomobject]@{ name = 'taken' } }
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.AbsolutePath -eq '/deployment/api/deployments/names/free' } { throw (New-HttpError -StatusCode 404 -Body '{"message":"Not found"}') }

        Test-VCFADeploymentName -Name 'taken' | Should -BeTrue
        Test-VCFADeploymentName -Name 'free' | Should -BeFalse
    }

    It 'Test-VCFADeploymentName reports other errors' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA { throw (New-HttpError -StatusCode 500 -Body '{"message":"boom"}') }

        $Result = Test-VCFADeploymentName -Name 'x' -ErrorVariable Problems -ErrorAction SilentlyContinue

        $Result | Should -BeNullOrEmpty
        $Problems[-1].Exception.Message | Should -Match 'boom'
    }

    It 'Get-VCFADeploymentHistory returns user events' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA {
            [pscustomobject]@{ content = @([pscustomobject]@{ id = 'e1'; name = 'Create'; requestId = 'q1'; status = 'SUCCESSFUL'; inputs = [pscustomobject]@{ size = 'small' } }); last = $true }
        }

        $Events = $Script:Deployment | Get-VCFADeploymentHistory

        $Events[0] | Should -BeOfType 'VCFADeploymentUserEvent'
        $Events[0].Inputs.size | Should -Be 'small'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.AbsolutePath -eq '/deployment/api/deployments/d1/userEvents' }
    }

    It 'Get-VCFADeploymentExpense returns one row per interval' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA {
            [pscustomobject]@{ interval = 'MONTHLY'; currency = 'USD'; data = @([pscustomobject]@{ timestamp = '2026-10-01T00:00:00Z'; value = 12.5 }, [pscustomobject]@{ timestamp = '2026-11-01T00:00:00Z'; value = 13 }) }
        }

        $Rows = $Script:Deployment | Get-VCFADeploymentExpense -From ([datetime]'2026-09-01') -Interval MONTHLY

        @($Rows).Count | Should -Be 2
        $Rows[0].Currency | Should -Be 'USD'
        $Rows[0].Value | Should -Be 12.5
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.AbsolutePath -eq '/deployment/api/deployments/d1/expense-history' -and $Uri.Query -match 'interval=MONTHLY' -and $Uri.Query -match 'from=2026-0' }
    }

    It 'Get-VCFADeploymentResource searches across deployments' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ content = @([pscustomobject]@{ id = 'r1'; type = 'Cloud.vSphere.Disk'; deploymentId = 'd1' }); last = $true } }

        $Resources = Get-VCFADeploymentResource -ResourceType 'Cloud.vSphere.Disk' -Tag 'env:prod'

        $Resources[0].DeploymentId | Should -Be 'd1'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.AbsolutePath -eq '/deployment/api/resources' -and $Uri.OriginalString -match 'resourceTypes=Cloud.vSphere.Disk' -and $Uri.OriginalString -match 'tags=env%3Aprod' }
    }

    It 'Remove-VCFADeploymentResource deletes the resource from its deployment' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ id = 'q1'; status = 'PENDING' } }
        $Resource = New-TestObject VCFADeploymentResource @{ id = 'r1'; type = 'Cloud.vSphere.Disk'; deploymentId = 'd1' }

        $Request = $Resource | Remove-VCFADeploymentResource -Force

        $Request | Should -BeOfType 'VCFADeploymentRequest'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Method -eq 'DELETE' -and $Uri.AbsolutePath -eq '/deployment/api/deployments/d1/resources/r1' }
    }

    It 'Get-VCFADeploymentRequest -InProgress asks for unfinished requests only' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ content = @(); last = $true } }

        $null = $Script:Deployment | Get-VCFADeploymentRequest -InProgress

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.AbsolutePath -eq '/deployment/api/deployments/d1/requests' -and $Uri.Query -match 'inprogressRequests=true' }
    }

    It 'reads request logs in slices until a row says eof' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.AbsolutePath -eq '/deployment/api/requests/q1/events' } {
            [pscustomobject]@{ content = @([pscustomobject]@{ id = 'e1'; name = 'Run ABX'; hasLogs = $true }, [pscustomobject]@{ id = 'e2'; name = 'Done'; hasLogs = $false }); last = $true }
        }
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.AbsolutePath -eq '/deployment/api/requests/q1/events/e1/logs' } {
            if ($Uri.Query -match 'sinceRow=0') {
                return [pscustomobject]@{ content = @([pscustomobject]@{ message = 'one'; rownum = 0 }, [pscustomobject]@{ message = 'two'; rownum = 1 }); last = $false }
            }
            [pscustomobject]@{ content = @([pscustomobject]@{ message = 'three'; rownum = 2; eof = $true }); last = $false }
        }
        $Request = New-TestObject VCFADeploymentRequest @{ id = 'q1'; status = 'FAILED' }

        $Lines = $Request | Get-VCFADeploymentRequestLog

        $Lines.Message | Should -Be @('one', 'two', 'three')
        $Lines[0].EventName | Should -Be 'Run ABX'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Uri.Query -match 'sinceRow=2' }
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 0 -Exactly -ParameterFilter { $Uri.AbsolutePath -like '*/events/e2/logs' }
    }

    It 'Stop-VCFADeploymentRequest cancels and Hide-VCFADeploymentRequest dismisses' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ id = 'q1'; status = 'ABORTED' } }
        $Request = New-TestObject VCFADeploymentRequest @{ id = 'q1'; status = 'INPROGRESS' }

        $null = $Request | Stop-VCFADeploymentRequest -Force
        $null = $Request | Hide-VCFADeploymentRequest -Force

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' -and $Uri.AbsolutePath -eq '/deployment/api/requests/q1' -and $Uri.Query -match 'action=cancel' }
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' -and $Uri.Query -match 'action=dismiss' }
    }

    It 'Remove-VCFARequest deletes the request tracker record' {
        $null = Remove-VCFARequest -Id 'r5' -Force
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Method -eq 'DELETE' -and $Uri.AbsolutePath -eq '/iaas/api/request-tracker/r5' }
    }
}

# ================================================================================================
Describe 'Projects' {

    BeforeEach {
        Reset-TestConnections
        Connect-TestServer | Out-Null
        Mock Start-Sleep -ModuleName PowerVCFA { }
        Mock Invoke-RestMethod -ModuleName PowerVCFA { [pscustomobject]@{ id = 'p1'; name = 'Eng' } }
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.AbsolutePath -eq '/iaas/api/projects/p1/zones' -and $Method -eq 'GET' } {
            [pscustomobject]@{ content = @(
                [pscustomobject]@{ id = 'za'; zoneId = 'z1'; priority = 0; maxNumberInstances = 10; allocatedInstancesCount = 4 }
                [pscustomobject]@{ id = 'zb'; zoneId = 'z2'; priority = 1 }
            ); totalElements = 2 }
        }
        $Script:Project = New-TestObject VCFAProject @{ id = 'p1'; name = 'Eng' }
    }

    It 'New-VCFAProject sends users as objects and only the fields given' {
        $Result = New-VCFAProject -Name 'Eng' -Administrators 'a@corp' -Members 'm1@corp', 'm2@corp' -Zones @{ zoneId = 'z1'; priority = 0 } -SharedResources

        $Result | Should -BeOfType 'VCFAProject'
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            if ($Method -ne 'POST') { return $false }
            $Sent = $Body | ConvertFrom-Json
            $Uri.AbsolutePath -eq '/iaas/api/projects' -and $Sent.name -eq 'Eng' -and $Sent.administrators[0].email -eq 'a@corp' -and
                ($Sent.members.email -join ',') -eq 'm1@corp,m2@corp' -and $Sent.zoneAssignmentConfigurations[0].zoneId -eq 'z1' -and
                $Sent.sharedResources -eq $true -and $null -eq $Sent.PSObject.Properties['viewers'] -and $null -eq $Sent.PSObject.Properties['description']
        }
    }

    It 'Set-VCFAProject sends the current name with the change, as the API requires' {
        $null = $Script:Project | Set-VCFAProject -OperationTimeout 3600 -SharedResources 'false' -Force

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            if ($Method -ne 'PATCH') { return $false }
            $Sent = $Body | ConvertFrom-Json
            $Uri.AbsolutePath -eq '/iaas/api/projects/p1' -and $Sent.name -eq 'Eng' -and $Sent.operationTimeout -eq 3600 -and $Sent.sharedResources -eq $false
        }
    }

    It 'Set-VCFAProject -JSON takes the project id from the JSON' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'GET' -and $Uri.AbsolutePath -eq '/iaas/api/projects/p9' } { [pscustomobject]@{ id = 'p9'; name = 'Nine' } }

        $null = Set-VCFAProject -JSON '{ "id": "p9", "description": "from json" }' -Force

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            if ($Method -ne 'PATCH') { return $false }
            $Sent = $Body | ConvertFrom-Json
            $Uri.AbsolutePath -eq '/iaas/api/projects/p9' -and $Sent.description -eq 'from json' -and $Sent.name -eq 'Nine' -and $null -eq $Sent.PSObject.Properties['id']
        }
    }

    It 'Remove-VCFAProject deletes by name' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'GET' -and $Uri.AbsolutePath -eq '/iaas/api/projects' } {
            [pscustomobject]@{ content = @([pscustomobject]@{ id = 'p1'; name = 'Eng' }); totalElements = 1 }
        }

        Remove-VCFAProject -Name 'Eng' -Force

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter { $Method -eq 'DELETE' -and $Uri.AbsolutePath -eq '/iaas/api/projects/p1' }
    }

    It 'Get-VCFAProjectZoneAssignment returns typed assignments' {
        $Zones = $Script:Project | Get-VCFAProjectZoneAssignment

        $Zones[0] | Should -BeOfType 'VCFAProjectZoneAssignment'
        $Zones[0].AllocatedInstancesCount | Should -Be 4
        "$($Zones[0])" | Should -Be 'z1'
    }

    It 'Add-VCFAProjectZoneAssignment keeps the other zones and replaces the one given' {
        $null = $Script:Project | Add-VCFAProjectZoneAssignment -ZoneId 'z2' -Priority 5 -MaxNumberInstances 3 -Force

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            if ($Method -ne 'PUT') { return $false }
            $Sent = ($Body | ConvertFrom-Json).zoneAssignmentSpecifications
            $Z1 = $Sent | Where-Object zoneId -eq 'z1'
            $Z2 = @($Sent | Where-Object zoneId -eq 'z2')
            @($Sent).Count -eq 2 -and $Z1.maxNumberInstances -eq 10 -and $Z2.Count -eq 1 -and $Z2[0].priority -eq 5 -and $Z2[0].maxNumberInstances -eq 3
        }
    }

    It 'Remove-VCFAProjectZoneAssignment keeps the other zones, and fails for a zone that is not assigned' {
        $null = $Script:Project | Remove-VCFAProjectZoneAssignment -ZoneId 'z1' -Force
        $Script:Project | Remove-VCFAProjectZoneAssignment -ZoneId 'z9' -Force -ErrorVariable Problems -ErrorAction SilentlyContinue

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'PUT' -and ((($Body | ConvertFrom-Json).zoneAssignmentSpecifications.zoneId) -join ',') -eq 'z2'
        }
        "$($Problems[-1])" | Should -Match 'z9 is not assigned'
    }

    It 'Set-VCFAProjectResourceTag -AddTag merges with the current tags' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Method -eq 'GET' -and $Uri.AbsolutePath -eq '/iaas/api/projects/p1/resource-metadata' } {
            [pscustomobject]@{ tags = @([pscustomobject]@{ key = 'team'; value = 'eng' }) }
        }

        $null = $Script:Project | Set-VCFAProjectResourceTag -AddTag @{ costcenter = '1234' } -Force

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'PATCH' -and $Uri.AbsolutePath -eq '/iaas/api/projects/p1/resource-metadata' -and
                ((($Body | ConvertFrom-Json).tags | ForEach-Object { "$($_.key)=$($_.value)" }) -join ',') -eq 'costcenter=1234,team=eng'
        }
    }

    It 'Add-VCFAProjectPrincipal and Remove-VCFAProjectPrincipal change only the principals named' {
        $null = $Script:Project | Add-VCFAProjectPrincipal -Email 'eng-admins' -Role Administrator -Type Group -Force
        $null = $Script:Project | Remove-VCFAProjectPrincipal -Email 'leaver@corp' -Role Member -Force

        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            if ($Method -ne 'PATCH' -or $Uri.AbsolutePath -ne '/project-service/api/projects/p1/principals') { return $false }
            $Sent = $Body | ConvertFrom-Json
            $Sent.modify[0].email -eq 'eng-admins' -and $Sent.modify[0].role -eq 'administrator' -and $Sent.modify[0].type -eq 'group' -and @($Sent.remove).Count -eq 0
        }
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -Times 1 -Exactly -ParameterFilter {
            if ($Method -ne 'PATCH' -or $Uri.AbsolutePath -ne '/project-service/api/projects/p1/principals') { return $false }
            $Sent = $Body | ConvertFrom-Json
            $Sent.remove[0].email -eq 'leaver@corp' -and $Sent.remove[0].role -eq 'member' -and $Sent.remove[0].type -eq 'user'
        }
        Should -Invoke Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.AbsolutePath -eq '/project-service/api/projects/p1/principals' -and $Uri.Query -match 'apiVersion=2019-01-15' }
    }

    It 'GetDeploymentCount reads the deployment API count' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA -ParameterFilter { $Uri.AbsolutePath -eq '/deployment/api/projects/p1/deployment-count' } { [pscustomobject]@{ totalElements = 7 } }

        $Script:Project.GetDeploymentCount() | Should -Be 7
    }
}

# ================================================================================================
Describe 'Approvals and block devices' {

    BeforeEach {
        Reset-TestConnections
        $Script:Connection = Connect-TestServer
        $Global:VCFATestBodies = [System.Collections.Generic.List[object]]::new()
        Mock Invoke-RestMethod -ModuleName PowerVCFA {
            $Global:VCFATestBodies.Add([pscustomobject]@{ Call = "$Method $($Uri.AbsolutePath)"; Body = $Body })
            [pscustomobject]@{ id = 'bd1'; name = 'disk-1'; capacityInGB = 10 }
        }
    }

    AfterAll { Remove-Variable -Name VCFATestBodies -Scope Global -ErrorAction SilentlyContinue }

    It 'approves an approval request with a comment' {
        $Approval = New-TestObject 'VCFAApproval' @{ id = 'a1'; itemName = 'web-01' }
        $Approval.Name | Should -Be 'web-01'
        $Approval | Approve-VCFAApproval -Comment 'OK' -Force
        $Sent = $Global:VCFATestBodies[0]
        $Sent.Call | Should -Be 'Post /approval/api/approvals/action'
        $Body = $Sent.Body | ConvertFrom-Json
        $Body.itemId | Should -Be 'a1'
        $Body.action | Should -Be 'APPROVE'
        $Body.comment | Should -Be 'OK'
        $Body.PSObject.Properties['fullApproval'] | Should -BeNullOrEmpty
    }

    It 'rejects an approval request by id' {
        Deny-VCFAApproval -Id 'a2' -Comment 'No' -Force
        $Body = $Global:VCFATestBodies[0].Body | ConvertFrom-Json
        $Body.itemId | Should -Be 'a2'
        $Body.action | Should -Be 'REJECT'
    }

    It 'gets the block device of a machine disk' {
        $Machine = New-TestObject 'VCFAMachine' @{ id = 'm1'; name = 'vm-1' }
        $Disk = [VCFAMachineDisk]::new([pscustomobject]@{ id = 'bd1'; name = 'disk-1' }, $Machine.Connection, $Machine)
        $BlockDevice = $Disk.GetBlockDevice()
        $BlockDevice | Should -BeOfType 'VCFABlockDevice'
        $BlockDevice.CapacityInGB | Should -Be 10
        $Global:VCFATestBodies[0].Call | Should -Be 'Get /iaas/api/block-devices/bd1'
    }

    It 'resizes a block device with the capacity as a query parameter' {
        $BlockDevice = New-TestObject 'VCFABlockDevice' @{ id = 'bd1'; name = 'disk-1' }
        Mock Invoke-RestMethod -ModuleName PowerVCFA { $Global:VCFATestBodies.Add($Uri.OriginalString); [pscustomobject]@{ id = 'r1'; status = 'INPROGRESS' } }
        $Request = $BlockDevice | Resize-VCFABlockDevice -CapacityInGB 20 -Force
        $Request | Should -BeOfType 'VCFAIaasRequest'
        $Global:VCFATestBodies[0] | Should -BeLike '*/iaas/api/block-devices/bd1?*capacityInGB=20*'
    }
}

# ================================================================================================
Describe 'Machine owner, origin, operating system and resource' {

    BeforeEach {
        Reset-TestConnections
        $Script:Connection = Connect-TestServer
        $Global:VCFATestUris = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-RestMethod -ModuleName PowerVCFA {
            $Global:VCFATestUris.Add($Uri.OriginalString)
            $Path = $Uri.AbsolutePath
            if ($Path -eq '/iaas/api/machines') {
                return [pscustomobject]@{ totalElements = 2; numberOfElements = 2; content = @(
                    [pscustomobject]@{ id = 'm1'; name = 'web01'; deploymentId = 'd1'; owner = 'provisioner@corp'; ownerType = 'USER' },
                    [pscustomobject]@{ id = 'm2'; name = 'loose01'; owner = 'iaas-owner@corp'; ownerType = 'USER'
                                       customProperties = [pscustomobject]@{ osType = 'LINUX'; softwareName = 'Ubuntu Linux (64-bit)' } }
                ) }
            }
            if ($Path -eq '/iaas/api/machines/m1') {
                return [pscustomobject]@{ id = 'm1'; name = 'web01'; deploymentId = 'd1'; owner = 'provisioner@corp' }
            }
            if ($Path -eq '/deployment/api/deployments') {
                return [pscustomobject]@{ last = $true; content = @([pscustomobject]@{
                    id = 'd1'; name = 'app'; ownedBy = 'alice@corp'; ownerType = 'USER'
                    resources = @(
                        [pscustomobject]@{ id = 'r0'; name = 'net'; type = 'Cloud.vSphere.Network'; origin = 'DEPLOYED'; properties = [pscustomobject]@{} },
                        [pscustomobject]@{ id = 'r1'; name = 'web01'; type = 'Cloud.vSphere.Machine'; origin = 'ONBOARDED'
                                           properties = [pscustomobject]@{ resourceId = 'm1'; osType = 'WINDOWS'; softwareName = 'Microsoft Windows Server 2022 (64-bit)' } }
                    )
                }) }
            }
            throw "unexpected call $Path"
        }
    }

    AfterAll { Remove-Variable -Name VCFATestUris -Scope Global -ErrorAction SilentlyContinue }

    It 'fills OwnedBy, Origin and the OS from the deployment in one call' {
        $Machines = Get-VCFAMachine
        $Web = $Machines | Where-Object Name -eq 'web01'
        $Web.OwnedBy | Should -Be 'alice@corp'
        $Web.Origin | Should -Be 'ONBOARDED'
        $Web.OsType | Should -Be 'WINDOWS'
        $Web.OperatingSystem | Should -Be 'Microsoft Windows Server 2022 (64-bit)'

        $Deployments = @($Global:VCFATestUris | Where-Object { $_ -like '*/deployment/api/deployments*' })
        $Deployments.Count | Should -Be 1
        $Deployments[0] | Should -BeLike '*ids=d1*'
        $Deployments[0] | Should -BeLike '*expandResources=true*'
    }

    It 'keeps the iaas owner and the custom properties for a machine without a deployment' {
        $Loose = Get-VCFAMachine | Where-Object Name -eq 'loose01'
        $Loose.OwnedBy | Should -Be 'iaas-owner@corp'
        $Loose.Origin | Should -BeNullOrEmpty
        $Loose.OsType | Should -Be 'LINUX'
        $Loose.OperatingSystem | Should -Be 'Ubuntu Linux (64-bit)'
        $Loose.GetResource() | Should -BeNullOrEmpty
    }

    It 'returns the machine resource from GetResource() without another call' {
        $Web = Get-VCFAMachine | Where-Object Name -eq 'web01'
        $Before = $Global:VCFATestUris.Count
        $Resource = $Web.GetResource()
        $Resource | Should -BeOfType 'VCFADeploymentResource'
        $Resource.Id | Should -Be 'r1'
        $Resource.DeploymentId | Should -Be 'd1'
        $Web.GetDeploymentResource().Id | Should -Be 'r1'
        $Global:VCFATestUris.Count | Should -Be $Before
    }

    It 'skips the deployments with -SkipDeploymentDetails' {
        $Web = Get-VCFAMachine -SkipDeploymentDetails | Where-Object Name -eq 'web01'
        $Web.OwnedBy | Should -Be 'provisioner@corp'
        $Web.Origin | Should -BeNullOrEmpty
        @($Global:VCFATestUris | Where-Object { $_ -like '*/deployment/*' }).Count | Should -Be 0
    }

    It 'reads the resources separately when the server ignores expandResources' {
        Mock Invoke-RestMethod -ModuleName PowerVCFA {
            $Global:VCFATestUris.Add($Uri.OriginalString)
            switch ($Uri.AbsolutePath) {
                '/iaas/api/machines/m1' { return [pscustomobject]@{ id = 'm1'; name = 'web01'; deploymentId = 'd1' } }
                '/deployment/api/deployments' { return [pscustomobject]@{ last = $true; content = @([pscustomobject]@{ id = 'd1'; ownedBy = 'bob@corp' }) } }
                '/deployment/api/deployments/d1/resources' {
                    return [pscustomobject]@{ last = $true; content = @([pscustomobject]@{ id = 'r1'; type = 'Cloud.vSphere.Machine'; origin = 'DEPLOYED'; properties = [pscustomobject]@{ resourceId = 'm1' } }) }
                }
            }
            throw "unexpected call $($Uri.AbsolutePath)"
        }
        $Web = Get-VCFAMachine -Id 'm1'
        $Web.OwnedBy | Should -Be 'bob@corp'
        $Web.Origin | Should -Be 'DEPLOYED'
    }

    It 'loads the details again on Refresh() once they were loaded' {
        $Web = Get-VCFAMachine -Id 'm1'
        $Web.Origin | Should -Be 'ONBOARDED'
        $null = $Web.Refresh()
        $Web.Origin | Should -Be 'ONBOARDED'
        $Web.OwnedBy | Should -Be 'alice@corp'
    }

    It 'loads the details for one machine on request' {
        $Web = Get-VCFAMachine -Id 'm1' -SkipDeploymentDetails
        $Web.Origin | Should -BeNullOrEmpty
        $Web.LoadDeploymentDetails()
        $Web.Origin | Should -Be 'ONBOARDED'
        $Web.OsType | Should -Be 'WINDOWS'
    }
}
