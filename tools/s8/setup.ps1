# Windows PowerShell 5.1-compatible entry point from the verified source archive.
[CmdletBinding()]
param(
    [string]$TenantId,
    [string]$ClientId,
    [switch]$SkipConfigure,
    [string]$SourceRoot = (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent),
    [string]$CacheDirectory
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

function Expand-S8Payload($Asset, $Name, $Destination, $TempDir, $CacheDirectory) {
    $file = Join-Path $TempDir $Name
    if ([string]$Asset.sha256 -notmatch '^[a-f0-9]{64}$') { throw "Missing SHA256 pin for $Name." }
    if ($CacheDirectory) {
        $cached = Join-Path $CacheDirectory $Name
        if (-not [IO.File]::Exists($cached)) { throw "Missing cached payload: $Name" }
        [IO.File]::Copy($cached,$file)
    } else {
        if (([uri]$Asset.url).Scheme -ne 'https') { throw "HTTPS payload URL required for $Name." }
        Invoke-WebRequest -UseBasicParsing -Uri $Asset.url -OutFile $file
    }
    $actual = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
    if ($actual -ne $Asset.sha256) { throw "SHA256 mismatch for $Name." }
    $archive = [IO.Compression.ZipFile]::OpenRead($file)
    try {
        foreach ($entry in $archive.Entries) {
            $path = $entry.FullName.Replace('\','/')
            foreach ($part in $path.TrimEnd('/').Split('/')) {
                if (-not $part -or $part -eq '.' -or $part -eq '..' -or $part -match '[:<>|"?*\x00-\x1F]|[. ]$|^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)') {
                    throw "Unsafe archive entry in $Name."
                }
            }
        }
    } finally { $archive.Dispose() }
    [IO.Compression.ZipFile]::ExtractToDirectory($file, $Destination)
    [IO.File]::Delete($file)
}

function Get-S8Fingerprint($ToolsDir) {
    $files = @('setup.ps1','s8-user.ps1','invoke-user.ps1','dashboard/toolchain.lock.json','manifests/stable.json')
    $packageRoot = Join-Path $ToolsDir 'packages'
    $files += @(Get-ChildItem -LiteralPath $packageRoot -Recurse -File | ForEach-Object {
        $_.FullName.Substring($ToolsDir.Length + 1).Replace('\','/')
    } | Sort-Object)
    $lines = foreach ($relative in $files) {
        $hash = (Get-FileHash -LiteralPath (Join-Path $ToolsDir $relative) -Algorithm SHA256).Hash
        "$hash $relative"
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes(($lines -join [char]10)))).Replace('-','') }
    finally { $sha.Dispose() }
}

function Test-S8Candidate($Release) {
    $pwsh = Join-Path $Release 'PowerShell/pwsh.exe'
    & $pwsh -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $Release 's8-user.ps1') doctor | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'Isolated runtime validation failed; the active release was preserved.' }
}

