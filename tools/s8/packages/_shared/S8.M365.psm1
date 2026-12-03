Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
function Initialize-S8Runtime { if($PSVersionTable.PSVersion.Major -lt 5){throw 'PowerShell 5.1 or 7+ required.'}; if($PSVersionTable.PSVersion.Major -eq 5){[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12}; $global:ProgressPreference='SilentlyContinue' }

$script:S8GraphBinding = $null
$script:S8GraphReadScopes = [Collections.Generic.HashSet[string]]::new(
    [string[]]@(
        'Application.Read.All', 'AuditLog.Read.All', 'Directory.Read.All', 'Domain.Read.All',
        'Files.Read.All', 'Group.Read.All', 'InformationProtectionPolicy.Read.All',
        'LicenseAssignment.Read.All', 'Organization.Read.All', 'Policy.Read.All',
        'Reports.Read.All', 'ServiceMessage.Read.All', 'Sites.Read.All', 'Team.ReadBasic.All',
        'User.Read.All'
    ),
    [StringComparer]::OrdinalIgnoreCase
)

$script:S8GraphGrantedScopes = [Collections.Generic.HashSet[string]]::new(
    $script:S8GraphReadScopes, [StringComparer]::OrdinalIgnoreCase
)
$script:S8GraphGrantedScopes.UnionWith([string[]]@('openid', 'profile', 'email', 'offline_access'))

function Get-S8ConfigurationPath {
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        $base = $env:LOCALAPPDATA
        if (-not $base) {
            $base = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
        }
        return (Join-Path $base 'System8/connection.json')
    }

    $base = $env:XDG_CONFIG_HOME
    if (-not $base) { $base = Join-Path $HOME '.config' }
    Join-Path $base 'system8/connection.json'
}

function ConvertTo-S8ConnectionId {
    param([object]$Value, [string]$Name)

    $id = [guid]::Empty
    if ($Value -isnot [string] -or -not [guid]::TryParseExact($Value, 'D', [ref]$id) -or $id -eq [guid]::Empty) {
        throw "$Name must be a nonzero GUID in standard hyphenated form."
    }
    $normalized = $id.ToString('D')
    if (-not $Value.Equals($normalized, [StringComparison]::OrdinalIgnoreCase)) {
        throw "$Name must be a nonzero GUID in standard hyphenated form."
    }
    $normalized
}

function Get-S8Configuration {
    [CmdletBinding()]
    param([ValidateNotNullOrEmpty()][string]$Path = (Get-S8ConfigurationPath))

    if (-not (Test-Path -LiteralPath $Path)) { return }

    try {
        $raw = Get-Content -LiteralPath $Path -Raw
        if (-not $raw -or -not $raw.TrimStart().StartsWith('{')) { throw 'Expected an object.' }
        $configuration = ConvertFrom-Json -InputObject $raw
    }
    catch {
        throw 'The S8 connection configuration must be a valid JSON object.'
    }

    # Count raw member names because ConvertFrom-Json can collapse duplicate keys.
    $memberCount = [regex]::Matches($raw, '"(?:[^"\\]|\\.)*"\s*:').Count
    $keys = @($configuration.PSObject.Properties | ForEach-Object -MemberName Name)
    $otherKeys = @($keys | Where-Object { $_ -cnotin @('TenantId', 'ClientId') })
    if ($memberCount -ne $keys.Count -or 'TenantId' -cnotin $keys -or $otherKeys.Count) {
        throw 'The S8 connection configuration must contain TenantId and may contain ClientId.'
    }

    [pscustomobject]@{
        TenantId = ConvertTo-S8ConnectionId $configuration.TenantId 'TenantId'
        ClientId = if ('ClientId' -cin $keys) { ConvertTo-S8ConnectionId $configuration.ClientId 'ClientId' }
    }
}

function Set-S8Configuration {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TenantId,
        [string]$ClientId,
        [ValidateNotNullOrEmpty()][string]$Path = (Get-S8ConfigurationPath)
    )

    $settings = [ordered]@{
        TenantId = ConvertTo-S8ConnectionId $TenantId 'TenantId'
    }
    if ($PSBoundParameters.ContainsKey('ClientId')) {
        $settings.ClientId = ConvertTo-S8ConnectionId $ClientId 'ClientId'
    }
    $file = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $directory = [IO.Path]::GetDirectoryName($file)
    [void][IO.Directory]::CreateDirectory($directory)
    $temporary = Join-Path $directory ".s8-connection-$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($temporary, (ConvertTo-Json -InputObject $settings))
        if ([IO.File]::Exists($file)) {
            [IO.File]::Replace($temporary, $file, [NullString]::Value)
        }
        else {
            [IO.File]::Move($temporary, $file)
        }
    }
    finally {
        [IO.File]::Delete($temporary)
    }
    [pscustomobject]@{
        TenantId = $settings.TenantId
        ClientId = $settings['ClientId']
    }
}

