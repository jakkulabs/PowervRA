# ------------------------------------------------------------------------------------------------
# VCFAMachine (iaas /iaas/api/machines)
#
# Operations (power, resize, snapshot) follow a VCFAMachineOperationRoute; the default is Auto:
#
#   Machine belongs to a deployment  ->  the matching day-2 action on its deployment resource
#                                        (Service Broker: day-2 policies and approvals apply)
#                                        returns VCFADeploymentRequest
#   Machine has no deployment        ->  the iaas API, /iaas/api/machines/{id}/operations/*
#                                        returns VCFAIaasRequest
#
# Auto never falls back to the iaas API for a machine that belongs to a deployment. If its
# deployment resource or the action cannot be found (for example, policy does not entitle the user
# to it), the operation fails. Bypassing policies needs an explicit IaasApi route.
# ------------------------------------------------------------------------------------------------

class VCFAMachine : VCFAObject {

    [VCFAPowerState]$PowerState
    [string]$Address
    [string]$Hostname
    [string]$ProjectId
    [string]$DeploymentId
    [string]$ProvisioningStatus
    [string]$ExternalId
    [string]$ExternalRegionId
    [string]$ExternalZoneId
    [string[]]$CloudAccountIds
    [string]$Description
    [hashtable]$Tags
    [hashtable]$CustomProperties
    [Nullable[datetime]]$CreatedAt
    [Nullable[datetime]]$UpdatedAt

    hidden [VCFADeploymentResource]$DeploymentResourceCache

    VCFAMachine([psobject]$Data, [VCFAConnection]$Connection) : base($Data, $Connection) { }

    hidden [string] SelfPath() { return "/iaas/api/machines/$($this.Id)" }

    hidden [void] Populate([psobject]$Data) {
        $this.PowerState = [VCFAMachine]::ParsePowerState($Data.powerState)
        $this.Address = $Data.address
        $this.Hostname = $Data.hostname
        $this.ProjectId = $Data.projectId
        $this.DeploymentId = $Data.deploymentId
        $this.ProvisioningStatus = $Data.provisioningStatus
        $this.ExternalId = $Data.externalId
        $this.ExternalRegionId = $Data.externalRegionId
        $this.ExternalZoneId = $Data.externalZoneId
        $this.CloudAccountIds = @($Data.cloudAccountIds)
        $this.Description = $Data.description
        $this.Tags = [VCFAObject]::TagsToHashtable($Data.tags)
        $this.CustomProperties = [VCFAObject]::ToHashtable($Data.customProperties)
        $this.CreatedAt = [VCFAObject]::ToDate($Data.createdAt)
        $this.UpdatedAt = [VCFAObject]::ToDate($Data.updatedAt)
        $this.DeploymentResourceCache = $null
    }

    static [VCFAPowerState] ParsePowerState([string]$Value) {
        switch ($Value) {
            'ON'        { return [VCFAPowerState]::On }
            'OFF'       { return [VCFAPowerState]::Off }
            'GUEST_OFF' { return [VCFAPowerState]::GuestOff }
            'SUSPEND'   { return [VCFAPowerState]::Suspended }
        }
        return [VCFAPowerState]::Unknown
    }

    # ============================================================================ power

    [VCFARequest] PowerOn()  { return $this.PowerOn([VCFAMachineOperationRoute]::Auto) }
    [VCFARequest] PowerOn([VCFAMachineOperationRoute]$Route)  { return $this.SimpleOperation('power-on', @('PowerOn'), $Route) }

    # --- Hard power off. Shutdown() asks the guest OS instead.
    [VCFARequest] PowerOff() { return $this.PowerOff([VCFAMachineOperationRoute]::Auto) }
    [VCFARequest] PowerOff([VCFAMachineOperationRoute]$Route) { return $this.SimpleOperation('power-off', @('PowerOff'), $Route) }

