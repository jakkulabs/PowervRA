# --- Runs when the module loads.
# --- Tab completion for -ActionId:  Invoke-VCFADeploymentAction -Deployment $d -ActionId <Tab>
# --- PowerShell only evaluates simple values while completing, so -Deployment / -Resource must be a variable.
Register-ArgumentCompleter -CommandName 'Invoke-VCFADeploymentAction', 'Get-VCFADeploymentAction' -ParameterName 'ActionId' -ScriptBlock {
    param($CommandName, $ParameterName, $WordToComplete, $CommandAst, $FakeBoundParameters)

    try {
        $Targets = if ($FakeBoundParameters.ContainsKey('Deployment')) { $FakeBoundParameters.Deployment }
                   elseif ($FakeBoundParameters.ContainsKey('Resource')) { $FakeBoundParameters.Resource }
        if (-not $Targets) { return }

        @($Targets)[0].GetActions() |
            Where-Object { $_.Id -like "$WordToComplete*" } |
            Sort-Object -Property Id -Unique |
            ForEach-Object {
                $Tip = if ($_.Description) { $_.Description } else { $_.DisplayName }
                [System.Management.Automation.CompletionResult]::new($_.Id, $_.Id, 'ParameterValue', "$Tip ")
            }
    }
    catch {
        # --- Completion must never throw into the console
    }
}
