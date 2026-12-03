<#
    .SYNOPSIS
    Report which VCF Automation API operations PowerVCFA covers

    .DESCRIPTION
    Reads the OpenAPI documents for each VCF Automation service, lists every operation, and marks
    the ones PowerVCFA's source code uses. Use it to plan work and to track progress toward full coverage.

    An operation counts as covered when either:
      - a function carries an annotation line   # VCFA-API: POST /iaas/api/machines/{id}/operations/power-on
        (exact: method and path; use this for paths that are built from variables), or
      - a path literal in the source matches it, e.g. "/iaas/api/machines/$Id"
        (a heuristic: the method is not checked, so these are reported as 'Path')

    The OpenAPI documents are not kept in the repository: they come from your own appliance
    (https://<vcfa>/<service>/api/swagger/...) and name your servers. Point -SpecPath at a folder of them.

    .PARAMETER SpecPath
    Folder holding the OpenAPI documents (*.json; *.yaml/*.yml when the powershell-yaml module is installed)

    .PARAMETER SourcePath
    PowerVCFA source folder. Defaults to ..\src next to this script.

    .PARAMETER Summary
    Return a per-service summary instead of one row per operation

    .EXAMPLE
    .\tools\Get-VCFAApiCoverage.ps1 -SpecPath ..\specs -Summary | Format-Table

    .EXAMPLE
    .\tools\Get-VCFAApiCoverage.ps1 -SpecPath ..\specs | Where-Object { -not $_.Covered -and $_.Service -eq 'iaas' } | Format-Table Method, Path, Tag

    .EXAMPLE
    .\tools\Get-VCFAApiCoverage.ps1 -SpecPath ..\specs | Export-Csv coverage.csv -NoTypeInformation
#>
[CmdletBinding()]

Param (
    [Parameter(Mandatory=$true)]
    [ValidateScript({ Test-Path -Path $_ -PathType Container })]
    [String]$SpecPath,

    [Parameter()]
    [String]$SourcePath = (Join-Path -Path $PSScriptRoot -ChildPath '..\src'),

    [Parameter()]
    [Switch]$Summary
)

$HttpMethods = 'get', 'post', 'put', 'patch', 'delete'

function Read-OpenApiDocument([System.IO.FileInfo]$File) {

    $Text = [System.IO.File]::ReadAllText($File.FullName)

    if ($File.Extension -eq '.json') {
        # --- Tolerate stray characters around the document, e.g. from copying it out of a browser
        $Start = $Text.IndexOf('{'); $End = $Text.LastIndexOf('}')
        if ($Start -lt 0 -or $End -lt $Start) { throw "No JSON object found in $($File.Name)" }
        if ($Start -gt 0 -or $End -lt $Text.Length - 1) {
            Write-Warning "$($File.Name): ignored characters outside the JSON document"
        }
        return $Text.Substring($Start, $End - $Start + 1) | ConvertFrom-Json
    }

    if (-not (Get-Command -Name ConvertFrom-Yaml -ErrorAction SilentlyContinue)) {
        Write-Warning "$($File.Name): skipped. Install-Module powershell-yaml to read YAML documents"
        return $null
    }
    # --- Round-trip through JSON so YAML and JSON documents have the same object shape
    return ConvertFrom-Yaml -Yaml $Text | ConvertTo-Json -Depth 100 | ConvertFrom-Json
}

function ConvertTo-Segments([String]$Path) {
    # --- Template and variable segments ({id}, $Id, $($x.id)) become '*'
    @(($Path.Split('?')[0].Trim('/') -split '/') | ForEach-Object {
        if ($_ -match '^\{.*\}$' -or $_ -match '\$') { '*' } else { $_ }
    })
}

function Test-PathMatch([String[]]$Template, [String[]]$Literal) {
    if ($Template.Count -ne $Literal.Count) { return $false }
    for ($i = 0; $i -lt $Template.Count; $i++) {
        $T = $Template[$i]; $L = $Literal[$i]
        # --- A variable in code only stands in for a template parameter, never for a fixed word
        if ($T -eq '*' -and $L -eq '*') { continue }
        if ($T -ne $L) { return $false }
    }
    return $true
}

# --- 1. Every operation in every document, without duplicates (two documents may describe the same service)
$Operations = [Ordered]@{}
foreach ($File in Get-ChildItem -Path $SpecPath -File | Where-Object { $_.Extension -in '.json', '.yaml', '.yml' }) {

    $Document = Read-OpenApiDocument -File $File
    if (-not $Document) { continue }

    foreach ($PathProperty in $Document.paths.PSObject.Properties) {
        foreach ($MethodProperty in $PathProperty.Value.PSObject.Properties) {

            if ($HttpMethods -notcontains $MethodProperty.Name) { continue }

            $Key = "$($MethodProperty.Name.ToUpper()) $($PathProperty.Name)"
            if ($Operations.Contains($Key)) { continue }

            $Operations[$Key] = [PSCustomObject]@{
                Service    = ($PathProperty.Name.Trim('/') -split '/')[0]
                Method     = $MethodProperty.Name.ToUpper()
                Path       = $PathProperty.Name
                Tag        = @($MethodProperty.Value.tags)[0]
                Summary    = $MethodProperty.Value.summary
                Deprecated = [Bool]$MethodProperty.Value.deprecated
                Covered    = $null
                CoveredBy  = $null
                Spec       = $File.Name
            }
        }
    }
}

# --- 2. What the source uses
$Annotations = @{}
$Literals = New-Object System.Collections.Generic.List[Object]
$Services = @($Operations.Values | Select-Object -ExpandProperty Service -Unique)
$LiteralPattern = '/(' + (($Services | ForEach-Object { [Regex]::Escape($_) }) -join '|') + ')/[^\s"''`?]*'

foreach ($File in Get-ChildItem -Path $SourcePath -Recurse -File -Filter '*.ps1' | Where-Object { $_.Extension -eq '.ps1' }) {

    $Text = [System.IO.File]::ReadAllText($File.FullName)

    foreach ($Match in [Regex]::Matches($Text, '(?m)^\s*#\s*VCFA-API:\s*(GET|POST|PUT|PATCH|DELETE)\s+(\S+)')) {
        $Annotations["$($Match.Groups[1].Value) $($Match.Groups[2].Value)"] = $File.BaseName
    }

    # --- Comment lines are skipped so help text such as "Calls POST /iaas/..." is not counted
    $Code = ($Text -split "`n" | Where-Object { $_ -notmatch '^\s*#' }) -join "`n"
    foreach ($Match in [Regex]::Matches($Code, $LiteralPattern)) {
        $Literals.Add([PSCustomObject]@{ Segments = ConvertTo-Segments $Match.Value; File = $File.BaseName })
    }
}

# --- 3. Match
foreach ($Operation in $Operations.Values) {

    $Key = "$($Operation.Method) $($Operation.Path)"
    if ($Annotations.ContainsKey($Key)) {
        $Operation.Covered = 'Exact'
        $Operation.CoveredBy = $Annotations[$Key]
        continue
    }

    $Template = ConvertTo-Segments $Operation.Path
    $Users = @($Literals | Where-Object { Test-PathMatch -Template $Template -Literal $_.Segments } | Select-Object -ExpandProperty File -Unique)
    if ($Users) {
        $Operation.Covered = 'Path'
        $Operation.CoveredBy = $Users -join ', '
    }
}

if (-not $Summary) { return $Operations.Values }

$Operations.Values | Group-Object -Property Service | Sort-Object -Property Count -Descending | ForEach-Object {
    $Covered = @($_.Group | Where-Object Covered).Count
    [PSCustomObject]@{
        Service    = $_.Name
        Operations = $_.Count
        Covered    = $Covered
        Percent    = [Math]::Round(100 * $Covered / $_.Count, 1)
        Exact      = @($_.Group | Where-Object Covered -eq 'Exact').Count
        PathOnly   = @($_.Group | Where-Object Covered -eq 'Path').Count
    }
}
