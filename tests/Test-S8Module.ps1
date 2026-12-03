# Exercises the real S8 module against a local stand-in for Graph Authentication.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Assert-Rejected {
    param([scriptblock]$Action, [string]$MessagePattern)
    try { & $Action | Out-Null }
    catch {
        if ($_.Exception.Message -match $MessagePattern) { return }
        throw
    }
    throw "Expected rejection matching '$MessagePattern'."
}

function Test-Case {
    param([string]$Name, [scriptblock]$Action)
    try {
        & $Action
        $script:Passes++
        Write-Host "PASS $Name"
    }
    catch {
        [void]$script:Failures.Add($Name)
        Write-Host "FAIL $Name - $($_.Exception.Message)"
    }
}

$script:Passes = 0
$script:Failures = [Collections.Generic.List[string]]::new()
$tenantId = '90000000-0000-0000-0000-000000000001'
$sdkClientId = '14d82eec-204b-4c2f-b7e8-296a70dab67e'
$clientId = 'a0000000-0000-0000-0000-000000000002'
$otherTenant = 'b0000000-0000-0000-0000-000000000003'
$otherClient = 'c0000000-0000-0000-0000-000000000004'
$scopes = @('Organization.Read.All')
$initialUri = 'https://graph.microsoft.com/v1.0/subscribedSkus'
$secondUri = $initialUri + '?$skiptoken=page2'
$temp = Join-Path ([IO.Path]::GetTempPath()) "s8-module-tests-$([guid]::NewGuid())"
$previousToolchain = $env:S8_TOOLCHAIN_ROOT
$previousModulePath = $env:PSModulePath
$previousLocalAppData = $env:LOCALAPPDATA
$previousXdg = $env:XDG_CONFIG_HOME