function Install-S8Launcher($Root, $TempDir) {
    # Reuse argv directly from Windows' command line. This introduces no cmd.exe or PowerShell expression evaluation.
    $source = @'
using System;
using System.Diagnostics;
using System.IO;
using System.Text.RegularExpressions;
class S8 {
    static int Main() {
        try {
            var root = Directory.GetParent(AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\')).FullName;
            var id = File.ReadAllText(Path.Combine(root, "active.txt")).Trim();
            if (!Regex.IsMatch(id, @"^\d+\.\d+\.\d+-[a-f0-9]{16}$")) throw new IOException("Invalid release selection.");
            var release = Path.Combine(root, "r", id);
            var line = Environment.CommandLine;
            int i = 0;
            bool quoted = false;
            while (i < line.Length) {
                char c = line[i++];
                if (c == '"') quoted = !quoted;
                if (!quoted && (c == ' ' || c == '\t')) break;
            }
            var start = new ProcessStartInfo();
            start.FileName = Path.Combine(release, "PowerShell", "pwsh.exe");
            start.Arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -File \"" + Path.Combine(release, "s8-user.ps1") + "\" " + line.Substring(i);
            start.UseShellExecute = false;
            start.EnvironmentVariables["POWERSHELL_TELEMETRY_OPTOUT"] = "1";
            start.EnvironmentVariables["POWERSHELL_UPDATECHECK"] = "Off";
            using (var proc = Process.Start(start)) { proc.WaitForExit(); return proc.ExitCode; }
        } catch (Exception ex) { Console.Error.WriteLine("s8: " + ex.Message); return 1; }
    }
}
'@
    $bin = Join-Path $Root 'bin'
    [void][IO.Directory]::CreateDirectory($bin)
    $launcher = Join-Path $bin 's8.exe'
    $sourcePath = Join-Path $TempDir 'S8.cs'
    [IO.File]::WriteAllText($sourcePath, $source)
    $signature = (Get-FileHash -LiteralPath $sourcePath).Hash
    $stamp = Join-Path $bin 'launcher.sha256'
    if (-not ([IO.File]::Exists($launcher) -and [IO.File]::Exists($stamp) -and [IO.File]::ReadAllText($stamp) -eq $signature)) {
        $compiler = Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
        if (-not [IO.File]::Exists($compiler)) { throw 'The Windows .NET Framework 4.x x64 compiler is required to build the per-user command.' }
        $candidate = Join-Path $TempDir 's8.exe'
        & $compiler /nologo /target:exe "/out:$candidate" $sourcePath | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'Could not build the per-user command.' }
        Set-S8ActiveFile $candidate $launcher
        [IO.File]::WriteAllText($stamp, $signature)
    }
}

function Add-S8UserPath($bin) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
    try {
        $path = [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        if (@($path -split ';') -notcontains $bin) {
            $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString
            if ($key.GetValueNames() -contains 'Path') { $kind = $key.GetValueKind('Path') }
            $key.SetValue('Path', ($bin + ';' + $path).TrimEnd(';'), $kind)
        }
    } finally { $key.Dispose() }
    if (@($env:Path -split ';') -notcontains $bin) { $env:Path = "$bin;$env:Path" }
}

function Set-S8ActiveFile($Candidate, $Destination) {
    if ([IO.File]::Exists($Destination)) {
        $backup = $Candidate + '.previous'
        [IO.File]::Replace($Candidate,$Destination,$backup)
        # The caller removes the backup with its temporary directory after activation.
    } else { [IO.File]::Move($Candidate,$Destination) }
}

function Get-S8ConnectionHash($Path) {
    if ([IO.File]::Exists($Path)) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }
}

