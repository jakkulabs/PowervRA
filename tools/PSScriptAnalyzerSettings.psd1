@{
    ExcludeRules=@(
        # Each file in src/Classes is analysed on its own, so types defined in other class files are
        # reported as not found. The module loads all class files as one script, where they resolve.
        'TypeNotFound'
    )

    Severity=@(
        "Warning",
        "Error"
    )

    Rules = @{
        # https://github.com/PowerShell/PSScriptAnalyzer/blob/master/RuleDocumentation/UseCompatibleCmdlets.md
        PSUseCompatibleCmdlets = @{
            Compatibility = @(
                "core-6.1.0-windows",
                "core-6.1.0-linux",
                "core-6.1.0-macos"
            )
        }
    }
}