    [VCFARequest] Shutdown() { return $this.Shutdown([VCFAMachineOperationRoute]::Auto) }
    [VCFARequest] Shutdown([VCFAMachineOperationRoute]$Route) { return $this.SimpleOperation('shutdown', @('Shutdown'), $Route) }

    [VCFARequest] Reboot()   { return $this.Reboot([VCFAMachineOperationRoute]::Auto) }
    [VCFARequest] Reboot([VCFAMachineOperationRoute]$Route)   { return $this.SimpleOperation('reboot', @('Reboot'), $Route) }

    # --- Hard reset. Reboot() asks the guest OS instead.
    [VCFARequest] Reset()    { return $this.Reset([VCFAMachineOperationRoute]::Auto) }
    [VCFARequest] Reset([VCFAMachineOperationRoute]$Route)    { return $this.SimpleOperation('reset', @('Reset'), $Route) }

    [VCFARequest] Suspend()  { return $this.Suspend([VCFAMachineOperationRoute]::Auto) }
    [VCFARequest] Suspend([VCFAMachineOperationRoute]$Route)  { return $this.SimpleOperation('suspend', @('Suspend'), $Route) }

    # ============================================================================ resize

    [VCFARequest] Resize([int]$CpuCount, [int]$MemoryMB) { return $this.Resize($CpuCount, $MemoryMB, [VCFAMachineOperationRoute]::Auto) }

    [VCFARequest] Resize([int]$CpuCount, [int]$MemoryMB, [VCFAMachineOperationRoute]$Route) {
        if ($this.UseDeploymentAction($Route)) {
            $Action = [VCFAMachine]::WithSchema($this.FindAction(@('Resize')))
            $Inputs = @{}
            $Inputs[[VCFAMachine]::InputName($Action, @('cpuCount', 'cpu', 'numCpus'), 'the CPU count')] = $CpuCount
            $Inputs[[VCFAMachine]::InputName($Action, @('totalMemoryMB', 'memoryInMB', 'memoryMB', 'memory'), 'the memory size')] = $MemoryMB
            return $Action.Invoke($Inputs, $null)
        }
        return $this.Operation('resize', @{ cpuCount = $CpuCount; memoryInMB = $MemoryMB }, $null)
    }

    [VCFARequest] Resize([string]$FlavorName) { return $this.Resize($FlavorName, [VCFAMachineOperationRoute]::Auto) }

    [VCFARequest] Resize([string]$FlavorName, [VCFAMachineOperationRoute]$Route) {
        if ($this.UseDeploymentAction($Route)) {
            $Action = [VCFAMachine]::WithSchema($this.FindAction(@('Resize')))
            $Inputs = @{}
            $Inputs[[VCFAMachine]::InputName($Action, @('flavor', 'flavorName', 'size'), 'the flavor')] = $FlavorName
            return $Action.Invoke($Inputs, $null)
        }
        return $this.Operation('resize', @{ flavorName = $FlavorName }, $null)
    }

    # ============================================================================ snapshots

    [VCFARequest] NewSnapshot([string]$SnapshotName) {
        return $this.NewSnapshot($SnapshotName, $null, $false, [VCFAMachineOperationRoute]::Auto)
    }

    [VCFARequest] NewSnapshot([string]$SnapshotName, [string]$Description, [bool]$IncludeMemory) {
        return $this.NewSnapshot($SnapshotName, $Description, $IncludeMemory, [VCFAMachineOperationRoute]::Auto)
    }