function Install-S8Release {
    param([string]$SourceRoot, [string]$Root, [string]$CacheDirectory,
          [switch]$InstallLauncher, [string]$TenantId, [string]$ClientId)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $toolsDir = (Get-Item -LiteralPath (Join-Path $SourceRoot 'tools/s8')).FullName
    $lockPath = Join-Path $toolsDir 'dashboard/toolchain.lock.json'
    $lock = Get-Content -LiteralPath $lockPath -Raw | ConvertFrom-Json
    if ($lock.schemaVersion -ne 1 -or $lock.powerShell.version -notmatch '^\d+\.\d+\.\d+$') { throw 'Unrecognized toolchain lock.' }
    $fingerprint = Get-S8Fingerprint $toolsDir
    $releases = Join-Path $Root 'r'
    [void][IO.Directory]::CreateDirectory($releases)
    $exclusive = [IO.File]::Open((Join-Path $Root 'setup.lock'), 'OpenOrCreate','Write','None')
    $temp = Join-Path $Root ('.setup-' + [guid]::NewGuid().ToString('N'))
    $active = Join-Path $Root 'active.txt'
    $newRelease = $null
    try {
        [void][IO.Directory]::CreateDirectory($temp)
        $connection = Join-Path (Split-Path $Root -Parent) 'connection.json'
        $stagedConnection = $null
        if ($TenantId -or $ClientId) {
            $originalHash = Get-S8ConnectionHash $connection
            $stagedConnection = Join-Path $temp 'connection.json'
        }
        $release = $null
        if ([IO.File]::Exists($active)) {
            $oldId = [IO.File]::ReadAllText($active).Trim()
            if ($oldId -match '^\d+\.\d+\.\d+-[a-f0-9]{16}$') {
                $old = Join-Path $releases $oldId
                $stamp = Join-Path $old 'source.sha256'
                if ([IO.File]::Exists($stamp) -and [IO.File]::ReadAllText($stamp) -eq $fingerprint) {
                    try { Test-S8Candidate $old; $release = $old }
                    catch { Write-Warning 'The current release failed its health check; staging a replacement.' }
                }
            }
        }
        if (-not $release) {
            $id = $lock.powerShell.version + '-' + [guid]::NewGuid().ToString('N').Substring(0,16)
            $release = Join-Path $releases $id
            [void][IO.Directory]::CreateDirectory($release)
            $newRelease = $release
            $runtime = Join-Path $release 'PowerShell'
            Expand-S8Payload $lock.powerShell 'powershell.zip' $runtime $temp $CacheDirectory
            if (-not [IO.File]::Exists((Join-Path $runtime 'pwsh.exe'))) { throw 'PowerShell archive is missing pwsh.exe.' }
            foreach ($module in $lock.modules) {
                if ($module.name -notmatch '^Microsoft\.Graph\.[A-Za-z.]+$' -or $module.version -notmatch '^\d+\.\d+\.\d+$') { throw 'Invalid module in toolchain lock.' }
                $moduleDir = Join-Path $release ("Modules/{0}/{1}" -f $module.name,$module.version)
                Expand-S8Payload $module ($module.name + '.nupkg') $moduleDir $temp $CacheDirectory
                if (-not [IO.File]::Exists((Join-Path $moduleDir ($module.name + '.psd1')))) { throw "Module manifest missing: $($module.name)" }
            }
            $public = Join-Path $release 'Modules/S8.M365/1.1.1'
            [void][IO.Directory]::CreateDirectory($public)
            $shared = Join-Path $toolsDir 'packages/_shared'
            foreach ($file in 'S8.M365.psm1','S8.M365.psd1') { Copy-Item -LiteralPath (Join-Path $shared $file) -Destination $public }
            $packages = Join-Path $release 'packages'
            [void][IO.Directory]::CreateDirectory($packages)
            $catalog = Get-Content -LiteralPath (Join-Path $toolsDir 'manifests/stable.json') -Raw | ConvertFrom-Json
            $names = @($catalog.packages.name | Where-Object { $_ -cmatch '^m365(?:-[a-z0-9]+)*$' })
            if ($names -notcontains 'm365') { throw 'Bundled catalogue is missing m365.' }
            foreach ($name in $names) {
                $dest = Join-Path $packages $name
                Copy-Item -LiteralPath (Join-Path $toolsDir "packages/$name") -Destination $dest -Recurse
                $entry = ($name -replace '^m365-', '') + '.ps1'
                if (-not [IO.File]::Exists((Join-Path $dest $entry))) { throw "Missing package entry: $name" }
                Copy-Item -LiteralPath (Join-Path $public 'S8.M365.psm1'),(Join-Path $public 'S8.M365.psd1') -Destination $dest
            }
            Copy-Item -LiteralPath (Join-Path $toolsDir 's8-user.ps1'),(Join-Path $toolsDir 'invoke-user.ps1'),(Join-Path $toolsDir 'manifests/stable.json'),$lockPath -Destination $release
            Test-S8Candidate $release
            [IO.File]::WriteAllText((Join-Path $release 'source.sha256'), $fingerprint)
        }
        if ($stagedConnection) {
            # The shared module supports the 5.1 bootstrap. Validate and write to
            # staging before either the active release or shared connection moves.
            $manifest = Join-Path $release 'Modules/S8.M365/1.1.1/S8.M365.psd1'
            $module = Import-Module -Name $manifest -PassThru -Scope Local
            $connectionArgs = @{TenantId = $TenantId; Path = $stagedConnection}
            if (-not [string]::IsNullOrWhiteSpace($ClientId)) { $connectionArgs.ClientId = $ClientId }
            & $module { param($settings) Set-S8Configuration @settings } $connectionArgs | Out-Null
        }
        if ($InstallLauncher) {
            Install-S8Launcher $Root $temp
            Add-S8UserPath (Join-Path $Root 'bin')
        }
        $selected = Join-Path $Root 'installed'
        [void][IO.Directory]::CreateDirectory($selected)
        [IO.File]::Open((Join-Path $selected 'm365'),'OpenOrCreate','Write','Read').Dispose()
        $switched = $false
        if ($newRelease) {
            $next = Join-Path $temp 'active.txt'
            [IO.File]::WriteAllText($next,$id)
            Set-S8ActiveFile $next $active
            $newRelease = $null
            $switched = $true
        }
        if ($stagedConnection) {
            try {
                if ((Get-S8ConnectionHash $connection) -ne $originalHash) {
                    throw 'The connection changed during setup. Retry with the intended IDs.'
                }
                if ($null -eq $originalHash) {
                    [IO.File]::Move($stagedConnection,$connection)
                } else {
                    [IO.File]::Replace($stagedConnection,$connection,[NullString]::Value)
                }
            } catch {
                # Setup owns the release lock. Undo only its own selection;
                # independent configuration writes remain exactly as they are.
                if ($switched) {
                    $previous = $next + '.previous'
                    if ([IO.File]::Exists($previous)) {
                        [IO.File]::Replace($previous,$active,[NullString]::Value)
                    } else {
                        [IO.File]::Delete($active)
                    }
                    $newRelease = $release
                }
                throw
            }
        }
        $release
    } finally {
        if ($newRelease -and [IO.Directory]::Exists($newRelease)) { Remove-Item -LiteralPath $newRelease -Recurse -Force -ErrorAction SilentlyContinue }
        if ([IO.Directory]::Exists($temp)) { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }
        $exclusive.Dispose()
    }
}

