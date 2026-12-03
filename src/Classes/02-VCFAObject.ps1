# ------------------------------------------------------------------------------------------------
# VCFAObject: base class for everything the API returns.
#
#   Typed properties   the fields people use, in PowerShell style (Name, PowerState, CreatedAt)
#   ExtensionData      the full API response, as in PowerCLI, for any field without a typed property
#   Server             the server the object came from
#   Connection         (hidden) the session used by the object's methods
#
# Rules for subclasses:
#   - Constructors take (data, connection). Never add a public 0- or 1-argument constructor:
#     PowerShell would then convert unrelated objects into this type during parameter binding.
#   - Override SelfPath() and Populate(). Refresh() then works without more code.
#   - Do not give subclass properties default values (e.g. [string[]]$Tags = @()). The base
#     constructor calls Populate() first, and a default could overwrite what Populate() set.
#   - Methods hold the behaviour. Cmdlets resolve their input, ask for confirmation, and call methods.
# ------------------------------------------------------------------------------------------------

class VCFAObject {

    [string]$Id
    [string]$Name
    [string]$Server
    [psobject]$ExtensionData
    hidden [VCFAConnection]$Connection

    VCFAObject([psobject]$Data, [VCFAConnection]$Connection) {
        if ($null -eq $Connection) { throw [System.ArgumentNullException]::new('Connection') }
        $this.Connection = $Connection
        $this.Server = $Connection.Server
        $this.Load($Data)
    }

    hidden [void] Load([psobject]$Data) {
        $this.ExtensionData = $Data
        $this.Id = $Data.id
        $this.Name = $Data.name
        $this.Populate($Data)
    }

    # --- Map API fields to typed properties
    hidden [void] Populate([psobject]$Data) { }

    # --- The API path that returns this object
    hidden [string] SelfPath() { throw "$($this.GetType().Name) cannot be refreshed" }

    # --- Re-read the object from the server and update it in place
    [VCFAObject] Refresh() {
        $this.Load($this.Connection.Get($this.SelfPath()))
        return $this
    }

    [string] ToString() {
        if ($this.Name) { return $this.Name }
        return $this.Id
    }

    # ============================================================================ helpers

    static [Nullable[datetime]] ToDate([object]$Value) {
        if ($null -eq $Value -or "$Value" -eq '') { return $null }
        try { return [datetime]::Parse("$Value", [cultureinfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind) }
        catch { return $null }
    }

    static [hashtable] ToHashtable([object]$Value) {
        $Table = [ordered]@{}
        if ($null -ne $Value) {
            foreach ($Property in $Value.PSObject.Properties) { $Table[$Property.Name] = $Property.Value }
        }
        return [hashtable]$Table
    }

    # --- iaas tags: [{ key, value }] -> @{ key = value }
    static [hashtable] TagsToHashtable([object]$Tags) {
        $Table = @{}
        foreach ($Tag in @($Tags)) { if ($null -ne $Tag -and $Tag.key) { $Table[$Tag.key] = $Tag.value } }
        return $Table
    }

    static [string] EscapeOData([string]$Value) {
        return $Value.Replace("'", "''")
    }
}

# ================================================================================================
# Requests. Long-running operations return a request; Wait() polls it to a final state.
# ================================================================================================

class VCFARequest : VCFAObject {

    [VCFARequestState]$State
    [string]$Status
    [string]$Message

    VCFARequest([psobject]$Data, [VCFAConnection]$Connection) : base($Data, $Connection) { }

    [bool] IsComplete() {
        return $this.State -in @([VCFARequestState]::Succeeded, [VCFARequestState]::Failed, [VCFARequestState]::Cancelled, [VCFARequestState]::Rejected)
    }

    [bool] IsSuccessful() { return $this.State -eq [VCFARequestState]::Succeeded }

    hidden [int] PercentComplete() { return 0 }

    [VCFARequest] Wait() { return $this.Wait(600, 5) }

    [VCFARequest] Wait([int]$TimeoutSeconds) { return $this.Wait($TimeoutSeconds, 5) }

    # --- Poll until the request reaches a final state or the timeout passes. Never throws for a failed
    # --- request: check State / IsSuccessful(). Wait-VCFARequest turns failures into errors.
    [VCFARequest] Wait([int]$TimeoutSeconds, [int]$PollIntervalSeconds) {
        $Deadline = [datetime]::UtcNow.AddSeconds($TimeoutSeconds)
        $Activity = "Waiting for request $($this.Id)"
        while (-not $this.IsComplete() -and [datetime]::UtcNow -lt $Deadline) {
            Write-Progress -Activity $Activity -Status "$($this.State)" -PercentComplete $this.PercentComplete()
            Start-Sleep -Seconds $PollIntervalSeconds
            $this.Refresh()
        }
        Write-Progress -Activity $Activity -Completed
        return $this
    }
}

# --- iaas request tracker: machine power, resize, snapshot, disk operations, ...
class VCFAIaasRequest : VCFARequest {

