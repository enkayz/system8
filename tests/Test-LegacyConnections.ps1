$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = Split-Path $PSScriptRoot
$global:CapturedConnection = $null
$module = New-Module -Name S8.M365 -ScriptBlock {
    function Connect-S8Graph { param([string[]]$Scopes,[string]$TenantId,[string]$ClientId,[switch]$DeviceCode)
        $global:CapturedConnection = $PSBoundParameters
    }
    Export-ModuleMember -Function Connect-S8Graph
}
Import-Module $module
function Ensure-Modules { }
$TenantId = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
$ClientId = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
$DeviceCode = $true
$Command = 'licenses'
$Scopes = @('Directory.Read.All')
foreach ($relative in @('tools/s8/packages/m365/m365.ps1','tools/s8/packages/m365-governance/governance.ps1')) {
    $tokens=$null;$errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $repo $relative),[ref]$tokens,[ref]$errors)
    $fn=$ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Connect-ToolkitGraph'},$true)
    if(-not $fn){throw "Missing common tenant-bound connection wrapper: $relative"}
    . ([scriptblock]::Create($fn.Extent.Text))
    $global:CapturedConnection=$null
    Connect-ToolkitGraph
    if($global:CapturedConnection.TenantId -ne $TenantId -or $global:CapturedConnection.ClientId -ne $ClientId -or -not $global:CapturedConnection.DeviceCode){throw "Tenant/client/device-code not forwarded by $relative"}
    if($relative -match '/m365/m365.ps1' -and (@($global:CapturedConnection.Scopes).Count -ne 2 -or 'LicenseAssignment.Read.All' -notin $global:CapturedConnection.Scopes -or 'User.Read.All' -notin $global:CapturedConnection.Scopes)){throw 'License assessment requests unrelated read access'}
    Write-Host "PASS bound auth wrapper: $relative"
}
Write-Host 'LEGACY_CONNECTIONS_PASS 2'
