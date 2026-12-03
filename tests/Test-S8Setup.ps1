# Portable release-transaction tests. Native Windows launcher checks run only on Windows.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$repo = Split-Path $PSScriptRoot -Parent
$setup = Join-Path $repo 'tools/s8/setup.ps1'
$manager = Join-Path $repo 'tools/s8/s8-user.ps1'
function Assert($Condition, $Message) { if (-not $Condition) { throw $Message } }
Assert (Test-Path $setup) 'A standalone setup that verifies archives and preserves the active release is required.'
. $setup
$work = Join-Path ([IO.Path]::GetTempPath()) ('s8-setup-test-' + [guid]::NewGuid())
$oldLocal = $env:LOCALAPPDATA
$source = Join-Path $work 'source'
$toolsDir = Join-Path $source 'tools/s8'
$assets = Join-Path $work 'assets'
$env:LOCALAPPDATA = Join-Path $work 'user'
$root = Join-Path $env:LOCALAPPDATA 'System8/Standalone'
$ps = (Get-Process -Id $PID).Path
$windows = [Environment]::OSVersion.Platform -eq 'Win32NT'
function Make-Zip($File, $Name, $Content) {
    $archive = [IO.Compression.ZipFile]::Open($File, 'Create')
    try {
        $entry = $archive.CreateEntry($Name)
        $writer = [IO.StreamWriter]::new($entry.Open())
        try { $writer.Write($Content) } finally { $writer.Dispose() }
    } finally { $archive.Dispose() }
}
function Expect-Failure($Action, $Pattern) {
    try { & $Action } catch { if ($_.Exception.Message -match $Pattern) { return }; throw }
    throw "Expected failure matching $Pattern"
}
try {
    & {
        $asked = [Collections.Generic.List[string]]::new()
        $promptTenant = [guid]::NewGuid().ToString()
        function Read-Host($Prompt) { $asked.Add($Prompt); $promptTenant }
        $settings = Get-S8SetupConnection
        Assert ($asked.Count -eq 1 -and $asked[0] -match 'tenant' -and $settings.Count -eq 1 -and $settings.TenantId -eq $promptTenant) 'Default setup should prompt only for the tenant.'
        $skipped = Get-S8SetupConnection -SkipConfigure
        Assert ($skipped.Count -eq 0 -and $asked.Count -eq 1) 'SkipConfigure should omit prompts and configuration.'
        $explicit = Get-S8SetupConnection -TenantId $promptTenant -ClientId ' '
        Assert ($explicit.Count -eq 1 -and $asked.Count -eq 1) 'Blank optional client IDs should use the SDK default.'
    }
    [void][IO.Directory]::CreateDirectory($assets)
    foreach ($dir in 'dashboard','manifests','packages/_shared','packages/m365') {
        [void][IO.Directory]::CreateDirectory((Join-Path $toolsDir $dir))
    }
    Copy-Item -LiteralPath $setup,$manager -Destination $toolsDir
    $isolation = Join-Path $repo 'tools/s8/invoke-user.ps1'
    Copy-Item -LiteralPath $isolation -Destination $toolsDir
    $lock = Get-Content (Join-Path $repo 'tools/s8/dashboard/toolchain.lock.json') -Raw | ConvertFrom-Json
    $runtime = Join-Path $assets 'powershell.zip'
    Make-Zip $runtime 'pwsh.exe' 'fixture runtime'
    $lock.powerShell.sha256 = (Get-FileHash $runtime).Hash
    foreach ($module in $lock.modules) {
        $file = Join-Path $assets ($module.name + '.nupkg')
        Make-Zip $file ($module.name + '.psd1') "@{ModuleVersion='2.38.1'}"
        $module.sha256 = (Get-FileHash $file).Hash
    }
    $lockPath = Join-Path $toolsDir 'dashboard/toolchain.lock.json'
    $lock | ConvertTo-Json -Depth 5 | Set-Content $lockPath
    '{"packages":[{"name":"m365"}]}' | Set-Content (Join-Path $toolsDir 'manifests/stable.json')
    $fixtureModule = Join-Path $toolsDir 'packages/_shared'
    "@{RootModule='S8.M365.psm1';ModuleVersion='1.1.1'}" | Set-Content (Join-Path $fixtureModule 'S8.M365.psd1')
    @'
function Get-FixtureVersion { "1.1.1" }
function Get-S8Configuration([string]$Path) {
    $saved = Get-Content $Path -Raw | ConvertFrom-Json -AsHashtable
    [pscustomobject]@{TenantId=$saved['TenantId'];ClientId=$saved['ClientId']}
}
function Set-S8Configuration([string]$TenantId,[string]$ClientId,[string]$Path = (Join-Path $env:LOCALAPPDATA 'System8/connection.json')) {
    if ($TenantId -notmatch '^[a-f0-9]{8}-') { throw 'Expected a hyphenated tenant ID.' }
    $saved = @{TenantId=$TenantId}
    if ($PSBoundParameters.ContainsKey('ClientId')) {
        if ($ClientId -notmatch '^[a-f0-9]{8}-') { throw 'Setup supplied an empty or malformed custom client ID.' }
        $saved.ClientId = $ClientId
    }
    $saved | ConvertTo-Json | Set-Content -LiteralPath $Path
}
'@ | Set-Content (Join-Path $fixtureModule 'S8.M365.psm1')
    'Import-Module (Join-Path $PSScriptRoot "S8.M365.psd1"); "package help"' | Set-Content (Join-Path $toolsDir 'packages/m365/m365.ps1')

    # Synthetic runtime bytes cannot execute. Exercise doctor/dispatch below under the real test host.
    function Test-S8Candidate($Release) {
        Assert (Test-Path (Join-Path $Release 'PowerShell/pwsh.exe')) 'Missing staged executable'
    }
    $connection = Join-Path $env:LOCALAPPDATA 'System8/connection.json'
    $defaultTenant = [guid]::NewGuid().ToString()
    $first = Install-S8Release -SourceRoot $source -Root $root -CacheDirectory $assets -TenantId $defaultTenant
    $initial = Get-Content -LiteralPath $connection -Raw | ConvertFrom-Json -AsHashtable
    Assert ($initial.Count -eq 1 -and $initial.TenantId -eq $defaultTenant) 'Tenant-only setup should save only the tenant ID.'
    $again = Install-S8Release -SourceRoot $source -Root $root -CacheDirectory $assets
    Assert ($first -eq $again) 'Identical source should reuse its verified release.'
    $active = Join-Path $root 'active.txt'
    Assert ((Get-Content $active -Raw).Trim() -eq (Split-Path $first -Leaf)) 'Active release pointer is invalid.'
    $original = (Get-FileHash (Join-Path $first 'PowerShell/pwsh.exe')).Hash
    '# source change' | Add-Content (Join-Path $toolsDir 'packages/m365/m365.ps1')
    $saved = [IO.File]::ReadAllBytes($runtime)
    Remove-Item $runtime
    Make-Zip $runtime 'pwsh.exe' 'wrong but valid archive'
    Expect-Failure {Install-S8Release $source $root $assets} 'SHA256'
    Assert ((Get-Content $active -Raw).Trim() -eq (Split-Path $first -Leaf)) 'Bad hash replaced the active release.'
    Assert ((Get-FileHash (Join-Path $first 'PowerShell/pwsh.exe')).Hash -eq $original) 'Failed install altered prior executable.'
    Remove-Item $runtime
    Expect-Failure {Install-S8Release $source $root $assets} 'missing'
    Make-Zip $runtime '../escaped' 'outside'
    $lock.powerShell.sha256 = (Get-FileHash $runtime).Hash
    $lock | ConvertTo-Json -Depth 5 | Set-Content $lockPath
    Expect-Failure {Install-S8Release $source $root $assets} 'archive entry'
    Assert (-not (Get-ChildItem $work -Recurse -Filter escaped)) 'Zip wrote outside extraction directory.'
    [IO.File]::WriteAllBytes($runtime,$saved)
    $lock.powerShell.sha256 = (Get-FileHash $runtime).Hash
    $lock | ConvertTo-Json -Depth 5 | Set-Content $lockPath
    $tenantA = [guid]::NewGuid().ToString()
    $tenantB = [guid]::NewGuid().ToString()
    $publicClient = [guid]::NewGuid().ToString()
    & $ps -NoProfile -File (Join-Path $first 's8-user.ps1') configure -TenantId $tenantA -ClientId $publicClient
    Assert ($LASTEXITCODE -eq 0) 'Could not seed fixture connection A.'
    $oldBytes = [IO.File]::ReadAllText($connection)
    $failureResults = & {
        function Set-S8ActiveFile($Candidate,$Destination) { throw 'Injected activation failure.' }
        Expect-Failure { Install-S8Release $source $root $assets -TenantId $tenantB } 'Injected activation failure'
        $previousSurvived = [IO.File]::ReadAllText($connection) -ceq $oldBytes
        $oldActive = [IO.File]::ReadAllText($active) -eq (Split-Path $first -Leaf)
        $previousLocal = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = Join-Path $work 'first-time-user'
            $freshRoot = Join-Path $env:LOCALAPPDATA 'System8/Standalone'
            Expect-Failure { Install-S8Release $source $freshRoot $assets -TenantId $tenantB -ClientId $publicClient } 'Injected activation failure'
            $untouched = -not [IO.File]::Exists((Join-Path $env:LOCALAPPDATA 'System8/connection.json'))
            $noActive = -not [IO.File]::Exists((Join-Path $freshRoot 'active.txt'))
        } finally { $env:LOCALAPPDATA = $previousLocal }
        [pscustomobject]@{ OldConnection=$previousSurvived; OldRelease=$oldActive; FreshConnectionAbsent=$untouched; FreshReleaseAbsent=$noActive }
    }
    Assert ($failureResults.OldConnection -and $failureResults.OldRelease -and $failureResults.FreshConnectionAbsent -and $failureResults.FreshReleaseAbsent) ("Failed activation changed shared state: " + ($failureResults | ConvertTo-Json -Compress))

    $otherTenant = [guid]::NewGuid().ToString()
    $activate = (Get-Command Set-S8ActiveFile).ScriptBlock
    & {
        function Set-S8ActiveFile($Candidate,$Destination) {
            & $activate $Candidate $Destination
            if ($Destination -eq $active) {
                @{TenantId=$otherTenant;ClientId=$publicClient} | ConvertTo-Json | Set-Content -LiteralPath $connection
            }
        }
        Expect-Failure { Install-S8Release $source $root $assets -TenantId $tenantB } 'connection changed'
    }
    Assert ([IO.File]::ReadAllText($active) -eq (Split-Path $first -Leaf)) 'A concurrent configuration update left the candidate active.'
    Assert ((Get-Content $connection -Raw | ConvertFrom-Json).TenantId -eq $otherTenant) 'Failed setup overwrote a concurrent configuration update.'

    Write-Output 'PASS failed update preserves release and connection A; failed first install leaves no connection; concurrent config survives activation rollback.'
    $second = Install-S8Release $source $root $assets -TenantId $tenantB -ClientId $publicClient
    Assert ((Get-Content $connection -Raw | ConvertFrom-Json).TenantId -eq $tenantB) 'Successful update did not save tenant B.'
    Assert ($first -ne $second -and (Test-Path $first)) 'Successful update should activate a separate release.'
    Assert ((Get-Content $active -Raw).Trim() -eq (Split-Path $second -Leaf)) 'New release was not selected.'

    $runner = Join-Path $second 's8-user.ps1'
    $example = Join-Path $work 'example with spaces.ps1'
    @'
