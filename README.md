# PowerVCFA

PowerVCFA is a PowerShell module for **VMware Cloud Foundation Automation** (VCF Automation, formerly Aria Automation and vRealize Automation). Its commands work the way PowerCLI's do: they return typed objects that you can pipe between commands, and each object has methods for the operations that belong to it.

PowerVCFA is a fork of [PowervRA](https://github.com/jakkulabs/PowervRA). It is a community project and is not supported by VMware or Broadcom.

> **Status: early development.** Deployments, machines, projects and requests are built on the new class model. The other commands inherited from PowervRA have been renamed and still work, but they return plain objects until they are converted. See [Command status](#command-status).

## Requirements

- PowerShell 7.4 or later, on Windows, Linux or macOS. Windows PowerShell 5.1 is not supported.
- A VCF Automation server that serves the 8.x-style APIs (`/iaas/api`, `/deployment/api`, ...).

## Install

PowerVCFA is not on the PowerShell Gallery yet. To use it from source:

```powershell
git clone https://github.com/Stevio54/PowerVCFA.git
Import-Module ./PowerVCFA/src/PowerVCFA.psd1
```

## Quick start

```powershell
Connect-VCFAServer -Server vcfa01.corp.local -Credential (Get-Credential)

# Pipelines, as in PowerCLI
Get-VCFAMachine -Name 'web*' | Where-Object PowerState -eq Off | Start-VCFAMachine | Wait-VCFARequest
Get-VCFAProject -Name 'Engineering' | Get-VCFADeployment -Status CREATE_FAILED | Remove-VCFADeployment

# Methods on objects
$app = Get-VCFADeployment -Name 'my-app'
$app.GetResources()
$app.GetActions()                                        # the day-2 actions this deployment allows
$app.InvokeAction('Deployment.ChangeLease', @{ Lease = 30 }, 'Project extended').Wait()

$vm = $app.GetMachines() | Select-Object -First 1
$vm.Resize(4, 8192).Wait()
$vm.NewSnapshot('before-patching')
$vm.GetProject().Members
```

### Objects

| Class | Main methods |
|---|---|
| `VCFAConnection` | `Get(path)`, `GetItems(path, query)`, `Request(method, path, query, body)` |
| `VCFAProject` | `GetDeployments()`, `GetMachines()`, `Refresh()` |
| `VCFADeployment` | `GetResources()`, `GetMachines()`, `GetProject()`, `GetRequests()`, `GetActions()`, `InvokeAction()`, `PowerOn()`, `PowerOff()`, `Delete()` |
| `VCFADeploymentResource` | `GetActions()`, `InvokeAction()`, `GetDeployment()` |
| `VCFADeploymentAction` | `Invoke()`, `Invoke(inputs)`, `Invoke(inputs, reason)` |
| `VCFAMachine` | `PowerOn()`, `PowerOff()`, `Shutdown()`, `Reboot()`, `Reset()`, `Suspend()`, `Resize()`, `NewSnapshot()`, `GetDeployment()`, `GetProject()` |
| `VCFAIaasRequest`, `VCFADeploymentRequest` | `Wait()`, `Refresh()`, `IsSuccessful()`; deployment requests also have `Cancel()` and `Dismiss()` |

Every object has typed properties, such as `PowerState` (an enum) and `CreatedAt` (a `[datetime]`). It also has `ExtensionData`, which holds the full API response for fields that have no property of their own, and `Server`, the server it came from. The class names work in your own scripts after `Import-Module`, for example `[VCFAMachine]` or `[VCFARequestState]::Succeeded`.

### If you know PowerCLI

| PowerCLI | PowerVCFA |
|---|---|
| `Connect-VIServer`, `$DefaultVIServer`, `$DefaultVIServers` | `Connect-VCFAServer`, `$DefaultVCFAServer`, `$DefaultVCFAServers` |
| `-Server` on every command | `-Server` takes a connection object or a server name |
| `Get-VM \| Start-VM` | `Get-VCFAMachine \| Start-VCFAMachine` |
| `-RunAsync` and `Wait-Task` | Commands return a request. Use `Wait-VCFARequest`, `.Wait()` or `-WaitForCompletion` |
| `ExtensionData` | `ExtensionData` |
| `Get-View` | `Invoke-VCFARestMethod`, for any endpoint that has no command yet |

### Machine operations and day-2 actions

When a machine belongs to a deployment, the machine methods and cmdlets (power, resize, snapshot) run the matching **day-2 action** on the machine's deployment resource, such as `Cloud.vSphere.Machine.PowerOff`. Day-2 policies and approvals therefore apply, and you get a `VCFADeploymentRequest` back. A request that needs approval shows `State` `AwaitingApproval`. A machine outside a deployment has no day-2 actions, so the IaaS API is used and you get a `VCFAIaasRequest`.

Choose the route with `-Route`, or with the last argument of a method:

| Route | Behaviour |
|---|---|
| `Auto` (default) | A day-2 action if the machine is in a deployment, otherwise the IaaS API |
| `DeploymentAction` | Always a day-2 action. Fails for a machine outside a deployment. |
| `IaasApi` | Always the IaaS API. **Bypasses day-2 policies and approvals.** |

```powershell
$vm.PowerOff()                                     # day-2 action when deployed
$vm.PowerOff('IaasApi')                            # direct IaaS call
Get-VCFAMachine -Name web01 | Resize-VCFAMachine -CPU 4 -Memory 8192 -Route DeploymentAction
$vm.GetDeploymentResource().GetActions()           # the actions the machine's resource allows
```

`Auto` never falls back to the IaaS API for a machine in a deployment. If the resource or action can't be found, or a policy doesn't entitle you to the action, the call fails and the error lists the actions that are available. Use `Invoke-VCFADeploymentAction` or `InvokeAction()` for custom actions and for inputs the built-in methods don't cover.

### Several servers

```powershell
$prod = Connect-VCFAServer -Server vcfa-prod.corp.local -Credential $cred
$lab  = Connect-VCFAServer -Server vcfa-lab.corp.local  -Credential $cred -NotDefault
Get-VCFADeployment -Server $lab
```

Objects remember their connection, so methods called on them always go back to the server they came from. PowerVCFA renews the access token automatically before it expires.

## Command status

- **Class-based:** `Connect-VCFAServer`, `Disconnect-VCFAServer`, `Invoke-VCFARestMethod`, `Wait-VCFARequest`, `Get-VCFARequest`, `Get-VCFAProject`, `Get-VCFAMachine`, `Start-`/`Stop-`/`Restart-`/`Suspend-VCFAMachine`, `Stop-`/`Restart-VCFAMachineGuestOS`, `Resize-VCFAMachine`, `New-VCFAMachineSnapshot`, `Get-VCFADeployment`, `Get-VCFADeploymentResource`, `Get-VCFADeploymentAction`, `Invoke-VCFADeploymentAction`, `Get-VCFADeploymentRequest`, `Remove-VCFADeployment`
- **Inherited from PowervRA:** all other commands, renamed from `*-vRA*` to `*-VCFA*`. They return plain `PSCustomObject`s for now.

To see how much of the API is covered, run `tools/Get-VCFAApiCoverage.ps1` against your server's OpenAPI documents.

## Development

```powershell
Invoke-Pester -Path ./tests/Unit -Output Detailed     # offline unit tests (Pester 5)
./tools/build.ps1 -Task Build                          # lint, manifest, release folder
```

The design and the rules for contributors are in [docs/design/class-model.md](docs/design/class-model.md).

## Credits

PowerVCFA started from PowervRA by Jakku Labs and its contributors. Both projects are released under the MIT License.
