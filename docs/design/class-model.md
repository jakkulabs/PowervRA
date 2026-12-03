# PowerVCFA design: the class model

Audience: PowerVCFA contributors

## Decisions

- **PowerShell 7.4+ only.** This allows PowerShell classes and PowerShell 7 web cmdlet features such as `-SkipCertificateCheck` and `-SslProtocol`. It also removes the Windows PowerShell `ServicePointManager` and certificate-policy workarounds PowervRA carried.
- **Objects are PowerShell classes.** Typed properties, method overloads that show in IntelliSense, enums, and parameters that bind by class type.
- **Behaviour lives in class methods; cmdlets are thin.** A cmdlet resolves its input, asks for confirmation, calls methods and writes errors. So `$vm.PowerOff()` and `Stop-VCFAMachine` always do the same thing.
- **Commands are named `<Verb>-VCFA<Noun>`.** Every command inherited from PowervRA was renamed from `*-vRA*`.
- **Machine operations use day-2 actions when the machine belongs to a deployment**, so policies and approvals apply. See [Machine operations](#machine-operations).

## Layout

```
src/
  PowerVCFA.psd1          manifest (PowerShellVersion 7.4, Core)
  PowerVCFA.psm1          loader (the same file in development and in release)
  Classes/                NN-Name.ps1, loaded as ONE script in file-name order
    00-Enums.ps1            VCFAPowerState, VCFARequestState, VCFAMachineOperationRoute, VCFAApiException
    01-VCFAConnection.ps1   session + the only HTTP code
    02-VCFAObject.ps1       base class, VCFARequest, VCFAIaasRequest, VCFADeploymentRequest
    10-VCFAProject.ps1
    20-VCFADeployment.ps1   VCFADeployment, VCFADeploymentResource, VCFADeploymentAction
    30-VCFAMachine.ps1
  Functions/Private/      connection registry, error conversion, resolvers, argument completers
  Functions/Public/<service>/
  Formats/                table views, keyed by class name
tests/Unit/               Pester 5, offline (Invoke-RestMethod is mocked)
tools/                    build, Get-VCFAApiCoverage.ps1
```

### Why the loader reads the class files as one script

PowerShell parses each `.ps1` file separately. A class that refers to a class in another file, such as `[VCFADeployment] GetDeployment()` on `VCFAMachine`, would fail to parse. The loader joins `Classes/*.ps1` and runs the result as one script block, so circular references (Machine ↔ Deployment ↔ Project) work.

Types defined this way are not exported by `using module`. The loader registers every class and enum as a **type accelerator**, so `[VCFAMachine]` works after a plain `Import-Module`. This is the approach `about_Classes` documents, and `OnRemove` removes the accelerators again.

The release build copies the same files. There is no concatenation step, so development and release load the module the same way.

## Classes

```
VCFAConnection                        Server, User, ApiVersion, TokenExpiresAt, IsConnected
                                      Request / Get / GetPages / GetItems / BuildUri / RefreshAccessToken
VCFAObject                            Id, Name, Server, ExtensionData, (hidden) Connection; Refresh()
 ├─ VCFAProject
 ├─ VCFADeployment
 ├─ VCFADeploymentResource
 ├─ VCFADeploymentAction
 ├─ VCFAMachine
 └─ VCFARequest                       State (VCFARequestState), Status (raw), Message; Wait(), IsComplete(), IsSuccessful()
     ├─ VCFAIaasRequest               /iaas/api/request-tracker
     └─ VCFADeploymentRequest         /deployment/api/requests; Cancel(), Dismiss()
```

### Rules for a new class

1. Derive from `VCFAObject` and take exactly `(psobject data, VCFAConnection connection)` in the constructor, plus any extra arguments you need. **Never add a 0- or 1-argument public constructor.** PowerShell would then convert unrelated objects, such as a hashtable or a deployment, into your type during parameter binding.
2. Override `SelfPath()` (the GET path for the object) and `Populate($Data)` (API fields to typed properties). `Refresh()` then works without more code.
3. Do not give properties default values. The base constructor calls `Populate()` first, and a default could overwrite what it set.
4. Name properties in PascalCase. Use `[Nullable[datetime]]` for dates (via `[VCFAObject]::ToDate`), enums for closed sets (with an `Unknown` fallback so a new server value cannot break object creation), and `[hashtable]` for key/value data. Leave everything else in `ExtensionData`.
5. Add static `Get($Connection, $Id)` and `Query($Connection, ...)` lookups. Other classes and cmdlets use these, never raw paths.
6. Methods that start long-running work return a `VCFARequest` subclass and do not wait. Callers chain `.Wait()`.
7. Number the file so base classes load first, and add a table view to `Formats/PowerVCFA.Format.ps1xml`.

Note: `[Nullable[datetime]]` properties come back unwrapped. Use `$x.CreatedAt.ToLocalTime()`, not `$x.CreatedAt.Value...`.

## Cmdlets

A cmdlet calls class methods and adds the parts that belong to the command line: binding, confirmation, waiting, and error records.

### Binding rules (enforced by tests)

- **Objects bind by type**, for example `[VCFAMachine[]]$Machine` with `ValueFromPipeline`.
- **No `ValueFromPipelineByPropertyName` on `-Id`.** Every class has an `Id`, so a piped deployment would bind its own id as a machine id.
- **Commands that change state take `-Id` only as a named parameter, never from the pipeline.** Otherwise PowerShell's last-resort conversion turns any piped object into a string through `ToString()`, and the command acts on that string. Read-only `Get-` commands may accept ids from the pipeline.
- `-Server` takes a `VCFAConnection` or a name. Commands that take objects use the object's own connection.

### Other rules

- `SupportsShouldProcess`, with `ConfirmImpact='High'` for anything destructive or disruptive, plus `-Force`. Methods do not prompt.
- Wrap each item's work in `try { } catch { $PSCmdlet.WriteError((ConvertTo-VCFAErrorRecord $_ -TargetObject $Item)) }`. This unwraps the `MethodInvocationException` PowerShell puts around exceptions from class methods, so users see the API message, an `ErrorId` like `VCFA.Api.404`, a matching category, and a `VCFAApiException` with `StatusCode`. It also lets one failure in a pipeline not stop the rest.
- For `-WaitForCompletion`, call `Complete-VCFARequest`. It returns the refreshed target on success, and writes an error and returns the request on failure.
- Put a `# VCFA-API: METHOD /path` line above the function for every operation it calls. `tools/Get-VCFAApiCoverage.ps1` reads these lines.

## Machine operations

`VCFAMachine` power, resize and snapshot methods return a `VCFARequest`. Their last, optional argument is a `VCFAMachineOperationRoute`, and the cmdlets expose it as `-Route`:

- `Auto` (default): a day-2 action if `DeploymentId` is set, otherwise the IaaS operation.
- `DeploymentAction`: always a day-2 action; throws if the machine is not in a deployment.
- `IaasApi`: always `POST /iaas/api/machines/{id}/operations/...`. This bypasses policies.

**No silent fallback.** With `Auto`, a deployed machine never falls back to the IaaS API: that would quietly bypass the policy an administrator set. If the resource or action is missing, the method throws and tells the user to choose `IaasApi` explicitly.

The day-2 route has three steps:

1. **Find the resource.** `GetDeploymentResource()` lists the deployment's resources and calls `FindResource`, which tries these signals in order:
   1. `properties.resourceId` equals the machine id.
   2. `properties.resourceLink` or `properties.id` ends in `/<machine id>`.
   3. A single machine-type resource whose `properties.resourceName` equals the machine name.
   4. The only machine-type resource in the deployment.

   It never guesses between several candidates. The result is cached on the object until `Refresh()`.
2. **Find the action.** The resource's actions are listed. The first match wins: the id `<resource type>.<suffix>` exactly, then any id ending in `.<suffix>`. The suffixes are `PowerOn`, `PowerOff`, `Shutdown`, `Reboot`, `Reset`, `Suspend`, `Resize`, and `Snapshot.Create` or `CreateSnapshot`. The server leaves out actions the user is not entitled to, so "not found" also covers "not allowed by policy".
3. **Map the inputs (resize and snapshot).** The action's `schema.properties` gives the input names. Each value maps to the first known candidate, for example CPU to `cpuCount`, `cpu` or `numCpus`, and memory to `totalMemoryMB`, `memoryInMB`, `memoryMB` or `memory`. If the list leaves out the schema, the action is fetched on its own. If no candidate matches, the error lists the action's inputs.

Cmdlets look up machines given by `-Id`, rather than building a stub object, because the route depends on `deploymentId`.

**To verify against a live server:** the resource properties used for matching, the action ids on each cloud type (vSphere, AWS, Azure, GCP), and the resize and snapshot input names. They follow vRA 8.x. Adjust the candidates in `30-VCFAMachine.ps1` if VCF Automation 9 differs.

## Connection layer

- **Plain array responses**, such as action lists, are flattened by `GetItems`.
- **Paging.** `GetPages` follows both styles the API uses: Spring (`content` + `last`, then `page`/`size`) and OData (`content` + `totalElements`, then `$skip`/`$top`, used by `/iaas/api`). An explicit `page`, `$top` or `$skip` from the caller returns only that page. Results are collected in memory; a streaming variant can be added if very large lists need it.
- **apiVersion.** It is pinned per service in `[VCFAConnection]::ApiVersions`. `Invoke-VCFARestMethod` sends none unless asked, so inherited commands see the same responses as before.
- **Tokens.** The access token is renewed `RefreshMarginSeconds` before its JWT `exp`, and once more after a 401. The refresh token (or API token) is kept as a `SecureString`. The access token is a hidden property.
- **Connections.** They are tracked in module scope. The newest is the default unless `-NotDefault` is used, and they are mirrored to `$global:DefaultVCFAServer(s)` as PowerCLI does. `Disconnect-VCFAServer` marks a connection closed, so objects that still hold it fail clearly.

## Known quirks

- **Editor and PSScriptAnalyzer report "Unable to find type"** in class files, because each file is analysed on its own. `TypeNotFound` is excluded in `tools/PSScriptAnalyzerSettings.psd1`. The module itself loads correctly.
- **Reloading after changing a class.** `Import-Module -Force` defines new types. Objects created before the reload belong to the old types and will not bind to the new parameters. Start a new session after changing classes.
- **`-ErrorVariable` also captures exceptions a cmdlet caught internally**, in addition to the record the cmdlet wrote. This is PowerShell behaviour. Tests read the last record.

## Porting an inherited PowervRA command

1. Add or extend the class: properties, `Populate`, `SelfPath`, lookups and methods.
2. Rewrite the cmdlet to resolve its input → call the method → write errors, following the binding rules above.
3. Add a format view, a `# VCFA-API:` annotation and unit tests: the URI and body sent, binding, `-WhatIf`, and the output type.
4. Inherited commands still use `ValueFromPipelineByPropertyName` on `-Id`. Until they are ported, piping class objects into them binds by `Id`, so be careful with the inherited `Remove-`/`Update-` commands.

## Roadmap

| Phase | Area | Classes |
|---|---|---|
| 1 ✅ | core, deployments, machines, projects, requests | see above |
| 2 | catalog | CatalogItem (`Request()`), CatalogSource, Entitlement; DeploymentRequest events and logs |
| 3 | iaas infrastructure | CloudAccount, CloudZone, FlavorProfile, ImageProfile, StorageProfile, NetworkProfile, Network, IPRange, SecurityGroup, LoadBalancer, Disk, Tag, fabric objects |
| 4 | templates and forms | Blueprint/Template (`Release()`, `Validate()`, `Deploy()`), PropertyGroup, CustomForm |
| 5 | extensibility and governance | AbxAction (`Run()`), ApprovalRequest (`Approve()`, `Reject()`), Policy, DeploymentLimit |
| 6 | the rest | Kubernetes (cmx), content sources, onboarding/relocation, pricing, identity |

## Open questions

1. **VCF Automation 9 authentication and tenancy.** `Connect-VCFAServer` uses the 8.x login flow (`/csp/gateway/am/api/login`, then `/iaas/api/login`). Check this against a VCF Automation 9 tenant, and decide whether connections need an organization parameter.
2. **Code Stream (Pipelines) commands.** They are inherited, but no Pipelines OpenAPI document is in the spec set. Keep, test, or remove them.
3. **Publishing.** The PowerShell Gallery name, a repository URL to replace the `<owner>` placeholders, and CI updates (the workflow still uses older action versions inherited from PowervRA).
