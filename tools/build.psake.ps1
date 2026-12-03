using namespace System.Management.Automation.Language
#Requires -Modules @{ModuleName="PSake"; RequiredVersion="4.9.0"},@{ModuleName="PSScriptAnalyzer"; RequiredVersion="1.20.0"},@{ModuleName="BuildHelpers"; RequiredVersion="2.0.16"}
#Requires -Modules @{ModuleName="Pester"; RequiredVersion="5.3.1"},@{ModuleName="platyPS"; RequiredVersion="0.14.2"}

Write-Host "Module versions are:"
Get-Module -Name Psake,PSScriptAnalyzer,BuildHelpers,Pester,platyPS

# --- Dot source build.settings.ps1
. $PSScriptRoot\build.settings.ps1

# --- Add any parameters from build.ps1
properties {
}

# --- Define the build tasks
Task Default -depends Build
Task Build -depends Lint, UpdateModuleManifest, CreateArtifact, CreateArchive
Task BuildWithTests -depends Init, Build, ExecuteTest, UpdateDocumentation

Task Init {

    Write-Output "Build System Details:"
    foreach ($Item in (Get-Item -Path ENV:BH*)){
        Write-Output "$($Item.Name): $($Item.Value)"
    }
    Write-Output "ScriptAnalyzerSeverityLevel: $($ScriptAnalysisFailBuildOnSeverityLevel)"
}

Task Lint {

    $Results = Invoke-ScriptAnalyzer -Path $ENV:BHModulePath -Recurse -Settings $ScriptAnalyzerSettingsPath -Verbose:$VerbosePreference
    $Results | Select-Object RuleName, Severity, ScriptName, Line, Message | Format-List

    switch ($ScriptAnalysisFailBuildOnSeverityLevel) {

        'None' {

            return

        }
        'Error' {

            Assert -conditionToCheck (
                ($Results | Where-Object Severity -eq 'Error').Count -eq 0
                ) -failureMessage 'One or more ScriptAnalyzer errors were found. Build cannot continue!'

        }
        'Warning' {

            Assert -conditionToCheck (
                ($Results | Where-Object {
                    $_.Severity -eq 'Warning' -or $_.Severity -eq 'Error'
                }).Count -eq 0) -failureMessage 'One or more ScriptAnalyzer warnings were found. Build cannot continue!'

        }
        default {

            Assert -conditionToCheck ($analysisResult.Count -eq 0) -failureMessage 'One or more ScriptAnalyzer issues were found. Build cannot continue!'

        }

    }

}

Task UpdateModuleManifest {

    $PublicFunctions = Get-ChildItem -Path "$($ENV:BHModulePath)\Functions\Public" -Filter "*.ps1" -Recurse | Sort-Object

    Write-Output "PublicFunctions are: $PublicFunctions"

    $ExportFunctions = @()
    $script:ExportAliases = @()

    foreach ($FunctionFile in $PublicFunctions) {

        # Find functions to export
        $AST = [System.Management.Automation.Language.Parser]::ParseFile($FunctionFile.FullName, [ref]$null, [ref]$null)
        $Functions = $AST.FindAll({
            # --- Only export functions that contain a "-" and do not start with "int"
            $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and `
            $args[0].Name -match "-" -and `
            !$args[0].Name.StartsWith("int")
        },$true)
        if ($Functions.Name) {
            $ExportFunctions += $Functions.Name
        }

        # Find aliases to export
        $ParamBlock = $Ast.FindAll(
            {
                param($Item)
                return ($Item -is [ParamBlockAst])
            },
            $true
        )

        $Aliases = $ParamBlock.Attributes | Where-Object {$_.TypeName.Name -eq 'Alias'}

        if ($Aliases){
            foreach ($Alias in $Aliases){

                $script:ExportAliases += $Alias.PositionalArguments.Value
            }
        }
    }

    Set-ModuleFunction -Name $ENV:BHPSModuleManifest -FunctionsToExport ($ExportFunctions | Sort-Object) -Verbose
    Set-ModuleAlias -Name $ENV:BHPSModuleManifest -AliasesToExport ($script:ExportAliases | Sort-Object) -Verbose
}

