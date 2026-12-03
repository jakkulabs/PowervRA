function Remove-VCFACodeStreamVariable {
    <#
        .SYNOPSIS
        Remove a VCFA Code Stream Variable

        .DESCRIPTION
        Remove a VCFA Code Stream Variable

        .PARAMETER Id
        The Id of the VCFA Code Stream Variable

        .INPUTS
        System.String

        .EXAMPLE
        Remove-VCFACodeStreamVariable -Id '4b3bd194-9b5f-40fd-9ed0-58d997237999'

        .EXAMPLE
         -Variable 'My Variable' | Remove-VCFACodeStreamVariable

    #>
    [CmdletBinding(SupportsShouldProcess,ConfirmImpact="High",DefaultParameterSetName="ById")]

    Param (

    [parameter(Mandatory=$true, ValueFromPipelineByPropertyName, ParameterSetName="ById")]
    [ValidateNotNullOrEmpty()]
    [String[]]$Id

    )

    begin {}

    process {

        try {

            switch ($PSCmdlet.ParameterSetName) {

                'ById' {

                    foreach ($VariableId in $Id) {

                        if ($PSCmdlet.ShouldProcess($VariableId)){

                            $URI = "/pipeline/api/variables/$($VariableId)"

                            Invoke-VCFARestMethod -Method DELETE -URI "$($URI)" -Verbose:$VerbosePreference | Out-Null
                        }
                    }

                    break
                }
            }
        }
        catch [Exception]{

            throw
        }
    }
}