    [int]$Progress
    [string[]]$Resources
    [string]$DeploymentId

    VCFAIaasRequest([psobject]$Data, [VCFAConnection]$Connection) : base($Data, $Connection) { }

    hidden [string] SelfPath() { return "/iaas/api/request-tracker/$($this.Id)" }

    hidden [void] Populate([psobject]$Data) {
        $this.Status = $Data.status
        $this.Message = $Data.message
        $this.Progress = [int]$Data.progress
        $this.Resources = @($Data.resources)
        $this.DeploymentId = $Data.deploymentId
        $this.State = switch ($Data.status) {
            'FINISHED'   { [VCFARequestState]::Succeeded }
            'FAILED'     { [VCFARequestState]::Failed }
            'INPROGRESS' { [VCFARequestState]::InProgress }
            default      { [VCFARequestState]::Unknown }
        }
    }

    hidden [int] PercentComplete() { return [Math]::Max(0, [Math]::Min(100, $this.Progress)) }

    static [VCFAIaasRequest] Get([VCFAConnection]$Connection, [string]$Id) {
        return [VCFAIaasRequest]::new($Connection.Get("/iaas/api/request-tracker/$Id"), $Connection)
    }

    static [VCFAIaasRequest[]] List([VCFAConnection]$Connection) {
        return @($Connection.GetItems('/iaas/api/request-tracker', $null) | ForEach-Object { [VCFAIaasRequest]::new($_, $Connection) })
    }
}

# --- Deployment request: catalog requests, day-2 actions, deletes. Approval policies apply to these.
class VCFADeploymentRequest : VCFARequest {

    [string]$ActionId
    [string]$DeploymentId
    [string]$RequestedBy
    [string]$Details
    [int]$CompletedTasks
    [int]$TotalTasks
    [Nullable[datetime]]$CreatedAt
    [Nullable[datetime]]$CompletedAt
    [bool]$Cancelable

    VCFADeploymentRequest([psobject]$Data, [VCFAConnection]$Connection) : base($Data, $Connection) { }

    hidden [string] SelfPath() { return "/deployment/api/requests/$($this.Id)" }

    hidden [void] Populate([psobject]$Data) {
        $this.Status = $Data.status
        $this.Details = $Data.details
        $this.Message = $Data.details
        $this.ActionId = $Data.actionId
        $this.DeploymentId = $Data.deploymentId
        $this.RequestedBy = $Data.requestedBy
        $this.CompletedTasks = [int]$Data.completedTasks
        $this.TotalTasks = [int]$Data.totalTasks
        $this.CreatedAt = [VCFAObject]::ToDate($Data.createdAt)
        $this.CompletedAt = [VCFAObject]::ToDate($Data.completedAt)
        $this.Cancelable = [bool]$Data.cancelable
        $this.State = switch ($Data.status) {
            { $_ -in 'CREATED', 'PENDING', 'INITIALIZATION', 'CHECKING_APPROVAL' } { [VCFARequestState]::Pending; break }
            { $_ -in 'APPROVAL_PENDING', 'USER_INTERACTION_PENDING' } { [VCFARequestState]::AwaitingApproval; break }
            { $_ -in 'INPROGRESS', 'COMPLETION' } { [VCFARequestState]::InProgress; break }
            'SUCCESSFUL'        { [VCFARequestState]::Succeeded; break }
            'FAILED'            { [VCFARequestState]::Failed; break }
            'ABORTED'           { [VCFARequestState]::Cancelled; break }
            'APPROVAL_REJECTED' { [VCFARequestState]::Rejected; break }
            default             { [VCFARequestState]::Unknown }
        }
    }

    hidden [int] PercentComplete() {
        if ($this.TotalTasks -le 0) { return 0 }
        return [int](100 * $this.CompletedTasks / $this.TotalTasks)
    }

    [VCFADeploymentRequest] Cancel() {
        $this.Connection.Request('POST', "/deployment/api/requests/$($this.Id)", @{ action = 'cancel' }, $null) | Out-Null
        $this.Refresh()
        return $this
    }

    [VCFADeploymentRequest] Dismiss() {
        $this.Connection.Request('POST', "/deployment/api/requests/$($this.Id)", @{ action = 'dismiss' }, $null) | Out-Null
        $this.Refresh()
        return $this
    }

    [VCFADeployment] GetDeployment() {
        if (-not $this.DeploymentId) { return $null }
        return [VCFADeployment]::Get($this.Connection, $this.DeploymentId)
    }

    static [VCFADeploymentRequest] Get([VCFAConnection]$Connection, [string]$Id) {
        return [VCFADeploymentRequest]::new($Connection.Get("/deployment/api/requests/$Id"), $Connection)
    }
}