function Get-S8SetupConnection {
    param([string]$TenantId, [string]$ClientId, [switch]$SkipConfigure)
    if ($SkipConfigure) { return @{} }
    if ([string]::IsNullOrWhiteSpace($TenantId)) { $TenantId = Read-Host 'Tenant (directory) ID' }
    $settings = @{TenantId = $TenantId}
    if (-not [string]::IsNullOrWhiteSpace($ClientId)) { $settings.ClientId = $ClientId }
    foreach ($name in $settings.Keys) {
        $guid = [guid]::Empty
        if (-not [guid]::TryParseExact($settings[$name],'D',[ref]$guid) -or $guid -eq [guid]::Empty) {
            throw "$name must be a non-empty GUID in standard hyphenated form."
        }
    }
    $settings
}

if ($MyInvocation.InvocationName -ne '.') {
    $arch = $env:PROCESSOR_ARCHITEW6432
    if (-not $arch) { $arch = $env:PROCESSOR_ARCHITECTURE }
    if ([Environment]::OSVersion.Platform -ne 'Win32NT' -or $arch -ne 'AMD64') { throw 'Standalone setup requires x64 Windows.' }
    if ($PSVersionTable.PSVersion -lt [version]'5.1') { throw 'Windows PowerShell 5.1 or later is required.' }
    if ($PSVersionTable.PSVersion.Major -eq 5) { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 }
    $settings = Get-S8SetupConnection -TenantId $TenantId -ClientId $ClientId -SkipConfigure:$SkipConfigure
    $root = Join-Path $env:LOCALAPPDATA 'System8/Standalone'
    $release = Install-S8Release -SourceRoot $SourceRoot -Root $root -CacheDirectory $CacheDirectory -InstallLauncher @settings
    Write-Host "Installed per-user S8 in $release. Run s8 doctor in this shell."
}
