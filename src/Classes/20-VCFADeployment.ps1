# ------------------------------------------------------------------------------------------------
# Deployments, their resources, and day-2 actions (deployment API, /deployment/api)
#
# Day-2 actions differ per deployment and resource type and include custom and ABX actions, so
# they are discovered from the server (GetActions) rather than built in. Requests made through
# InvokeAction go through Service Broker, so day-2 policies and approvals apply.
# ------------------------------------------------------------------------------------------------

class VCFADeployment : VCFAObject {

    [string]$Description
    [string]$Status
    [string]$ProjectId
    [string]$ProjectName
    [string]$OwnedBy
    [string]$CreatedBy
    [Nullable[datetime]]$CreatedAt
    [Nullable[datetime]]$LastUpdatedAt
    [Nullable[datetime]]$LeaseExpireAt
    [string]$BlueprintId
    [string]$BlueprintVersion
    [string]$CatalogItemId
    [string]$CatalogItemVersion
    [hashtable]$Inputs
    [string]$LastRequestStatus

    VCFADeployment([psobject]$Data, [VCFAConnection]$Connection) : base($Data, $Connection) { }

    hidden [string] SelfPath() { return "/deployment/api/deployments/$($this.Id)?expandProject=true&expandLastRequest=true" }

    hidden [void] Populate([psobject]$Data) {
        $this.Description = $Data.description
        $this.Status = $Data.status
        $this.ProjectId = $Data.projectId
        $this.ProjectName = $Data.project.name
        $this.OwnedBy = $Data.ownedBy
        $this.CreatedBy = $Data.createdBy
        $this.CreatedAt = [VCFAObject]::ToDate($Data.createdAt)
        $this.LastUpdatedAt = [VCFAObject]::ToDate($Data.lastUpdatedAt)
        $this.LeaseExpireAt = [VCFAObject]::ToDate($Data.leaseExpireAt)
        $this.BlueprintId = $Data.blueprintId
        $this.BlueprintVersion = $Data.blueprintVersion
        $this.CatalogItemId = $Data.catalogItemId
        $this.CatalogItemVersion = $Data.catalogItemVersion
        $this.Inputs = [VCFAObject]::ToHashtable($Data.inputs)
        $this.LastRequestStatus = $Data.lastRequest.status
    }

    # ============================================================================ navigation

    [VCFADeploymentResource[]] GetResources() { return $this.GetResources([string[]]@()) }

    [VCFADeploymentResource[]] GetResources([string[]]$ResourceTypes) {
        $Query = @{}
        if ($ResourceTypes) { $Query.resourceTypes = $ResourceTypes }
        $Connection = $this.Connection
        $DeploymentId = $this.Id
        return @($Connection.GetItems("/deployment/api/deployments/$DeploymentId/resources", $Query) | ForEach-Object {
            [VCFADeploymentResource]::new($_, $Connection, $DeploymentId)
        })
    }

    [VCFAMachine[]] GetMachines() {
        return [VCFAMachine]::Query($this.Connection, "deploymentId eq '$($this.Id)'")
    }

    [VCFAProject] GetProject() {
        if (-not $this.ProjectId) { return $null }
        return [VCFAProject]::Get($this.Connection, $this.ProjectId)
    }

    [VCFADeploymentRequest[]] GetRequests() {
        $Connection = $this.Connection
        return @($Connection.GetItems("/deployment/api/deployments/$($this.Id)/requests", $null) | ForEach-Object { [VCFADeploymentRequest]::new($_, $Connection) })
    }

    # ============================================================================ day-2 actions

    [VCFADeploymentAction[]] GetActions() {
        return [VCFADeploymentAction]::List($this.Connection, $this.Id, $null)
    }

    [VCFADeploymentAction] GetAction([string]$ActionId) {
        return [VCFADeploymentAction]::Get($this.Connection, $this.Id, $null, $ActionId)
    }

    [VCFADeploymentRequest] InvokeAction([string]$ActionId) { return $this.InvokeAction($ActionId, @{}, $null) }

    [VCFADeploymentRequest] InvokeAction([string]$ActionId, [hashtable]$Inputs) { return $this.InvokeAction($ActionId, $Inputs, $null) }

    [VCFADeploymentRequest] InvokeAction([string]$ActionId, [hashtable]$Inputs, [string]$Reason) {
        return $this.GetAction($ActionId).Invoke($Inputs, $Reason)
    }

    [VCFADeploymentRequest] PowerOn() { return $this.InvokeAction('Deployment.PowerOn') }

    [VCFADeploymentRequest] PowerOff() { return $this.InvokeAction('Deployment.PowerOff') }

    [VCFADeploymentRequest] Delete() { return $this.Delete($false) }

    # --- $Force asks the server to remove the deployment even if deleting its resources fails
    [VCFADeploymentRequest] Delete([bool]$Force) {
        $Query = @{}
        if ($Force) { $Query.forceDelete = $true }
        $Response = $this.Connection.Request('DELETE', "/deployment/api/deployments/$($this.Id)", $Query, $null)
        return [VCFADeploymentRequest]::new($Response, $this.Connection)
    }

    # ============================================================================ lookups

    static [VCFADeployment] Get([VCFAConnection]$Connection, [string]$Id) {
        $Data = $Connection.Request('GET', "/deployment/api/deployments/$Id", @{ expandProject = $true; expandLastRequest = $true }, $null)
        return [VCFADeployment]::new($Data, $Connection)
    }

