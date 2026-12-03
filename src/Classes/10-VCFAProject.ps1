# ------------------------------------------------------------------------------------------------
# VCFAProject (iaas /iaas/api/projects)
# ------------------------------------------------------------------------------------------------

class VCFAProject : VCFAObject {

    [string]$Description
    [string]$OrgId
    [string[]]$Administrators
    [string[]]$Members
    [string[]]$Viewers
    [string[]]$Supervisors
    [string[]]$ZoneIds
    [string]$MachineNamingTemplate
    [int]$OperationTimeout
    [bool]$SharedResources
    [string]$PlacementPolicy
    [hashtable]$CustomProperties
    [Nullable[datetime]]$CreatedAt
    [Nullable[datetime]]$UpdatedAt

    VCFAProject([psobject]$Data, [VCFAConnection]$Connection) : base($Data, $Connection) { }

    hidden [string] SelfPath() { return "/iaas/api/projects/$($this.Id)" }

    hidden [void] Populate([psobject]$Data) {
        $this.Description = $Data.description
        $this.OrgId = $Data.orgId
        $this.Administrators = @($Data.administrators | ForEach-Object { $_.email })
        $this.Members = @($Data.members | ForEach-Object { $_.email })
        $this.Viewers = @($Data.viewers | ForEach-Object { $_.email })
        $this.Supervisors = @($Data.supervisors | ForEach-Object { $_.email })
        $this.ZoneIds = @($Data.zones | ForEach-Object { $_.zoneId })
        $this.MachineNamingTemplate = $Data.machineNamingTemplate
        $this.OperationTimeout = [int]$Data.operationTimeout
        $this.SharedResources = [bool]$Data.sharedResources
        $this.PlacementPolicy = $Data.placementPolicy
        $this.CustomProperties = [VCFAObject]::ToHashtable($Data.customProperties)
        $this.CreatedAt = [VCFAObject]::ToDate($Data.createdAt)
        $this.UpdatedAt = [VCFAObject]::ToDate($Data.updatedAt)
    }

    [VCFADeployment[]] GetDeployments() {
        return [VCFADeployment]::Query($this.Connection, @{ projects = $this.Id })
    }

    [VCFAMachine[]] GetMachines() {
        return [VCFAMachine]::Query($this.Connection, "projectId eq '$($this.Id)'")
    }

    # ============================================================================ lookups

    static [VCFAProject] Get([VCFAConnection]$Connection, [string]$Id) {
        return [VCFAProject]::new($Connection.Get("/iaas/api/projects/$Id"), $Connection)
    }

    static [VCFAProject[]] Query([VCFAConnection]$Connection, [string]$Filter) {
        $Query = @{}
        if ($Filter) { $Query['$filter'] = $Filter }
        return @($Connection.GetItems('/iaas/api/projects', $Query) | ForEach-Object { [VCFAProject]::new($_, $Connection) })
    }
}