    [VCFARequest] NewSnapshot([string]$SnapshotName, [string]$Description, [bool]$IncludeMemory, [VCFAMachineOperationRoute]$Route) {
        if ($this.UseDeploymentAction($Route)) {
            $Action = [VCFAMachine]::WithSchema($this.FindAction(@('Snapshot.Create', 'CreateSnapshot')))
            $Inputs = @{}
            $Inputs[[VCFAMachine]::InputName($Action, @('name', 'snapshotName'), 'the snapshot name')] = $SnapshotName
            if ($Description) {
                $Inputs[[VCFAMachine]::InputName($Action, @('description', 'snapshotDescription'), 'the snapshot description')] = $Description
            }
            if ($IncludeMemory) {
                $Inputs[[VCFAMachine]::InputName($Action, @('includeMemory', 'snapshotMemory', 'saveMemory', 'memory'), 'including memory')] = $true
            }
            return $Action.Invoke($Inputs, $null)
        }
        $Body = @{ name = $SnapshotName; snapshotMemory = $IncludeMemory }
        if ($Description) { $Body.description = $Description }
        return $this.Operation('snapshots', $null, $Body)
    }

    # ============================================================================ routing

    hidden [bool] UseDeploymentAction([VCFAMachineOperationRoute]$Route) {
        switch ($Route) {
            'IaasApi' { return $false }
            'DeploymentAction' {
                if (-not $this.DeploymentId) {
                    throw "Machine $this does not belong to a deployment, so it has no day-2 actions. Use the IaasApi route"
                }
                return $true
            }
        }
        return [bool]$this.DeploymentId
    }

    hidden [VCFARequest] SimpleOperation([string]$Operation, [string[]]$ActionSuffixes, [VCFAMachineOperationRoute]$Route) {
        if ($this.UseDeploymentAction($Route)) {
            return $this.FindAction($ActionSuffixes).Invoke(@{}, $null)
        }
        return $this.Operation($Operation, $null, $null)
    }

    # --- iaas API: POST /iaas/api/machines/{id}/operations/{operation}. Bypasses day-2 policies.
    hidden [VCFAIaasRequest] Operation([string]$Operation, [hashtable]$Query, [object]$Body) {
        $Response = $this.Connection.Request('POST', "/iaas/api/machines/$($this.Id)/operations/$Operation", $Query, $Body)
        return [VCFAIaasRequest]::new($Response, $this.Connection)
    }

    # --- The day-2 action on this machine's deployment resource whose id ends in one of $Suffixes,
    # --- e.g. Cloud.vSphere.Machine.PowerOff. An action the user may not run is not listed by the
    # --- server, so "not found" also covers "not entitled by policy".
    hidden [VCFADeploymentAction] FindAction([string[]]$Suffixes) {
        $Resource = $this.GetDeploymentResource()
        if ($null -eq $Resource) {
            throw ("Could not find the resource for machine $this in deployment $($this.DeploymentId), so the day-2 action could not be run. " +
                   "Use the IaasApi route to call the iaas API directly; day-2 policies and approvals will not apply")
        }
        $Actions = $Resource.GetActions()
        foreach ($Suffix in $Suffixes) {
            $Exact = @($Actions | Where-Object { $_.Id -eq "$($Resource.Type).$Suffix" })
            if ($Exact) { return $Exact[0] }
            $Like = @($Actions | Where-Object { $_.Id -like "*.$Suffix" })
            if ($Like) { return $Like[0] }
        }
        $Available = ($Actions | ForEach-Object { $_.Id }) -join ', '
        if (-not $Available) { $Available = 'none' }
        throw ("No '$($Suffixes[0])' day-2 action is available for machine $this ($($Resource.Type)). " +
               "Day-2 policies may not entitle you to it. Actions available: $Available. " +
               "Use the IaasApi route to call the iaas API directly; day-2 policies and approvals will not apply")
    }

    # --- Action lists may leave out the input schema; the single-action GET includes it
    static [VCFADeploymentAction] WithSchema([VCFADeploymentAction]$Action) {
        if ($null -ne $Action.InputSchema) { return $Action }
        return [VCFADeploymentAction]::Get($Action.Connection, $Action.TargetDeploymentId, $Action.TargetResourceId, $Action.Id)
    }

