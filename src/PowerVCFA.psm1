<#
     ____                       __     ______ _____ _
    |  _ \ _____      _____ _ _\ \   / / ___|  ___/ \
    | |_) / _ \ \ /\ / / _ \ '__\ \ / / |   | |_ / _ \
    |  __/ (_) \ V  V /  __/ |   \ V /| |___|  _/ ___ \
    |_|   \___/ \_/\_/ \___|_|    \_/  \____|_|/_/   \_\

    PowerShell module for VMware Cloud Foundation Automation.
    Forked from PowervRA (https://github.com/jakkulabs/PowervRA).
#>

# --- 1. Classes. Every file in Classes\ is read and run as ONE script, in file-name order, so
# ---    classes in different files can refer to each other (a separate parse per file cannot).
$ClassFiles = Get-ChildItem -Path (Join-Path $PSScriptRoot 'Classes') -Filter '*.ps1' | Sort-Object -Property Name
$ClassSource = ($ClassFiles | ForEach-Object { [System.IO.File]::ReadAllText($_.FullName) }) -join "`n"
. ([scriptblock]::Create($ClassSource))

# --- 2. Functions
foreach ($File in Get-ChildItem -Path (Join-Path $PSScriptRoot 'Functions\Private') -Filter '*.ps1' -Recurse) {
    . $File.FullName
}
$PublicFunctions = foreach ($File in Get-ChildItem -Path (Join-Path $PSScriptRoot 'Functions\Public') -Filter '*.ps1' -Recurse) {
    . $File.FullName
    $File.BaseName
}

# --- 3. Session state: every open connection, and the default one (the most recent)
$Script:VCFAConnections = [System.Collections.Generic.List[VCFAConnection]]::new()
$Script:VCFADefaultConnection = $null

# --- 4. Make the classes usable by name ([VCFAMachine]) after Import-Module, without 'using module'
$TypeAccelerators = [psobject].Assembly.GetType('System.Management.Automation.TypeAccelerators')
$Script:VCFAExportedTypes = foreach ($Match in [regex]::Matches($ClassSource, '(?m)^\s*(?:class|enum)\s+(\w+)')) {
    $Type = $Match.Groups[1].Value -as [type]
    if ($Type) {
        $TypeAccelerators::Add($Type.FullName, $Type)
        $Type
    }
}

$ExecutionContext.SessionState.Module.OnRemove = {
    foreach ($Type in $Script:VCFAExportedTypes) { [void]$TypeAccelerators::Remove($Type.FullName) }
    Remove-Variable -Name DefaultVCFAServer, DefaultVCFAServers -Scope Global -Force -ErrorAction SilentlyContinue
}

Export-ModuleMember -Function $PublicFunctions
