# ------------------------------------------------------------------------------------------------
# Enums and exceptions
# All files in src/Classes are loaded as ONE script, in file-name order, so classes in different
# files can refer to each other. Number new files to keep dependencies (base classes) first.
# ------------------------------------------------------------------------------------------------

enum VCFAPowerState {
    Unknown
    On
    Off
    GuestOff
    Suspended
}

# --- One state model for both kinds of request (iaas request trackers and deployment requests).
# --- The raw value the API returned is kept in the request's Status property.
enum VCFARequestState {
    Unknown
    Pending
    InProgress
    AwaitingApproval
    Succeeded
    Failed
    Cancelled
    Rejected
}

# --- How a machine operation (power, resize, snapshot) is carried out
#   Auto              day-2 action when the machine belongs to a deployment, otherwise the iaas API
#   DeploymentAction  always a day-2 action (fails for machines outside a deployment)
#   IaasApi           always the iaas API. Bypasses day-2 policies and approvals.
enum VCFAMachineOperationRoute {
    Auto
    DeploymentAction
    IaasApi
}

class VCFAApiException : System.Exception {
    [int]$StatusCode
    [string]$Method
    [string]$Uri
    [string]$ApiMessage

    VCFAApiException([string]$Message, [int]$StatusCode, [string]$Method, [string]$Uri, [string]$ApiMessage, [System.Exception]$InnerException) : base($Message, $InnerException) {
        $this.StatusCode = $StatusCode
        $this.Method = $Method
        $this.Uri = $Uri
        $this.ApiMessage = $ApiMessage
    }
}