function Get-S8GraphAuthentication {
    if (-not $env:S8_TOOLCHAIN_ROOT) {
        throw 'The isolated System 8 toolchain is not active. Start this tool from the dashboard or a System 8 command shortcut.'
    }

    $moduleName = 'Microsoft.Graph.Authentication'
    $modulesRoot = Join-Path $env:S8_TOOLCHAIN_ROOT 'Modules'
    $expectedDirectory = [IO.Path]::GetFullPath((Join-Path $modulesRoot $moduleName))
    $expectedPrefix = $expectedDirectory + [IO.Path]::DirectorySeparatorChar
    $comparison = if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        [StringComparison]::OrdinalIgnoreCase
    }
    else { [StringComparison]::Ordinal }

    $authentication = Get-Module -ListAvailable -Name $moduleName |
        Where-Object { [IO.Path]::GetFullPath($_.Path).StartsWith($expectedPrefix, $comparison) } |
        Sort-Object Version -Descending | Select-Object -First 1
    if (-not $authentication) {
        throw 'The isolated Microsoft Graph module is missing or invalid. Re-run the System 8 installer to repair the toolchain.'
    }

    # Reject links within the toolchain's module path that can redirect the import outside it.
    $entry = Get-Item -LiteralPath $authentication.Path
    $modulesPath = [IO.Path]::GetFullPath($modulesRoot)
    while ($entry.FullName.StartsWith($modulesPath, $comparison)) {
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw 'The isolated Microsoft Graph module is missing or invalid. Re-run the System 8 installer to repair the toolchain.'
        }
        if ($entry.FullName.Equals($modulesPath, $comparison)) { break }
        $entry = Get-Item -LiteralPath ([IO.Path]::GetDirectoryName($entry.FullName))
    }

    Import-Module -Name $authentication.Path -PassThru
}

function Test-S8GraphContext {
    param([object]$Context, [hashtable]$Expected, [string[]]$Scopes)

    if ($null -eq $Context) { return $false }
    foreach ($name in $Expected.Keys) {
        $property = $Context.PSObject.Properties[$name]
        if ($null -eq $property -or [string]$property.Value -ne $Expected[$name]) { return $false }
    }

    $granted = $Context.PSObject.Properties['Scopes']
    if ($null -eq $granted) { return $false }
    foreach ($scope in $granted.Value) {
        if ($scope -isnot [string] -or -not $script:S8GraphGrantedScopes.Contains($scope)) { return $false }
    }
    foreach ($scope in $Scopes) {
        if ($scope -notin $granted.Value) { return $false }
    }
    $true
}

function Connect-S8Graph {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][ValidateNotNullOrEmpty()][string[]]$Scopes,
        [switch]$InstallDependencies,
        [string]$TenantId,
        [string]$ClientId,
        [switch]$DeviceCode
    )

    foreach ($scope in $Scopes) {
        if (-not $script:S8GraphReadScopes.Contains($scope)) {
            throw 'Specify only approved read-only Microsoft Graph scopes.'
        }
    }

    $explicitTenant = $PSBoundParameters.ContainsKey('TenantId')
    $explicitClient = $PSBoundParameters.ContainsKey('ClientId')
    if ($explicitClient -and -not $explicitTenant) { throw 'Specifying ClientId requires specifying TenantId.' }

    $configuration = if ($explicitTenant) {
        @{
            TenantId = ConvertTo-S8ConnectionId $TenantId 'TenantId'
            ClientId = if ($explicitClient) { ConvertTo-S8ConnectionId $ClientId 'ClientId' }
        }
    }
    else { Get-S8Configuration }
    if ($DeviceCode -and -not $configuration) {
        throw 'Device-code sign-in requires TenantId in parameters or saved configuration.'
    }

    $parameters = @{
        Scopes = $Scopes
        ContextScope = 'Process'
        Environment = 'Global'
        NoWelcome = $true
        ErrorAction = 'Stop'
    }
    $expected = @{ ContextScope = 'Process'; Environment = 'Global'; AuthType = 'Delegated' }
    if ($configuration) {
        $parameters.TenantId = $expected.TenantId = $configuration.TenantId
        if ($configuration.ClientId) {
            $parameters.ClientId = $expected.ClientId = $configuration.ClientId
        }
    }
    $usesDefaultClient = -not $parameters.ContainsKey('ClientId')
    if ($DeviceCode) {
        $parameters.UseDeviceCode = $true
        $expected.TokenCredentialType = 'DeviceCode'
    }
    elseif ($usesDefaultClient) {
        $expected.TokenCredentialType = 'InteractiveBrowser'
    }

    $graph = Get-S8GraphAuthentication
    $getContext = $graph.ExportedCommands['Get-MgContext']
    $disconnect = $graph.ExportedCommands['Disconnect-MgGraph']
    $context = & $getContext

    $canReuse = $null -ne $configuration
    if ($usesDefaultClient) {
        # Only a tenant-bound session that S8 established with the SDK default is reusable.
        $canReuse = $canReuse -and $script:S8GraphBinding -and $script:S8GraphBinding.DefaultClient -and
            $script:S8GraphBinding.Expected.TenantId -eq $configuration.TenantId
        if ($canReuse) { $expected.ClientId = $script:S8GraphBinding.Expected.ClientId }
    }

    if (-not $canReuse -or -not (Test-S8GraphContext $context $expected $Scopes)) {
        $script:S8GraphBinding = $null
        if ($context) { & $disconnect -ErrorAction Stop | Out-Null }

        $connect = $graph.ExportedCommands['Connect-MgGraph']
        # Graph writes the device login prompt to its output stream.
        & $connect @parameters | Out-Host
        $context = & $getContext

        try {
            if (-not (Test-S8GraphContext $context $expected $Scopes)) {
                throw 'The Graph context does not match the requested tenant, application, sign-in type, or scopes.'
            }
            if ($usesDefaultClient) {
                $selectedClient = $context.PSObject.Properties['ClientId']
                if ($null -eq $selectedClient) { throw 'The Graph context did not return a ClientId.' }
                $expected.ClientId = ConvertTo-S8ConnectionId $selectedClient.Value 'Graph context ClientId'
            }
        }
        catch {
            if ($context) { & $disconnect -ErrorAction Stop | Out-Null }
            throw
        }
    }

    if (-not $configuration) {
        $expected.TenantId = [string]$context.TenantId
    }
    $script:S8GraphBinding = @{
        Expected = $expected
        Scopes = $Scopes.Clone()
        DefaultClient = $null -ne $configuration -and $usesDefaultClient
    }
    $context
}