    # --- The input name an action uses for a value, read from its input schema
    static [string] InputName([VCFADeploymentAction]$Action, [string[]]$Candidates, [string]$Purpose) {
        $Names = @()
        if ($null -ne $Action.InputSchema -and $null -ne $Action.InputSchema.properties) {
            $Names = @($Action.InputSchema.properties.PSObject.Properties.Name)
        }
        # --- No schema returned: use the most common name
        if ($Names.Count -eq 0) { return $Candidates[0] }
        foreach ($Candidate in $Candidates) {
            foreach ($Name in $Names) { if ($Name -eq $Candidate) { return $Name } }
        }
        throw ("Action $($Action.Id) has no input for $Purpose. Its inputs are: $($Names -join ', '). " +
               "Run it with explicit inputs: `$Machine.GetDeploymentResource().InvokeAction('$($Action.Id)', @{ ... })")
    }

    # ============================================================================ navigation

    [VCFADeployment] GetDeployment() {
        if (-not $this.DeploymentId) { return $null }
        return [VCFADeployment]::Get($this.Connection, $this.DeploymentId)
    }

    [VCFAProject] GetProject() {
        if (-not $this.ProjectId) { return $null }
        return [VCFAProject]::Get($this.Connection, $this.ProjectId)
    }

    # --- This machine's resource in its deployment ($null when not found or not in a deployment)
    [VCFADeploymentResource] GetDeploymentResource() {
        if (-not $this.DeploymentId) { return $null }
        if ($null -eq $this.DeploymentResourceCache) {
            $Connection = $this.Connection
            $OwnerId = $this.DeploymentId
            $Resources = @($Connection.GetItems("/deployment/api/deployments/$OwnerId/resources", $null) |
                ForEach-Object { [VCFADeploymentResource]::new($_, $Connection, $OwnerId) })
            $this.DeploymentResourceCache = [VCFAMachine]::FindResource($Resources, $this)
        }
        return $this.DeploymentResourceCache
    }

    # --- Match a machine to its deployment resource. The deployment API does not document a link
    # --- to the iaas machine id, so several signals are tried, most specific first:
    # ---   1. properties.resourceId equals the machine id
    # ---   2. properties.resourceLink or properties.id ends in /<machine id>  (/resources/compute/<id>)
    # ---   3. a machine-type resource whose properties.resourceName is the machine name
    # ---   4. the only machine-type resource in the deployment
    static [VCFADeploymentResource] FindResource([VCFADeploymentResource[]]$Resources, [VCFAMachine]$Machine) {
        foreach ($Resource in $Resources) {
            $Properties = $Resource.Properties
            if ($null -eq $Properties) { continue }
            if ($Properties.resourceId -and "$($Properties.resourceId)" -eq $Machine.Id) { return $Resource }
            foreach ($Link in @($Properties.resourceLink, $Properties.id)) {
                if ($Link -and "$Link".EndsWith("/$($Machine.Id)")) { return $Resource }
            }
        }
        $MachineResources = @($Resources | Where-Object { $_.Type -match 'Machine|Instance' })
        $ByName = @($MachineResources | Where-Object { $_.Properties.resourceName -and $_.Properties.resourceName -eq $Machine.Name })
        if ($ByName.Count -eq 1) { return $ByName[0] }
        if ($MachineResources.Count -eq 1) { return $MachineResources[0] }
        return $null
    }

    # ============================================================================ lookups

    static [VCFAMachine] Get([VCFAConnection]$Connection, [string]$Id) {
        return [VCFAMachine]::new($Connection.Get("/iaas/api/machines/$Id"), $Connection)
    }

    # --- $Filter: an OData $filter expression, e.g. "powerState eq 'ON'"; empty for all machines
    static [VCFAMachine[]] Query([VCFAConnection]$Connection, [string]$Filter) {
        $Query = @{}
        if ($Filter) { $Query['$filter'] = $Filter }
        return @($Connection.GetItems('/iaas/api/machines', $Query) | ForEach-Object { [VCFAMachine]::new($_, $Connection) })
    }
}
