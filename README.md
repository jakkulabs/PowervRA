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
$vm.GetSnapshots() | Where-Object Name -like 'old-*' | ForEach-Object { $_.Remove() }
$vm.GetProject().Members

# Why did the last request fail?
$app.GetRequests() | Where-Object State -eq Failed | Select-Object -First 1 | Get-VCFADeploymentRequestLog

# Projects
Get-VCFAProject -Name 'Engineering' | Add-VCFAProjectPrincipal -Email 'dev1@corp.local' -Role Member
Get-VCFAProject -Name 'Engineering' | Add-VCFAProjectZoneAssignment -ZoneId $zone.Id -MaxNumberInstances 50
```

### Objects

| Class | Main methods |
|---|---|
| `VCFAConnection` | `Get(path)`, `GetItems(path, query)`, `Request(method, path, query, body)` |
| `VCFAProject` | `GetDeployments()`, `GetMachines()`, `GetDeploymentCount()`, `Update()`, `Delete()`, `GetZoneAssignments()`, `SetZoneAssignments()`, `AddZoneAssignment()`, `RemoveZoneAssignment()`, `GetResourceTags()`, `SetResourceTags()`, `AddPrincipal()`, `RemovePrincipal()`, `SyncPrincipals()`; static `Create()` |
| `VCFAProjectZoneAssignment` | `ToSpecification()` |
| `VCFADeployment` | `GetResources()`, `GetResource()`, `GetMachines()`, `GetProject()`, `GetRequests()`, `GetUserEvents()`, `GetExpenseHistory()`, `GetActions()`, `InvokeAction()`, `PowerOn()`, `PowerOff()`, `Update()`, `Delete()`; static `NameExists()` |
| `VCFADeploymentResource` | `GetActions()`, `InvokeAction()`, `GetRequests()`, `GetMachine()`, `GetDeployment()`, `Delete()` |
| `VCFADeploymentAction` | `Invoke()`, `Invoke(inputs)`, `Invoke(inputs, reason)` |
| `VCFAMachine` | `PowerOn()`, `PowerOff()`, `Shutdown()`, `Reboot()`, `Reset()`, `Suspend()`, `Resize()`, `NewSnapshot()`, `GetSnapshots()`, `RevertToSnapshot()`, `RemoveSnapshot()`, `GetDisks()`, `AttachDisk()`, `DetachDisk()`, `GetNetworkInterfaces()`, `ChangeSecurityGroups()`, `Update()`, `Unregister()`, `Remove()`, `GetDeployment()`, `GetResource()` (alias `GetDeploymentResource()`), `LoadDeploymentDetails()`, `GetProject()`, `GetRequests()`; static `Create()` |
| `VCFAMachineSnapshot` | `Revert()`, `Remove()`, `GetMachine()` |
| `VCFAMachineDisk` | `Detach()`, `GetBlockDevice()`, `GetMachine()` |
| `VCFAMachineNetworkInterface` | `Update()`, `SetSecurityGroups()`, `GetMachine()` |
| `VCFAIaasRequest`, `VCFADeploymentRequest` | `Wait()`, `Refresh()`, `IsSuccessful()`. iaas requests also have `GetMachines()` and `Remove()`; deployment requests have `Cancel()`, `Dismiss()`, `GetEvents()` and `GetLogs()` |
| `VCFARequestEvent`, `VCFADeploymentUserEvent` | `GetLogs()`; `GetRequest()` |

These classes are written by hand. Every other object in the VCF Automation API also has a class, generated from the OpenAPI documents: 108 in all, including block devices (`Resize()`, `NewSnapshot()`, `GetSnapshots()`, `RevertToSnapshot()`, `Promote()`), cloud accounts and zones, flavor, image, storage and network profiles, networks, IP ranges, security groups, load balancers, catalog items (`Request()`), blueprints and their versions (`Release()`, `Restore()`), custom forms and resources, ABX actions (`Run()`, `Release()`), approvals (`Approve()`, `Reject()`), policies, pricing cards, Kubernetes zones, clusters and namespaces, content sources, organizations and users, and onboarding plans. Each one has Get/New/Set/Remove commands where the API supports them, plus a command for each of its other operations. [docs/generated-objects.md](docs/generated-objects.md) lists every class, method and command.

```powershell
Get-VCFAMachine -Name web01 | Get-VCFAMachineDisk | ForEach-Object { $_.GetBlockDevice().Resize(40) }
Get-VCFABlockDevice -Name data* | Resize-VCFABlockDevice -CapacityInGB 40 -WaitForCompletion
Get-VCFAApproval | Approve-VCFAApproval -Comment 'Approved for Q3'
Get-VCFABlueprint -Name 'web' | Get-VCFABlueprintVersion | Where-Object Version -eq '2.0' | Publish-VCFABlueprintVersion
```

Machines from `Get-VCFAMachine` also carry details from their deployment: `OwnedBy` and `OwnerType` (the deployment's owner; the iaas owner for a machine without a deployment), `Origin` (`DEPLOYED`, `ONBOARDED`, `MIGRATED` or `DISCOVERED`; empty without a deployment), and `OsType` and `OperatingSystem` (from the machine's custom properties, or its deployment resource). They cost one extra call per 25 deployments; `-SkipDeploymentDetails` leaves them out, and `$Machine.LoadDeploymentDetails()` loads them later.

```powershell
Get-VCFAMachine | Where-Object Origin -eq 'ONBOARDED' | Format-Table Name, OwnedBy, OsType, OperatingSystem
```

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

The same routing applies to `RevertToSnapshot()`/`Restore-VCFAMachineSnapshot`, `RemoveSnapshot()`/`Remove-VCFAMachineSnapshot` and `Remove()`/`Remove-VCFAMachine`. A deployed machine is deleted by deleting its deployment resource, which the server runs as a Delete day-2 action. Disk attach and detach, network interface changes, `Set-VCFAMachine`, `Unregister-VCFAMachine` and `New-VCFAMachine` always use the IaaS API: there is no day-2 action with matching inputs, and their help says so.

`Auto` never falls back to the IaaS API for a machine in a deployment. If the resource or action can't be found, or a policy doesn't entitle you to the action, the call fails and the error lists the actions that are available. Use `Invoke-VCFADeploymentAction` or `InvokeAction()` for custom actions and for inputs the built-in methods don't cover.

### Several servers

```powershell
$prod = Connect-VCFAServer -Server vcfa-prod.corp.local -Credential $cred
$lab  = Connect-VCFAServer -Server vcfa-lab.corp.local  -Credential $cred -NotDefault
Get-VCFADeployment -Server $lab
```

Objects remember their connection, so methods called on them always go back to the server they came from. PowerVCFA renews the access token automatically before it expires.

## Command status

- **Class-based:**
  - Connections and requests: `Connect-`/`Disconnect-VCFAServer`, `Invoke-VCFARestMethod`, `Wait-VCFARequest`, `Get-`/`Remove-VCFARequest`
  - Machines: `Get-`/`New-`/`Set-`/`Remove-`/`Unregister-VCFAMachine`, `Start-`/`Stop-`/`Restart-`/`Suspend-VCFAMachine`, `Stop-`/`Restart-VCFAMachineGuestOS`, `Resize-VCFAMachine`
  - Machine parts: `Get-`/`New-`/`Restore-`/`Remove-VCFAMachineSnapshot`, `Get-VCFAMachineDisk`, `New-`/`Remove-VCFAMachineAttachedDisk`, `Get-`/`Set-VCFAMachineNetworkInterface`
  - Deployments: `Get-`/`Set-`/`Remove-VCFADeployment`, `Test-VCFADeploymentName`, `Get-VCFADeploymentHistory`, `Get-VCFADeploymentExpense`, `Get-`/`Remove-VCFADeploymentResource`, `Get-`/`Invoke-VCFADeploymentAction`
  - Deployment requests: `Get-`/`Stop-`/`Hide-VCFADeploymentRequest`, `Get-VCFADeploymentRequestEvent`, `Get-VCFADeploymentRequestLog`
  - Projects: `Get-`/`New-`/`Set-`/`Remove-VCFAProject`, `Get-`/`Set-`/`Add-`/`Remove-VCFAProjectZoneAssignment`, `Get-`/`Set-VCFAProjectResourceTag`, `Add-`/`Remove-`/`Sync-VCFAProjectPrincipal`
  - Approvals: `Approve-`/`Deny-VCFAApproval`
- **Generated, class-based:** about 400 commands for the other objects, plus commands for service-level operations such as `Test-VCFABlueprint`, `Import-`/`Export-VCFAAbxAction`, `Sync-VCFAContentSource`, `Get-VCFAImage` and `Get-VCFAFlavor`. See [docs/generated-objects.md](docs/generated-objects.md).
- **Inherited from PowervRA:** 21 commands, renamed from `*-vRA*` to `*-VCFA*`. They return plain `PSCustomObject`s. Most are kept because they take friendlier parameters than the generated equivalent (`New-VCFACloudAccountvSphere`, `New-VCFANetworkProfile`, `New-VCFAVirtualDisk`, `Resize-VCFAVirtualDisk`, ...); the generated class and its methods cover the same operations. The Code Stream (Pipelines) commands have no OpenAPI document in the spec set.

To see how much of the API is covered, run `tools/Get-VCFAApiCoverage.ps1` against your server's OpenAPI documents.

## Development

```powershell
Invoke-Pester -Path ./tests/Unit -Output Detailed     # offline unit tests (Pester 5)
./tools/build.ps1 -Task Build                          # lint, manifest, release folder
python tools/codegen/generate.py --specs <folder> --plan  # what the generator would write, and API coverage
python tools/codegen/generate.py --specs <folder>         # regenerate classes, commands, views, tests, docs
```

The generator reads the OpenAPI documents (`*_swagger.json`/`.yaml`, downloaded from your appliance into a folder outside the repository; they name your servers) and the object table in `tools/codegen/objects.py`. To change a generated class or command, change the table or the generator and run it again: generated files are overwritten. YAML documents need `pip install pyyaml`.

The design and the rules for contributors are in [docs/design/class-model.md](docs/design/class-model.md).

## Credits

PowerVCFA started from PowervRA by Jakku Labs and its contributors. Both projects are released under the MIT License.