function Get-S8GraphCollection {
    param([Parameter(Mandatory)][string]$Uri)

    if (-not $script:S8GraphBinding) {
        throw 'Call Connect-S8Graph to establish a validated Graph context before requesting data.'
    }

    $graph = Get-S8GraphAuthentication
    $request = $graph.ExportedCommands['Invoke-MgGraphRequest']
    $getContext = $graph.ExportedCommands['Get-MgContext']
    $items = [Collections.Generic.List[object]]::new()
    $visited = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $pageLimit = 1000
    $next = $Uri

    while ($null -ne $next) {
        if ($next -is [string] -and $next.Length -eq 0) { break }
        $endpoint = $null
        if ($next -isnot [string] -or -not [uri]::TryCreate($next, [UriKind]::Absolute, [ref]$endpoint) -or
            $endpoint.Scheme -ne 'https' -or $endpoint.Host -ne 'graph.microsoft.com' -or
            -not $endpoint.IsDefaultPort -or $endpoint.UserInfo -or $endpoint.Fragment) {
            throw 'The request and each continuation must use the trusted Microsoft Graph HTTPS origin.'
        }
        if (-not $visited.Add($endpoint.AbsoluteUri)) { throw 'A cycle was detected in Graph pagination.' }
        if ($visited.Count -gt $pageLimit) { throw "The Graph pagination page limit of $pageLimit was exceeded." }

        if (-not (Test-S8GraphContext (& $getContext) $script:S8GraphBinding.Expected $script:S8GraphBinding.Scopes)) {
            throw 'The Graph context has changed since the System 8 connection was established.'
        }
        $page = & $request -Method GET -Uri $endpoint.AbsoluteUri -OutputType PSObject -ErrorAction Stop
        if ($null -eq $page) { throw 'The Graph response is missing.' }

        if ($page -is [Collections.IDictionary]) {
            $hasValue = $page.Contains('value')
            $values = $page['value']
            $next = $page['@odata.nextLink']
        }
        else {
            $value = $page.PSObject.Properties['value']
            $hasValue = $null -ne $value
            $values = if ($hasValue) { ,$value.Value } else { $null }
            $continuation = $page.PSObject.Properties['@odata.nextLink']
            $next = if ($null -ne $continuation) { ,$continuation.Value } else { $null }
        }

        if ($hasValue) {
            if ($null -eq $values) { throw 'The Graph response collection value is null.' }
            foreach ($item in $values) {
                if ($null -eq $item) { throw 'The Graph response collection contains a null record.' }
                $items.Add($item)
            }
        }
        else { $items.Add($page) }
    }
    $items.ToArray()
}