    # --- $Query: deployment API list parameters, e.g. @{ projects = 'id'; status = 'CREATE_FAILED'; search = 'web' }
    static [VCFADeployment[]] Query([VCFAConnection]$Connection, [hashtable]$Query) {
        $Merged = @{ expandProject = $true; expandLastRequest = $true }
        if ($Query) { foreach ($Key in $Query.Keys) { $Merged[$Key] = $Query[$Key] } }
        return @($Connection.GetItems('/deployment/api/deployments', $Merged) | ForEach-Object { [VCFADeployment]::new($_, $Connection) })
    }
}

class VCFADeploymentResource : VCFAObject {

    [string]$Type
    [string]$DeploymentId
    [string]$ProjectId
    [string]$SyncStatus
    [string]$Origin
    [Nullable[datetime]]$CreatedAt
    [psobject]$Properties

    VCFADeploymentResource([psobject]$Data, [VCFAConnection]$Connection) : base($Data, $Connection) { }

    # --- Older servers leave deploymentId off resources listed under a deployment
    VCFADeploymentResource([psobject]$Data, [VCFAConnection]$Connection, [string]$DeploymentId) : base($Data, $Connection) {
        if (-not $this.DeploymentId) { $this.DeploymentId = $DeploymentId }
    }

    hidden [string] SelfPath() { return "/deployment/api/deployments/$($this.DeploymentId)/resources/$($this.Id)" }

    hidden [void] Populate([psobject]$Data) {
        $this.Type = $Data.type
        if ($Data.deploymentId) { $this.DeploymentId = $Data.deploymentId }
        $this.ProjectId = $Data.projectId
        $this.SyncStatus = $Data.syncStatus
        $this.Origin = $Data.origin
        $this.CreatedAt = [VCFAObject]::ToDate($Data.createdAt)
        $this.Properties = $Data.properties
    }

    [VCFADeployment] GetDeployment() { return [VCFADeployment]::Get($this.Connection, $this.DeploymentId) }

    [VCFADeploymentAction[]] GetActions() {
        return [VCFADeploymentAction]::List($this.Connection, $this.DeploymentId, $this.Id)
    }

    [VCFADeploymentAction] GetAction([string]$ActionId) {
        return [VCFADeploymentAction]::Get($this.Connection, $this.DeploymentId, $this.Id, $ActionId)
    }

    [VCFADeploymentRequest] InvokeAction([string]$ActionId) { return $this.InvokeAction($ActionId, @{}, $null) }

    [VCFADeploymentRequest] InvokeAction([string]$ActionId, [hashtable]$Inputs) { return $this.InvokeAction($ActionId, $Inputs, $null) }

    [VCFADeploymentRequest] InvokeAction([string]$ActionId, [hashtable]$Inputs, [string]$Reason) {
        return $this.GetAction($ActionId).Invoke($Inputs, $Reason)
    }
}

class VCFADeploymentAction : VCFAObject {

    [string]$DisplayName
    [string]$Description
    [bool]$Valid
    [string]$ActionType
    [psobject]$InputSchema
    [string]$TargetDeploymentId
    [string]$TargetResourceId

    VCFADeploymentAction([psobject]$Data, [VCFAConnection]$Connection, [string]$DeploymentId, [string]$ResourceId) : base($Data, $Connection) {
        $this.TargetDeploymentId = $DeploymentId
        $this.TargetResourceId = $ResourceId
    }

    hidden [void] Populate([psobject]$Data) {
        $this.DisplayName = $Data.displayName
        $this.Description = $Data.description
        $this.Valid = $Data.valid -ne $false
        $this.ActionType = $Data.actionType
        $this.InputSchema = $Data.schema
    }

    hidden [string] BasePath() {
        if ($this.TargetResourceId) { return "/deployment/api/deployments/$($this.TargetDeploymentId)/resources/$($this.TargetResourceId)" }
        return "/deployment/api/deployments/$($this.TargetDeploymentId)"
    }

    hidden [string] SelfPath() { return "$($this.BasePath())/actions/$($this.Id)" }

    [VCFADeploymentRequest] Invoke() { return $this.Invoke(@{}, $null) }

    [VCFADeploymentRequest] Invoke([hashtable]$Inputs) { return $this.Invoke($Inputs, $null) }

    [VCFADeploymentRequest] Invoke([hashtable]$Inputs, [string]$Reason) {
        if (-not $this.Valid) {
            Write-Warning -Message "Action $($this.Id) is not currently valid for this target; the server may reject it"
        }
        $Body = @{ actionId = $this.Id; inputs = $(if ($Inputs) { $Inputs } else { @{} }) }
        if ($Reason) { $Body.reason = $Reason }
        $Response = $this.Connection.Request('POST', "$($this.BasePath())/requests", $null, $Body)
        return [VCFADeploymentRequest]::new($Response, $this.Connection)
    }

    [string] ToString() { return $this.Id }

    # --- $ResourceId empty = actions on the deployment itself
    static [VCFADeploymentAction[]] List([VCFAConnection]$Connection, [string]$DeploymentId, [string]$ResourceId) {
        $Path = "/deployment/api/deployments/$DeploymentId"
        if ($ResourceId) { $Path += "/resources/$ResourceId" }
        return @($Connection.GetItems("$Path/actions", $null) | ForEach-Object { [VCFADeploymentAction]::new($_, $Connection, $DeploymentId, $ResourceId) })
    }

    static [VCFADeploymentAction] Get([VCFAConnection]$Connection, [string]$DeploymentId, [string]$ResourceId, [string]$ActionId) {
        $Path = "/deployment/api/deployments/$DeploymentId"
        if ($ResourceId) { $Path += "/resources/$ResourceId" }
        return [VCFADeploymentAction]::new($Connection.Get("$Path/actions/$ActionId"), $Connection, $DeploymentId, $ResourceId)
    }
}