Task CreateArtifact {

    # --- Clean any existing directory with the same name
    If (Test-Path -Path $ReleaseDirectoryPath) {
        Remove-Item -Path $ReleaseDirectoryPath -Recurse -Force
    }

    # --- Create release directory
    Write-Output "Creating Release Directory: $ReleaseDirectoryPath"
    $null = New-Item -Path $ReleaseDirectoryPath -ItemType Directory -Force

    # --- Copy across the updated psd1 file
    Write-Output "Copying Module Manifest"
    $ModuleManifestSource = Get-Item -Path $ENV:BHPSModuleManifest
    Copy-Item -Path $ModuleManifestSource.FullName -Destination "$($ReleaseDirectoryPath)\$($ModuleName).psd1" -Force

    # --- Set the psd1 module version
    $ModuleManifestVersion = $ENV:GITVERSION_MajorMinorPatch
    Update-Metadata -Path "$($ReleaseDirectoryPath)\$($ModuleName).psd1" -PropertyName ModuleVersion -Value $ModuleManifestVersion

    # --- Copy the module as it is in src: the psm1 loader is the same for development and release.
    # --- Classes are not concatenated into the psm1; the loader parses them as one unit and registers
    # --- type accelerators, so [VCFAMachine] etc. work after Import-Module without 'using module'.
    Write-Output "Copying module files"
    Copy-Item -Path ..\src\$($ModuleName).psm1 -Destination $ReleaseDirectoryPath -Force
    foreach ($Folder in 'Classes', 'Functions', 'Formats') {
        Copy-Item -Path "..\src\$Folder" -Destination "$($ReleaseDirectoryPath)\$Folder" -Recurse -Force
    }
}

Task CreateArchive {

    $Destination = "$($ReleaseDirectoryPath).$($ENV:GITVERSION_SemVer).zip"

    if (Test-Path -Path $Destination) {
        Remove-Item -Path $Destination -Force
    }

    Add-Type -assembly "System.IO.Compression.Filesystem"
    [IO.Compression.ZipFile]::CreateFromDirectory($ReleaseDirectoryPath, $Destination)
}

Task ExecuteTest {

    $config = [PesterConfiguration]::Default
    $config.CodeCoverage.Enabled = $false
    $config.TestResult.Enabled = $true
    $config.TestResult.OutputFormat = 'JUnitXml'
    $config.Output.Verbosity = 'Detailed'
    $config.Run.Path = "$ENV:BHProjectPath\tests\Unit"
    # --- Test the packaged module in Release\, not src\
    $ENV:POWERVCFA_TEST_MANIFEST = "$($ReleaseDirectoryPath)\$($ModuleName).psd1"
    $config.Run.Exit = $true
    Invoke-Pester -Configuration $config
}

Task UpdateDocumentation {

    Write-Output "Updating Markdown help"
    $FunctionsPath = "$DocsDirectory\functions"

    Remove-Item -Path $FunctionsPath -Recurse -Force -ErrorAction SilentlyContinue
    New-Item $FunctionsPath -ItemType Directory | Out-Null

    Import-Module -Name "$($ReleaseDirectoryPath)" -Global

    $PlatyPSParameters = @{
        Module = $ModuleName
        OutputFolder = $FunctionsPath
        NoMetadata = $true
    }

    New-MarkdownHelp @PlatyPSParameters -ErrorAction SilentlyContinue -Verbose:$VerbosePreference | Out-Null

    # --- Ensure that index.md is present and up to date
    Write-Output "Updating index.md"
    Copy-Item -Path "$ENV:BHProjectPath\README.md" -Destination "$($DocsDirectory)\index.md" -Force -Verbose:$VerbosePreference | Out-Null
}