function Get-S8Fixture {
    param(
        [Parameter(Mandatory)][string]$FixturePath,
        [Parameter(Mandatory)][string]$Name
    )

    if (-not (Test-Path -LiteralPath $FixturePath -PathType Leaf)) { throw "Fixture not found: $FixturePath" }
    $document = Get-Content -LiteralPath $FixturePath -Raw | ConvertFrom-Json
    if ($null -eq $document) { throw "Fixture collection missing: $Name" }
    $collection = $document.PSObject.Properties[$Name]
    if ($null -eq $collection) { throw "Fixture collection missing: $Name" }

    $records = @($collection.Value)
    if ($records -contains $null) { throw "Fixture collection '$Name' contains a null record." }
    $records
}

function Invoke-S8Collection {
    param([string]$Name, [scriptblock]$Action, [System.Collections.IList]$Evidence)

    $started = Get-Date
    $result = [ordered]@{
        Collection = $Name
        Status = 'Succeeded'
        Records = 0
        Started = $started.ToString('o')
        Completed = $null
        Error = $null
    }
    try {
        $records = @(& $Action)
        if ($records -contains $null) { throw 'The collection contains a null record.' }
        $result.Records = $records.Count
        $records
    }
    catch {
        $result.Status = 'Failed'
        $result.Error = $_.Exception.Message
    }
    finally {
        $result.Completed = (Get-Date).ToString('o')
        [void]$Evidence.Add([pscustomobject]$result)
    }
}

function Invoke-S8SourceCollection { param([string]$Name,[string]$FixtureName,[string]$FixturePath,[scriptblock]$LiveAction,[System.Collections.IList]$Evidence) if($FixturePath){Invoke-S8Collection $Name {Get-S8Fixture $FixturePath $FixtureName} $Evidence}else{Invoke-S8Collection $Name $LiveAction $Evidence} }
function Export-S8Data {
    param([string]$OutputPath, [string]$Name, [AllowEmptyCollection()][object[]]$Data)

    New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null
    $items = @($Data | Where-Object { $null -ne $_ })
    $jsonPath = Join-Path $OutputPath "$Name.json"
    $csvPath = Join-Path $OutputPath "$Name.csv"
    if ($items.Count) {
        $items | ConvertTo-Json -Depth 30 | Set-Content -LiteralPath $jsonPath -Encoding UTF8
        $items | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding UTF8
    }
    else {
        Set-Content -LiteralPath $jsonPath -Value '[]' -Encoding UTF8
        Set-Content -LiteralPath $csvPath -Value '' -Encoding UTF8
    }
}
function Write-S8Report { param([string]$OutputPath,[string]$Title,[hashtable]$Sections,[string]$Mode='Read-only assessment') $content='';foreach($name in $Sections.Keys){$rows=@($Sections[$name]);$table=if($rows.Count){$rows|Select-Object -First 500|ConvertTo-Html -Fragment}else{'<p>No records returned.</p>'};$content+="<section><h2>$([Net.WebUtility]::HtmlEncode($name))</h2><p>$($rows.Count) records</p>$table</section>"};$html="<!doctype html><html><head><meta charset='utf-8'><title>$Title</title><style>body{background:#050608;color:#d8e4e2;font:14px Segoe UI,Arial;margin:32px}main{max-width:1500px;margin:auto}h1,h2{color:#32f5c8}section{border:1px solid #263737;background:#0a0e0f;padding:20px;margin:16px 0;overflow:auto}table{border-collapse:collapse;width:100%;font-size:12px}th,td{border-bottom:1px solid #263737;padding:7px;text-align:left;vertical-align:top}th{color:#32f5c8}</style></head><body><main><h1>$Title</h1><p>Generated: $(Get-Date -Format o) · Mode: $Mode</p>$content</main></body></html>";$html|Set-Content (Join-Path $OutputPath 'index.html') -Encoding UTF8 }
function Complete-S8Run { param([string]$OutputPath,[string]$Tool,[string]$Command,[object]$Context,[System.Collections.IList]$Evidence,[string]$Source='Live Graph') Export-S8Data $OutputPath 'collection-evidence' @($Evidence);[pscustomobject]@{SchemaVersion=1;Tool=$Tool;Command=$Command;Generated=(Get-Date).ToString('o');TenantId=if($Context){$Context.TenantId}else{$null};Account=if($Context){$Context.Account}else{$null};Mode='read-only';Source=$Source;Evidence=@($Evidence)}|ConvertTo-Json -Depth 20|Set-Content (Join-Path $OutputPath 'manifest.json') -Encoding UTF8 }
Export-ModuleMember -Function @(
    'Complete-S8Run', 'Connect-S8Graph', 'Export-S8Data', 'Get-S8Configuration',
    'Get-S8Fixture', 'Get-S8GraphCollection', 'Initialize-S8Runtime',
    'Invoke-S8Collection', 'Invoke-S8SourceCollection', 'Set-S8Configuration', 'Write-S8Report'
)