param([string]$Label,[switch]$Show)
Import-Module S8.M365 -RequiredVersion 1.1.1 -ErrorAction Stop
[pscustomobject]@{ Label=$Label; Show=[bool]$Show; Version=(Get-FixtureVersion); Root=$env:S8_TOOLCHAIN_ROOT; ModulePath=$env:PSModulePath } | ConvertTo-Json -Compress
'@ | Set-Content $example
    $label = 'quoted "value" & x | y (z)'
    $data = & $ps -NoProfile -File $runner run $example -Label $label -Show | ConvertFrom-Json
    Assert ($LASTEXITCODE -eq 0 -and $data.Label -ceq $label -and $data.Show -and $data.Version -eq '1.1.1' -and $data.Root -eq $second) 'Runner lost named arguments, switch, or isolated module.'
    $expectedPath = (Join-Path $second 'Modules') + [IO.Path]::PathSeparator + (Join-Path $PSHOME 'Modules')
    Assert ($data.ModulePath -ceq $expectedPath) 'Example process reintroduced ambient PowerShell module directories.'
    & $ps -NoProfile -File $runner install m365
    Assert ($LASTEXITCODE -eq 0) 'Package selection failed.'
    $out = & $ps -NoProfile -File $runner run m365
    Assert ($LASTEXITCODE -eq 0 -and $out -eq 'package help') 'Installed package entry failed.'
    $tenant = [guid]::NewGuid().ToString()
    $client = [guid]::NewGuid().ToString()
    & $ps -NoProfile -File $runner configure -ClientId $client -TenantId $tenant
    Assert ($LASTEXITCODE -eq 0) 'Explicit configure failed.'
    $stored = Get-Content (Join-Path $env:LOCALAPPDATA 'System8/connection.json') -Raw | ConvertFrom-Json
    Assert ($stored.ClientId -eq $client -and $stored.TenantId -eq $tenant) 'Configure forwarded incorrect IDs.'
    $null = & $ps -NoProfile -File $runner configure -TenantId ($tenant.Replace('-','')) -ClientId $client 2>&1
    Assert ($LASTEXITCODE -ne 0) 'Manager weakened the module GUID validation by coercing a malformed input.'
    'exit 17' | Set-Content $example
    & $ps -NoProfile -File $runner run $example
    Assert ($LASTEXITCODE -eq 17) 'Script exit status was lost.'
    $out = & $ps -NoProfile -File $runner doctor
    Assert ($LASTEXITCODE -eq 0 -and ($out -join ' ') -match '1.1.1') 'Doctor failed to report installed module.'
    Assert (($out -join ' ') -match $tenant -and ($out -join ' ') -match $client) 'Doctor should report the configured tenant and client.'
    $customDoctor = $out -join ' '
    & $ps -NoProfile -NonInteractive -File $runner configure -TenantId $tenant
    Assert ($LASTEXITCODE -eq 0) 'Tenant-only CLI configuration failed.'
    $stored = Get-Content -LiteralPath $connection -Raw | ConvertFrom-Json -AsHashtable
    Assert ($stored.Count -eq 1 -and $stored.TenantId -eq $tenant) 'Switching to SDK default should remove the saved custom client ID.'
    Assert ($customDoctor -match 'custom') 'Doctor should identify the selected custom application.'
    $out = & $ps -NoProfile -File $runner doctor
    Assert ($LASTEXITCODE -eq 0 -and ($out -join ' ') -match 'SDK default' -and ($out -join ' ') -notmatch $client) 'Doctor should report SDK default without a custom client ID.'
    $null = & $ps -NoProfile -NonInteractive -File $runner configure -ClientId $client 2>&1
    Assert ($LASTEXITCODE -ne 0) 'Client-only CLI configuration should fail.'
    $unchanged = Get-Content -LiteralPath $connection -Raw | ConvertFrom-Json -AsHashtable
    Assert ($unchanged.Count -eq 1 -and $unchanged.TenantId -eq $tenant) 'Rejected CLI configuration altered the saved tenant.'
    Write-Output 'PASS tenant-only setup, custom app compatibility, custom-to-default configuration, doctor modes and rejection of client-only configuration.'
    Remove-Item (Join-Path $second 'invoke-user.ps1')
    $null = & $ps -NoProfile -File $runner doctor 2>&1
    Assert ($LASTEXITCODE -ne 0) 'Doctor accepted a release without its execution wrapper.'
    if ($windows) {
        Install-S8Launcher $root $work
        $launcher = Join-Path $root 'bin/s8.exe'
        $capture = Join-Path $work 'Capture.cs'
        @'
using System;
class Capture {
    static int Main(string[] args) {
        foreach (var arg in args) Console.WriteLine(Convert.ToBase64String(System.Text.Encoding.UTF8.GetBytes(arg)));
        return 23;
    }
}
'@ | Set-Content -LiteralPath $capture
        $candidate = Join-Path $second 'PowerShell/pwsh.exe'
        $compiler = Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
        & $compiler /nologo "/out:$candidate" $capture
        Assert ($LASTEXITCODE -eq 0) 'Could not build Windows argument capture fixture.'
        $result = & $launcher run $example -Label $label
        Assert ($LASTEXITCODE -eq 23) 'Native launcher lost exit code.'
        $last = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($result[-1]))
        Assert ($last -ceq $label) 'Native PowerShell argument roundtrip failed.'
        $probe = Join-Path $work 'cmd probe.cmd'
        '@echo off', '"%~dp0user\System8\Standalone\bin\s8.exe" run "example with spaces.ps1" -Label "two & three"' | Set-Content $probe -Encoding ascii
        $result = & $env:ComSpec /d /c ('"' + $probe + '"')
        Assert ($LASTEXITCODE -eq 23) 'cmd.exe launch did not return recorder status.'
        $last = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($result[-1]))
        Assert ($last -ceq 'two & three') 'Quoted cmd.exe argument did not survive.'
        Write-Output 'PASS native Windows launcher from PowerShell and cmd.exe.'
    } else { Write-Output 'SKIP native Windows launcher and cmd.exe on this host.' }
    Write-Output 'PASS release reuse, bad and missing payload preservation, zip containment, active release switch, isolated script arguments, package selection and exit status, doctor.'
} finally {
    $env:LOCALAPPDATA = $oldLocal
    if (Test-Path $work) { Remove-Item -LiteralPath $work -Recurse -Force }
}