try {
    $env:S8_TOOLCHAIN_ROOT = Join-Path $temp 'toolchain'
    $env:LOCALAPPDATA = Join-Path $temp 'appdata'
    $env:XDG_CONFIG_HOME = Join-Path $temp 'xdg'
    $moduleRoot = Join-Path $env:S8_TOOLCHAIN_ROOT 'Modules'
    $authRoot = Join-Path $moduleRoot 'Microsoft.Graph.Authentication'
    $authPath = Join-Path $authRoot 'Microsoft.Graph.Authentication.psm1'
    New-Item -ItemType Directory -Path $authRoot -Force | Out-Null
    $env:PSModulePath = $moduleRoot + [IO.Path]::PathSeparator + $previousModulePath

    $global:S8ModuleTest = @{
        Context = $null
        ContextReads = 0
        Overrides = @{}
        Connects = [Collections.Generic.List[object]]::new()
        Disconnects = 0
        Requests = [Collections.Generic.List[string]]::new()
        Responses = @{}
        Endless = $false
        SwitchTenantAfterRequest = $null
        SwitchClientAfterRequest = $null
        GrantedScopesAfterRequest = $null
    }

    @'
function Get-MgContext {
    [CmdletBinding()] param()
    $global:S8ModuleTest.ContextReads++
    $global:S8ModuleTest.Context
}

function Connect-MgGraph {
    [CmdletBinding()]
    param(
        [string[]]$Scopes,
        [string]$TenantId = '90000000-0000-0000-0000-000000000001',
        [string]$ClientId = '14d82eec-204b-4c2f-b7e8-296a70dab67e',
        [switch]$UseDeviceCode,
        [string]$ContextScope = 'CurrentUser',
        [string]$Environment = 'Global',
        [switch]$NoWelcome
    )
    $global:S8ModuleTest.Connects.Add($PSBoundParameters)
    $returned = @{
        TenantId = $TenantId
        ClientId = $ClientId
        Scopes = $Scopes
        ContextScope = $ContextScope
        Environment = $Environment
        AuthType = 'Delegated'
        TokenCredentialType = if ($UseDeviceCode) { 'DeviceCode' } else { 'InteractiveBrowser' }
        Account = 'fixture@example.invalid'
    }
    foreach ($key in $global:S8ModuleTest.Overrides.Keys) {
        $returned[$key] = $global:S8ModuleTest.Overrides[$key]
    }
    $global:S8ModuleTest.Context = [pscustomobject]$returned
}

function Disconnect-MgGraph {
    [CmdletBinding()] param()
    $global:S8ModuleTest.Disconnects++
    $global:S8ModuleTest.Context = $null
}

function Invoke-MgGraphRequest {
    [CmdletBinding()]
    param(
        [ValidateSet('GET')][string]$Method,
        [string]$Uri,
        [ValidateSet('PSObject')][string]$OutputType
    )
    $global:S8ModuleTest.Requests.Add($Uri)
    if ($global:S8ModuleTest.Endless) {
        if ($global:S8ModuleTest.Requests.Count -gt 1000) { throw "Fixture request budget exhausted." }
        return [pscustomobject]@{
            value = @()
            '@odata.nextLink' = "https://graph.microsoft.com/v1.0/subscribedSkus?page=$($global:S8ModuleTest.Requests.Count)"
        }
    }
    if (-not $global:S8ModuleTest.Responses.ContainsKey($Uri)) {
        throw "Unexpected fixture request: $Uri"
    }
    $response = $global:S8ModuleTest.Responses[$Uri]
    if ($global:S8ModuleTest.SwitchTenantAfterRequest) {
        $global:S8ModuleTest.Context.TenantId = $global:S8ModuleTest.SwitchTenantAfterRequest
    }
    if ($global:S8ModuleTest.GrantedScopesAfterRequest) {
        $global:S8ModuleTest.Context.Scopes = $global:S8ModuleTest.GrantedScopesAfterRequest
    }
    if ($global:S8ModuleTest.SwitchClientAfterRequest) {
        $global:S8ModuleTest.Context.ClientId = $global:S8ModuleTest.SwitchClientAfterRequest
    }
    $response
}

Export-ModuleMember -Function Get-MgContext, Connect-MgGraph, Disconnect-MgGraph, Invoke-MgGraphRequest
'@ | Set-Content -LiteralPath $authPath -Encoding UTF8
    Import-Module $authPath -Force

    $shared = Join-Path (Split-Path $PSScriptRoot) 'tools/s8/packages/_shared'
    $manifestPath = Join-Path $shared 'S8.M365.psd1'
    $modulePath = if (Test-Path -LiteralPath $manifestPath) { $manifestPath } else { Join-Path $shared 'S8.M365.psm1' }
    Import-Module $modulePath -Force

    Test-Case 'an ambient Graph context cannot authorize a read on fresh import' {
        $global:S8ModuleTest.Context = [pscustomobject]@{
            TenantId = $tenantId
            ClientId = $clientId
            ContextScope = 'Process'
            Scopes = $scopes
            AuthType = 'Delegated'
            Environment = 'Global'
        }
        $global:S8ModuleTest.Requests.Clear()
        $global:S8ModuleTest.Responses = @{ $initialUri = [pscustomobject]@{ value = @() } }
        Assert-Rejected { Get-S8GraphCollection -Uri $initialUri } 'Connect-S8Graph.*validated'
        Assert-True ($global:S8ModuleTest.Requests.Count -eq 0) 'The ambient Graph context reached the request boundary.'
    }

    $global:S8ModuleTest.Context = $null
    Connect-S8Graph -Scopes $scopes -TenantId $tenantId -ClientId $clientId -DeviceCode | Out-Null

    Test-Case 'final Graph page without nextLink returns accumulated records' {
        $global:S8ModuleTest.Requests.Clear()
        $global:S8ModuleTest.Responses = @{
            $initialUri = [pscustomobject]@{ value = @([pscustomobject]@{ id = 'first' }); '@odata.nextLink' = $secondUri }
            $secondUri = [pscustomobject]@{ value = @([pscustomobject]@{ id = 'second' }) }
        }
        $rows = @(Get-S8GraphCollection -Uri $initialUri)
        Assert-True (($rows.id -join ',') -eq 'first,second') 'Expected records from both pages.'
        Assert-True ($global:S8ModuleTest.Requests.Count -eq 2) 'Expected two Graph requests.'
    }

    Test-Case 'empty Graph page and unwrapped Graph object retain their existing shapes' {
        $global:S8ModuleTest.Responses = @{ $initialUri = [pscustomobject]@{ value = @(); '@odata.nextLink' = $null } }
        Assert-True (@(Get-S8GraphCollection $initialUri).Count -eq 0) 'Expected no rows from an empty page.'
        $global:S8ModuleTest.Responses[$initialUri] = [pscustomobject]@{ id = 'manager' }
        Assert-True ((Get-S8GraphCollection $initialUri).id -eq 'manager') 'Expected the unwrapped response object.'
    }

    Test-Case 'missing or null Graph response fails instead of reporting empty evidence' {
        $responses = @($null, [pscustomobject]@{ value = $null }, @{ value = $null })
        foreach ($response in $responses) {
            $global:S8ModuleTest.Responses = @{ $initialUri = $response }
            Assert-Rejected { Get-S8GraphCollection $initialUri } 'Graph response.*(missing|null)'
            $evidence = [Collections.ArrayList]::new()
            $items = @(Invoke-S8Collection 'Fixture collection' { Get-S8GraphCollection $initialUri } $evidence)
            Assert-True ($items.Count -eq 0 -and $evidence[0].Status -eq 'Failed') 'A malformed Graph response was presented as successful empty evidence.'
        }
    }

    Test-Case 'null Graph records fail without returning records from earlier pages' {
        $nullPages = @(
            [pscustomobject]@{ value = @($null) },
            [pscustomobject]@{ value = @([pscustomobject]@{ id = 'mixed' }, $null) },
            @{ value = @($null, [pscustomobject]@{ id = 'mixed' }) }
        )
        foreach ($page in $nullPages) {
            $global:S8ModuleTest.Responses = @{
                $initialUri = [pscustomobject]@{ value = @([pscustomobject]@{ id = 'first' }); '@odata.nextLink' = $secondUri }
                $secondUri = $page
            }
            Assert-Rejected { Get-S8GraphCollection $initialUri } 'Graph response.*null record'
            $evidence = [Collections.ArrayList]::new()
            $items = @(Invoke-S8Collection 'Fixture collection' { Get-S8GraphCollection $initialUri } $evidence)
            Assert-True ($items.Count -eq 0 -and $evidence[0].Status -eq 'Failed' -and $evidence[0].Records -eq 0) 'A malformed page leaked partial records or reported successful evidence.'
        }
    }

    Test-Case 'an explicit null action record fails while no pipeline output remains empty' {
        $evidence = [Collections.ArrayList]::new()
        $empty = @(Invoke-S8Collection 'Empty action' { return } $evidence)
        Assert-True ($empty.Count -eq 0 -and $evidence[0].Status -eq 'Succeeded' -and $evidence[0].Records -eq 0) 'No pipeline output should produce successful empty evidence.'

        $actions = @({ $null }, { [pscustomobject]@{ id = 'first' }; $null })
        foreach ($action in $actions) {
            $evidence.Clear()
            $items = @(Invoke-S8Collection 'Malformed action' $action $evidence)
            Assert-True ($items.Count -eq 0 -and $evidence[0].Status -eq 'Failed' -and $evidence[0].Records -eq 0) 'Explicit null output should produce failed evidence and no records.'
            Assert-True ($evidence[0].Error -match 'null record') 'Expected the null record failure to be recorded.'
        }
    }

    Test-Case 'fixture collections reject null records and preserve an empty array' {
        $fixturePath = Join-Path $temp 'collection-fixtures.json'
        '{"empty":[],"nullValue":null,"nullRow":[null],"mixedRows":[{"id":"first"},null]}' |
            Set-Content -LiteralPath $fixturePath
        Assert-True (@(Get-S8Fixture -FixturePath $fixturePath -Name 'empty').Count -eq 0) 'Expected the empty fixture to emit no rows.'
        foreach ($name in @('nullValue', 'nullRow', 'mixedRows')) {
            Assert-Rejected { Get-S8Fixture -FixturePath $fixturePath -Name $name } 'Fixture collection.*null record'
            $evidence = [Collections.ArrayList]::new()
            $items = @(Invoke-S8SourceCollection 'Malformed fixture' $name $fixturePath { throw 'Unexpected live action.' } $evidence)
            Assert-True ($items.Count -eq 0 -and $evidence[0].Status -eq 'Failed' -and $evidence[0].Records -eq 0) 'Expected failed fixture evidence and no records.'
        }
    }

    Test-Case 'zero rows write an empty JSON array and empty CSV' {
        $out = Join-Path $temp 'export'
        Export-S8Data -OutputPath $out -Name 'empty' -Data @()
        $json = Get-Content -LiteralPath (Join-Path $out 'empty.json') -Raw
        Assert-True ($json.Trim() -eq '[]') 'Expected the JSON array [].'
        Assert-True (-not (Get-Content -LiteralPath (Join-Path $out 'empty.csv') -Raw).Trim()) 'Expected empty CSV.'
    }

    Test-Case 'empty JSON export replaces a previous record export' {
        $out = Join-Path $temp 'export'
        Export-S8Data -OutputPath $out -Name 'replace' -Data @([pscustomobject]@{ id = 'old' })
        Assert-True (((Get-Content -LiteralPath (Join-Path $out 'replace.json') -Raw) | ConvertFrom-Json).id -eq 'old') 'Expected the existing single-record shape.'
        Export-S8Data -OutputPath $out -Name 'replace' -Data @()
        Assert-True ((Get-Content -LiteralPath (Join-Path $out 'replace.json') -Raw).Trim() -eq '[]') 'Expected the stale record to be replaced by [].'
    }

    Test-Case 'untrusted Graph endpoints are rejected before the next request' {
        $badUris = @(
            'http://graph.microsoft.com/v1.0/users',
            'https://example.invalid/graph',
            'https://graph.microsoft.com.example.invalid/v1.0/users',
            'https://graph.microsoft.com:8443/v1.0/users',
            'https://fixture@graph.microsoft.com/v1.0/users',
            '/v1.0/users'
        )
        foreach ($badUri in $badUris) {
            $global:S8ModuleTest.Requests.Clear()
            $global:S8ModuleTest.Responses = @{
                $initialUri = [pscustomobject]@{ value = @(); '@odata.nextLink' = $badUri }
            }
            Assert-Rejected { Get-S8GraphCollection $initialUri } 'trusted Microsoft Graph HTTPS'
            Assert-True ($global:S8ModuleTest.Requests.Count -eq 1) 'An untrusted continuation reached the request boundary.'
            Assert-Rejected { Get-S8GraphCollection $badUri } 'trusted Microsoft Graph HTTPS'
            Assert-True ($global:S8ModuleTest.Requests.Count -eq 1) 'An untrusted initial URI reached the request boundary.'
        }
    }

    Test-Case 'an invalid continuation type is rejected' {
        $continuations = @()
        $continuations += ,@($secondUri)
        $continuations += $false
        $continuations += 0
        foreach ($continuation in $continuations) {
            $global:S8ModuleTest.Requests.Clear()
            $global:S8ModuleTest.Responses = @{
                $initialUri = [pscustomobject]@{ value = @(); '@odata.nextLink' = $continuation }
            }
            Assert-Rejected { Get-S8GraphCollection $initialUri } 'trusted Microsoft Graph HTTPS'
            Assert-True ($global:S8ModuleTest.Requests.Count -eq 1) 'An invalid continuation reached the request boundary.'
        }
    }

    Test-Case 'cyclic continuation is rejected before re-requesting a page' {
        $global:S8ModuleTest.Requests.Clear()
        $global:S8ModuleTest.Responses = @{
            $initialUri = [pscustomobject]@{ value = @(); '@odata.nextLink' = $secondUri }
            $secondUri = [pscustomobject]@{ value = @(); '@odata.nextLink' = 'https://GRAPH.microsoft.com:443/v1.0/subscribedSkus' }
        }
        Assert-Rejected { Get-S8GraphCollection $initialUri } 'cycle'
        Assert-True ($global:S8ModuleTest.Requests.Count -eq 2) 'A repeated page reached the request boundary.'
    }

    Test-Case 'unique continuations stop at the fixed page limit' {
        $global:S8ModuleTest.Requests.Clear()
        $global:S8ModuleTest.Endless = $true
        try {
            Assert-Rejected { Get-S8GraphCollection $initialUri } 'page limit'
            Assert-True ($global:S8ModuleTest.Requests.Count -eq 1000) 'Expected the page limit to stop further requests.'
        }
        finally { $global:S8ModuleTest.Endless = $false }
    }

    Test-Case 'the manifest exposes the versioned public module' {
        $module = Get-Module -Name S8.M365
        Assert-True ($module.Version -eq [version]'1.1.1') 'Expected module version 1.1.1.'
        $commands = @(
            'Complete-S8Run', 'Connect-S8Graph', 'Export-S8Data', 'Get-S8Configuration',
            'Get-S8Fixture', 'Get-S8GraphCollection', 'Initialize-S8Runtime',
            'Invoke-S8Collection', 'Invoke-S8SourceCollection', 'Set-S8Configuration', 'Write-S8Report'
        )
        Assert-True ((($module.ExportedFunctions.Keys | Sort-Object) -join ',') -eq ($commands -join ',')) 'Expected the public function set.'
    }

    Test-Case 'configuration round-trip writes exactly the two permitted IDs' {
        $path = Join-Path $temp 'config/alternate.json'
        Assert-True ($null -eq (Get-S8Configuration -Path $path)) 'Expected missing configuration to be represented by no value.'
        $configured = Set-S8Configuration -Path $path -TenantId $tenantId -ClientId $clientId.ToUpperInvariant()
        Assert-True ($configured.ClientId -ceq $clientId) 'Expected a normalized client ID.'
        $raw = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        Assert-True ((($raw.PSObject.Properties.Name | Sort-Object) -join ',') -eq 'ClientId,TenantId') 'Expected exactly the two public settings.'
        $saved = Get-S8Configuration -Path $path
        Assert-True ($saved.TenantId -eq $tenantId -and $saved.ClientId -ceq $clientId) 'Expected the same normalized IDs after read-back.'

        Set-S8Configuration -Path $path -TenantId $otherTenant -ClientId $otherClient | Out-Null
        Assert-True ((Get-S8Configuration -Path $path).TenantId -eq $otherTenant) 'Expected a valid update to replace the prior configuration.'
        Assert-Rejected { Set-S8Configuration -Path $path -TenantId 'common' -ClientId $clientId } 'TenantId.*GUID'
        Assert-True ((Get-S8Configuration -Path $path).TenantId -eq $otherTenant) 'An invalid update modified the previous configuration.'
    }

    Test-Case 'saving only a tenant removes a previously configured custom client' {
        $path = Join-Path $temp 'config/default-client.json'
        Set-S8Configuration -Path $path -TenantId $tenantId -ClientId $clientId | Out-Null
        $configured = Set-S8Configuration -Path $path -TenantId $otherTenant.ToUpperInvariant()
        Assert-True ($configured.TenantId -ceq $otherTenant -and $null -eq $configured.ClientId) 'Expected normalized tenant-only configuration.'
        $raw = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        Assert-True ((($raw.PSObject.Properties.Name | Sort-Object) -join ',') -ceq 'TenantId') 'The default configuration should store only TenantId.'
        $saved = Get-S8Configuration -Path $path
        Assert-True ($saved.TenantId -ceq $otherTenant -and $null -eq $saved.ClientId) 'Expected tenant and null client from the saved configuration.'

        foreach ($invalidClient in @('', $null, 'bogus', '00000000-0000-0000-0000-000000000000')) {
            Assert-Rejected { Set-S8Configuration -Path $path -TenantId $tenantId -ClientId $invalidClient } 'ClientId.*GUID'
            Assert-True ((Get-S8Configuration -Path $path).TenantId -ceq $otherTenant) 'An invalid client modified the existing configuration.'
        }
    }

    Test-Case 'configuration rejects extra or malformed fields' {
        $path = Join-Path $temp 'malformed.json'
        $documents = @(
            '{"TenantId":"bad","ClientId":"a0000000-0000-0000-0000-000000000002"}',
            '{"TenantId":"90000000-0000-0000-0000-000000000001","ClientId":"00000000-0000-0000-0000-000000000000"}',
            '{"TenantId":"90000000-0000-0000-0000-000000000001","ClientId":"a0000000-0000-0000-0000-000000000002","AccessToken":"synthetic"}',
            '{"TenantId":"90000000-0000-0000-0000-000000000001","ClientId":["a0000000-0000-0000-0000-000000000002"]}',
            '[{"TenantId":"90000000-0000-0000-0000-000000000001","ClientId":"a0000000-0000-0000-0000-000000000002"}]',
            '{}',
            '{"ClientId":"a0000000-0000-0000-0000-000000000002"}',
            '{"TenantId":"90000000-0000-0000-0000-000000000001","ClientId":null}',
            '{"TenantId":"90000000-0000-0000-0000-000000000001","ClientId":""}',
            '{"TenantId":"90000000-0000-0000-0000-000000000001","TenantId":"90000000-0000-0000-0000-000000000001"}',
            '{"TenantId":"unknown-value","TenantId":"90000000-0000-0000-0000-000000000001","ClientId":"a0000000-0000-0000-0000-000000000002"}',
            '{"TenantId":" 90000000-0000-0000-0000-000000000001 ","ClientId":"a0000000-0000-0000-0000-000000000002"}',
            '{'
        )
        foreach ($document in $documents) {
            Set-Content -LiteralPath $path -Value $document
            Assert-Rejected { Get-S8Configuration -Path $path } 'S8 connection configuration|GUID'
        }
    }

    Test-Case 'unapproved or write scopes are rejected before calling Graph Authentication' {
        $unapproved = @('Directory.ReadWrite.All', 'Mail.Read', '.default', 'https://graph.microsoft.com/.default', 'User.Read.All User.ReadWrite.All')
        $global:S8ModuleTest.Context = $null
        $global:S8ModuleTest.ContextReads = 0
        $global:S8ModuleTest.Disconnects = 0
        $global:S8ModuleTest.Connects.Clear()
        foreach ($scope in $unapproved) {
            Assert-Rejected {
                Connect-S8Graph -Scopes @('Organization.Read.All', $scope) -TenantId $tenantId -ClientId $clientId -DeviceCode
            } 'approved read-only Microsoft Graph scopes'
        }
        Assert-True ($global:S8ModuleTest.Connects.Count -eq 0 -and $global:S8ModuleTest.ContextReads -eq 0 -and $global:S8ModuleTest.Disconnects -eq 0) 'Rejected scopes reached Graph Authentication.'
    }

    Test-Case 'the existing package and example read scopes are accepted' {
        $approved = @(
            'Application.Read.All', 'AuditLog.Read.All', 'Directory.Read.All', 'Domain.Read.All',
            'Files.Read.All', 'Group.Read.All', 'InformationProtectionPolicy.Read.All',
            'LicenseAssignment.Read.All', 'Organization.Read.All', 'Policy.Read.All',
            'Reports.Read.All', 'ServiceMessage.Read.All', 'Sites.Read.All', 'Team.ReadBasic.All',
            'User.Read.All'
        )
        $global:S8ModuleTest.Context = $null
        $context = Connect-S8Graph -Scopes $approved -TenantId $tenantId -ClientId $clientId -DeviceCode
        Assert-True (($context.Scopes -join ',') -eq ($approved -join ',')) 'The existing package and example scopes must remain available.'
    }

    Test-Case 'explicit device authentication binds process tenant, client, and scopes' {
        $global:S8ModuleTest.Context = $null
        $global:S8ModuleTest.Connects.Clear()
        $context = Connect-S8Graph -Scopes $scopes -TenantId $tenantId -ClientId $clientId -DeviceCode
        $call = $global:S8ModuleTest.Connects[0]
        Assert-True ($global:S8ModuleTest.Connects.Count -eq 1 -and $call.UseDeviceCode.IsPresent) 'Expected one device-code sign-in.'
        Assert-True ($call.ContextScope -eq 'Process' -and $call.Scopes[0] -eq 'Organization.Read.All') 'Expected process scope and the requested permission.'
        Assert-True ($context.TenantId -eq $tenantId -and $context.ClientId -eq $clientId) 'Expected a context for the requested tenant and application.'
        Connect-S8Graph -Scopes $scopes -TenantId $tenantId -ClientId $clientId -DeviceCode | Out-Null
        Assert-True ($global:S8ModuleTest.Connects.Count -eq 1) 'Expected reuse of the matching process-bound context.'
    }

    Test-Case 'tenant-only device sign-in chooses the SDK default and reuses only the bound client' {
        $global:S8ModuleTest.Context = [pscustomobject]@{
            TenantId = $tenantId
            ClientId = $otherClient
            ContextScope = 'Process'
            Environment = 'Global'
            AuthType = 'Delegated'
            TokenCredentialType = 'DeviceCode'
            Scopes = $scopes
        }
        $global:S8ModuleTest.Connects.Clear()
        $global:S8ModuleTest.Disconnects = 0

        $context = Connect-S8Graph -Scopes $scopes -TenantId $tenantId -DeviceCode
        $call = $global:S8ModuleTest.Connects[0]
        Assert-True ($global:S8ModuleTest.Connects.Count -eq 1 -and $global:S8ModuleTest.Disconnects -eq 1) 'The ambient custom context should be replaced by a fresh default connection.'
        Assert-True ($call.TenantId -eq $tenantId -and $call.ContextScope -eq 'Process' -and $call.UseDeviceCode.IsPresent) 'The SDK must receive the tenant, process scope, and device-code option.'
        Assert-True (-not $call.ContainsKey('ClientId')) 'The default application should be selected by the SDK.'
        Assert-True ($context.TenantId -eq $tenantId -and $context.ClientId -eq $sdkClientId) 'Expected the SDK-selected client in the validated context.'

        Connect-S8Graph -Scopes $scopes -TenantId $tenantId -DeviceCode | Out-Null
        Assert-True ($global:S8ModuleTest.Connects.Count -eq 1) 'The same validated default connection should be reusable.'

        $global:S8ModuleTest.Context.ClientId = $otherClient
        $context = Connect-S8Graph -Scopes $scopes -TenantId $tenantId -DeviceCode
        Assert-True ($global:S8ModuleTest.Connects.Count -eq 2 -and $global:S8ModuleTest.Disconnects -eq 2 -and $context.ClientId -eq $sdkClientId) 'A changed client must trigger a fresh SDK default connection.'
    }

    Test-Case 'a tenant-only sign-in rejects an invalid SDK-selected client or incorrect context' {
        $overrides = @(
            @{ ClientId = $null }, @{ ClientId = 'not-a-client' },
            @{ ClientId = '00000000-0000-0000-0000-000000000000' },
            @{ TenantId = $otherTenant }, @{ ContextScope = 'CurrentUser' },
            @{ Environment = 'USGov' }, @{ AuthType = 'AppOnly' },
            @{ TokenCredentialType = 'InteractiveBrowser' }, @{ Scopes = @('User.Read') }
        )
        foreach ($override in $overrides) {
            $global:S8ModuleTest.Context = $null
            $global:S8ModuleTest.Disconnects = 0
            $global:S8ModuleTest.Overrides = $override
            try {
                Assert-Rejected { Connect-S8Graph -Scopes $scopes -TenantId $tenantId -DeviceCode } 'Graph context'
                Assert-True ($global:S8ModuleTest.Disconnects -eq 1 -and $null -eq $global:S8ModuleTest.Context) 'The invalid SDK default context must be disconnected.'
            }
            finally { $global:S8ModuleTest.Overrides = @{} }
        }
    }

    Test-Case 'an interactive tenant-only sign-in replaces a device-code context' {
        $global:S8ModuleTest.Context = $null
        Connect-S8Graph -Scopes $scopes -TenantId $tenantId -DeviceCode | Out-Null
        $global:S8ModuleTest.Connects.Clear()
        $global:S8ModuleTest.Disconnects = 0
        $context = Connect-S8Graph -Scopes $scopes -TenantId $tenantId
        Assert-True ($global:S8ModuleTest.Connects.Count -eq 1 -and $global:S8ModuleTest.Disconnects -eq 1) 'An interactive sign-in must replace the incompatible device-code context.'
        Assert-True ($context.TokenCredentialType -eq 'InteractiveBrowser' -and $context.ClientId -eq $sdkClientId) 'Expected the interactive SDK default context.'
    }

    Test-Case 'foreign, persistent, or insufficient cached contexts are replaced' {
        $cacheOverrides = @(
            @{ TenantId = $otherTenant },
            @{ ClientId = $otherClient },
            @{ ContextScope = 'CurrentUser' },
            @{ Scopes = @('User.Read') },
            @{ AuthType = 'AppOnly' },
            @{ Environment = 'USGov' },
            @{ TokenCredentialType = 'InteractiveBrowser' }
        )
        foreach ($override in $cacheOverrides) {
            $cached = @{
                TenantId = $tenantId
                ClientId = $clientId
                ContextScope = 'Process'
                Scopes = $scopes
                AuthType = 'Delegated'
                Environment = 'Global'
                TokenCredentialType = 'DeviceCode'
            }
            foreach ($key in $override.Keys) { $cached[$key] = $override[$key] }
            $global:S8ModuleTest.Context = [pscustomobject]$cached
            $global:S8ModuleTest.Connects.Clear()
            $global:S8ModuleTest.Disconnects = 0
            $context = Connect-S8Graph -Scopes $scopes -TenantId $tenantId -ClientId $clientId -DeviceCode
            Assert-True ($context.TenantId -eq $tenantId -and $context.ClientId -eq $clientId -and $context.ContextScope -eq 'Process') 'Unexpected context returned.'
            Assert-True ($global:S8ModuleTest.Disconnects -eq 1 -and $global:S8ModuleTest.Connects.Count -eq 1) 'Expected the incompatible cache to be discarded before signing in.'
        }
    }

    Test-Case 'mismatched or incomplete context after sign-in fails closed' {
        $returnedOverrides = @(
            @{ TenantId = $otherTenant },
            @{ ClientId = $otherClient },
            @{ ContextScope = 'CurrentUser' },
            @{ Scopes = @() }
        )
        foreach ($override in $returnedOverrides) {
            $global:S8ModuleTest.Context = $null
            $global:S8ModuleTest.Overrides = $override
            $global:S8ModuleTest.Disconnects = 0
            try {
                Assert-Rejected { Connect-S8Graph -Scopes $scopes -TenantId $tenantId -ClientId $clientId -DeviceCode } 'Graph context'
                Assert-True ($global:S8ModuleTest.Disconnects -eq 1 -and $null -eq $global:S8ModuleTest.Context) 'Expected the unacceptable sign-in context to be discarded.'
            }
            finally { $global:S8ModuleTest.Overrides = @{} }
        }
    }

    Test-Case 'a cached context with a write scope is discarded before reconnecting' {
        $global:S8ModuleTest.Context = $null
        $cached = Connect-S8Graph -Scopes $scopes -TenantId $tenantId -ClientId $clientId -DeviceCode
        $cached.Scopes = $scopes + 'Directory.ReadWrite.All'
        $global:S8ModuleTest.Connects.Clear()
        $global:S8ModuleTest.Disconnects = 0

        $context = Connect-S8Graph -Scopes $scopes -TenantId $tenantId -ClientId $clientId -DeviceCode
        Assert-True ($global:S8ModuleTest.Disconnects -eq 1 -and $global:S8ModuleTest.Connects.Count -eq 1) 'A cached write scope must force a new read-only sign-in.'
        Assert-True ('Directory.ReadWrite.All' -notin $context.Scopes) 'The returned Graph context still has a write scope.'
    }

    Test-Case 'a fresh Graph context with an unapproved grant fails and is disconnected' {
        foreach ($unapprovedGrant in @('Directory.ReadWrite.All', '.default', 'Mail.Read')) {
            $global:S8ModuleTest.Context = $null
            $global:S8ModuleTest.Disconnects = 0
            $global:S8ModuleTest.Overrides = @{ Scopes = $scopes + $unapprovedGrant }
            try {
                Assert-Rejected {
                    Connect-S8Graph -Scopes $scopes -TenantId $tenantId -ClientId $clientId -DeviceCode
                } 'Graph context.*scopes'
                Assert-True ($global:S8ModuleTest.Disconnects -eq 1 -and $null -eq $global:S8ModuleTest.Context) 'An unapproved fresh Graph context must be disconnected.'
            }
            finally { $global:S8ModuleTest.Overrides = @{} }
        }
    }

    Test-Case 'an approved read context can include standard identity grants' {
        $global:S8ModuleTest.Context = $null
        $safeGrants = $scopes + @('User.Read.All', 'openid', 'profile', 'email', 'offline_access')
        $global:S8ModuleTest.Overrides = @{ Scopes = $safeGrants }
        try {
            $context = Connect-S8Graph -Scopes $scopes -TenantId $tenantId -ClientId $clientId -DeviceCode
            Assert-True (($context.Scopes -join ',') -eq ($safeGrants -join ',')) 'Expected the approved read and identity grants to be accepted.'
            $global:S8ModuleTest.Responses = @{ $initialUri = [pscustomobject]@{ value = @() } }
            Assert-True (@(Get-S8GraphCollection $initialUri).Count -eq 0) 'Approved grants must still permit bound Graph reads.'
        }
        finally { $global:S8ModuleTest.Overrides = @{} }
    }

    Test-Case 'Graph reads stop when a bound session changes between pages' {
        $global:S8ModuleTest.Context = $null
        $global:S8ModuleTest.Requests.Clear()
        $global:S8ModuleTest.Responses = @{
            $initialUri = [pscustomobject]@{ value = @(); '@odata.nextLink' = $secondUri }
            $secondUri = [pscustomobject]@{ value = @() }
        }
        try {
            Connect-S8Graph -Scopes $scopes -TenantId $tenantId -ClientId $clientId -DeviceCode | Out-Null
            $global:S8ModuleTest.SwitchTenantAfterRequest = $otherTenant
            Assert-Rejected { Get-S8GraphCollection $initialUri } 'Graph context.*changed'
            Assert-True ($global:S8ModuleTest.Requests.Count -eq 1) 'A continuation ran after the tenant changed.'
        }
        finally { $global:S8ModuleTest.SwitchTenantAfterRequest = $null }
    }

    Test-Case 'Graph reads stop if a write scope appears between pages' {
        $global:S8ModuleTest.Context = $null
        $global:S8ModuleTest.Requests.Clear()
        $global:S8ModuleTest.Responses = @{
            $initialUri = [pscustomobject]@{ value = @(); '@odata.nextLink' = $secondUri }
            $secondUri = [pscustomobject]@{ value = @() }
        }
        try {
            Connect-S8Graph -Scopes $scopes -TenantId $tenantId -ClientId $clientId -DeviceCode | Out-Null
            $global:S8ModuleTest.GrantedScopesAfterRequest = $scopes + 'Directory.ReadWrite.All'
            Assert-Rejected { Get-S8GraphCollection $initialUri } 'Graph context.*changed'
            Assert-True ($global:S8ModuleTest.Requests.Count -eq 1) 'A continuation ran after the context gained a write scope.'
        }
        finally { $global:S8ModuleTest.GrantedScopesAfterRequest = $null }
    }

    Test-Case 'Graph reads stop if the SDK default client changes between pages' {
        $global:S8ModuleTest.Context = $null
        $global:S8ModuleTest.Requests.Clear()
        $global:S8ModuleTest.Responses = @{
            $initialUri = [pscustomobject]@{ value = @(); '@odata.nextLink' = $secondUri }
            $secondUri = [pscustomobject]@{ value = @() }
        }
        try {
            Connect-S8Graph -Scopes $scopes -TenantId $tenantId -DeviceCode | Out-Null
            $global:S8ModuleTest.SwitchClientAfterRequest = $otherClient
            Assert-Rejected { Get-S8GraphCollection $initialUri } 'Graph context.*changed'
            Assert-True ($global:S8ModuleTest.Requests.Count -eq 1) 'A continuation ran after the SDK-selected client changed.'
        }
        finally { $global:S8ModuleTest.SwitchClientAfterRequest = $null }
    }

    Test-Case 'saved custom configuration stays compatible and explicit tenant takes precedence' {
        $saved = Set-S8Configuration -TenantId $tenantId -ClientId $clientId
        $expectedPath = if ($env:OS -eq 'Windows_NT') {
            Join-Path $env:LOCALAPPDATA 'System8/connection.json'
        }
        else { Join-Path $env:XDG_CONFIG_HOME 'system8/connection.json' }
        Assert-True (Test-Path -LiteralPath $expectedPath -PathType Leaf) 'Expected the per-user configuration location.'
        $global:S8ModuleTest.Context = $null
        try {
            $context = Connect-S8Graph -Scopes $scopes -DeviceCode
            Assert-True ($context.TenantId -eq $saved.TenantId -and $context.ClientId -eq $saved.ClientId) 'Expected the saved configuration to bind sign-in.'
            Assert-Rejected { Connect-S8Graph -Scopes $scopes -ClientId $otherClient -DeviceCode } 'ClientId.*requires.*TenantId'
            foreach ($invalidClient in @('', $null, 'bogus')) {
                Assert-Rejected { Connect-S8Graph -Scopes $scopes -TenantId $otherTenant -ClientId $invalidClient } 'ClientId.*GUID'
            }
            $context = Connect-S8Graph -Scopes $scopes -TenantId $otherTenant -DeviceCode
            $call = $global:S8ModuleTest.Connects[$global:S8ModuleTest.Connects.Count - 1]
            Assert-True ($context.TenantId -eq $otherTenant -and $context.ClientId -eq $sdkClientId -and -not $call.ContainsKey('ClientId')) 'An explicit tenant should not inherit a saved custom client.'
            $context = Connect-S8Graph -Scopes $scopes -TenantId $otherTenant -ClientId $otherClient -DeviceCode
            Assert-True ($context.TenantId -eq $otherTenant -and $context.ClientId -eq $otherClient) 'Expected a complete explicit pair to override the saved configuration.'
        }
        finally { Remove-Item -LiteralPath $expectedPath -ErrorAction SilentlyContinue }
    }

    Test-Case 'a saved tenant-only configuration selects the SDK default client' {
        $expectedPath = if ($env:OS -eq 'Windows_NT') {
            Join-Path $env:LOCALAPPDATA 'System8/connection.json'
        }
        else { Join-Path $env:XDG_CONFIG_HOME 'system8/connection.json' }
        $global:S8ModuleTest.Context = $null
        try {
            Set-S8Configuration -TenantId $otherTenant | Out-Null
            $context = Connect-S8Graph -Scopes $scopes -DeviceCode
            $call = $global:S8ModuleTest.Connects[$global:S8ModuleTest.Connects.Count - 1]
            Assert-True ($context.TenantId -eq $otherTenant -and $context.ClientId -eq $sdkClientId -and -not $call.ContainsKey('ClientId')) 'Expected the saved tenant and SDK-selected default client.'
        }
        finally { Remove-Item -LiteralPath $expectedPath -ErrorAction SilentlyContinue }
    }

    Test-Case 'legacy launcher without configuration signs in fresh within the process' {
        $global:S8ModuleTest.Context = [pscustomobject]@{ TenantId = $otherTenant; ClientId = $otherClient; Scopes = $scopes; ContextScope = 'CurrentUser' }
        $global:S8ModuleTest.Connects.Clear()
        $global:S8ModuleTest.Disconnects = 0
        $context = Connect-S8Graph $scopes -InstallDependencies
        $call = $global:S8ModuleTest.Connects[0]
        Assert-True ($context.ContextScope -eq 'Process' -and $global:S8ModuleTest.Disconnects -eq 1) 'Expected a fresh process-scoped sign-in.'
        Assert-True (-not $call.ContainsKey('TenantId') -and -not $call.ContainsKey('ClientId')) 'Expected the legacy Graph application and account selection.'
        Assert-Rejected { Connect-S8Graph -Scopes $scopes -DeviceCode } 'requires TenantId'
        $global:S8ModuleTest.Requests.Clear()
        $global:S8ModuleTest.Responses = @{ $initialUri = [pscustomobject]@{ value = @() } }
        $global:S8ModuleTest.Context.TenantId = $otherTenant
        Assert-Rejected { Get-S8GraphCollection $initialUri } 'Graph context.*changed'
        Assert-True ($global:S8ModuleTest.Requests.Count -eq 0) 'A request used a different tenant than the one selected by the launcher.'
    }

    Test-Case 'lookalike sibling authentication module is outside the isolated toolchain' {
        $outsideRoot = Join-Path $env:S8_TOOLCHAIN_ROOT 'Modules-other'
        New-Item -ItemType Directory -Path $outsideRoot -Force | Out-Null
        Copy-Item -LiteralPath $authRoot -Destination $outsideRoot -Recurse
        $env:PSModulePath = $outsideRoot
        $global:S8ModuleTest.Connects.Clear()
        try {
            Assert-Rejected { Connect-S8Graph -Scopes $scopes -TenantId $tenantId -ClientId $clientId } 'isolated Microsoft Graph module'
            Assert-True ($global:S8ModuleTest.Connects.Count -eq 0) 'The out-of-root module reached the sign-in boundary.'
        }
        finally { $env:PSModulePath = $moduleRoot + [IO.Path]::PathSeparator + $previousModulePath }
    }
}
finally {
    Remove-Module -Name S8.M365,Microsoft.Graph.Authentication -ErrorAction SilentlyContinue
    Remove-Variable -Name S8ModuleTest -Scope Global -ErrorAction SilentlyContinue
    $env:S8_TOOLCHAIN_ROOT = $previousToolchain
    $env:PSModulePath = $previousModulePath
    $env:LOCALAPPDATA = $previousLocalAppData
    $env:XDG_CONFIG_HOME = $previousXdg
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:Failures.Count) { throw "$($script:Failures.Count) test case(s) failed. $($script:Passes) passed." }
Write-Host "S8_MODULE_TESTS_PASSED ($($script:Passes) cases)"
