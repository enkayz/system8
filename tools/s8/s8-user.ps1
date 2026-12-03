# Invoked under the installed PowerShell by s8.exe.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$env:S8_TOOLCHAIN_ROOT = $PSScriptRoot
$env:PSModulePath = (Join-Path $PSScriptRoot 'Modules') + [IO.Path]::PathSeparator + (Join-Path $PSHOME 'Modules')
$env:POWERSHELL_TELEMETRY_OPTOUT = '1'
$env:POWERSHELL_UPDATECHECK = 'Off'
$standalone = Join-Path $env:LOCALAPPDATA 'System8/Standalone'
$selected = Join-Path $standalone 'installed'
$packages = Join-Path $PSScriptRoot 'packages'
$pwsh = (Get-Process -Id $PID).Path

function Get-PackageEntry([string]$Name) {
    if ($Name -cnotmatch '^m365(?:-[a-z0-9]+)*$') { throw 'Invalid M365 package name.' }
    $entry = Join-Path (Join-Path $packages $Name) (($Name -replace '^m365-', '') + '.ps1')
    if (-not [IO.File]::Exists($entry)) { throw "Unknown bundled package: $Name" }
    $entry
}
if (-not $args.Count) { throw 'Usage: s8 install <package> | configure -TenantId <GUID> [-ClientId <GUID>] | doctor | run <script.ps1 or installed package> [arguments]' }
switch ($args[0]) {
    'install' {
        if ($args.Count -ne 2) { throw 'Usage: s8 install <package>' }
        $name = [string]$args[1]
        $null = Get-PackageEntry $name
        [void][IO.Directory]::CreateDirectory($selected)
        [IO.File]::Open((Join-Path $selected $name), 'OpenOrCreate', 'Write', 'Read').Dispose()
        Write-Output "Installed $name for this user. Run s8 run $name help."
    }
    'configure' {
        if ($args.Count -notin 3,5) { throw 'Usage: s8 configure -TenantId <GUID> [-ClientId <GUID>]' }
        $ids = @{}
        for ($i = 1; $i -lt $args.Count; $i += 2) {
            $name = [string]$args[$i]
            if ($name -notin '-TenantId','-ClientId' -or $ids.ContainsKey($name.Substring(1))) {
                throw 'Specify -TenantId and optionally one -ClientId.'
            }
            $ids[$name.Substring(1)] = $args[$i+1]
        }
        if (-not $ids.ContainsKey('TenantId')) { throw 'A tenant ID is required. Use s8 configure -TenantId <GUID>.' }
        if ([string]::IsNullOrWhiteSpace($ids['ClientId'])) { $ids.Remove('ClientId') }
        Import-Module S8.M365 -RequiredVersion 1.1.1
        Set-S8Configuration @ids | Out-Null
        Write-Output 'Saved the Microsoft 365 connection for this user.'
    }
    'doctor' {
        if ($args.Count -ne 1) { throw 'Usage: s8 doctor' }
        $lock = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'toolchain.lock.json') -Raw | ConvertFrom-Json
        if ($PSVersionTable.PSVersion.ToString() -ne $lock.powerShell.version) { throw 'Unexpected isolated PowerShell version.' }
        foreach ($module in $lock.modules) {
            $manifest = Join-Path $PSScriptRoot ("Modules/{0}/{1}/{0}.psd1" -f $module.name,$module.version)
            if (-not [IO.File]::Exists($manifest)) { throw "Missing module: $($module.name)" }
        }
        if (-not [IO.File]::Exists((Join-Path $PSScriptRoot 'invoke-user.ps1'))) { throw 'Missing script execution wrapper.' }
        $catalog = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'stable.json') -Raw | ConvertFrom-Json
        foreach ($name in @($catalog.packages.name | Where-Object { $_ -cmatch '^m365(?:-[a-z0-9]+)*$' })) {
            $entry = Get-PackageEntry $name
            foreach ($file in 'S8.M365.psm1','S8.M365.psd1') {
                if (-not [IO.File]::Exists((Join-Path (Split-Path $entry) $file))) { throw "Missing $file for $name." }
            }
        }
        $s8 = Import-Module S8.M365 -RequiredVersion 1.1.1 -PassThru
        $config = Join-Path $env:LOCALAPPDATA 'System8/connection.json'
        $tenant = $null
        $client = $null
        $application = $null
        $status = 'Unconfigured'
        if ([IO.File]::Exists($config)) {
            try {
                $saved = Get-S8Configuration -Path $config
                $tenant = $saved.TenantId
                $client = $saved.ClientId
                $application = if ($client) { 'Custom application' } else { 'Microsoft Graph PowerShell SDK default' }
                $status = 'Configured'
            } catch { $status = 'Invalid configuration. Run s8 configure.' }
        }
        [pscustomobject]@{
            PowerShell = $PSVersionTable.PSVersion.ToString()
            GraphModules = ($lock.modules | ForEach-Object { "$($_.name) $($_.version)" }) -join ', '
            SharedModule = $s8.Version.ToString()
            Toolchain = $PSScriptRoot
            Connection = $status
            Application = $application
            TenantId = $tenant
            ClientId = $client
        }
    }
    'run' {
        if ($args.Count -lt 2) { throw 'Usage: s8 run <script.ps1 or installed package> [arguments]' }
        $target = [string]$args[1]
        if ([IO.Path]::GetExtension($target) -eq '.ps1') {
            $script = (Get-Item -LiteralPath $target -ErrorAction Stop).FullName
            if (-not [IO.File]::Exists($script)) { throw 'A local PowerShell script is required.' }
        } else {
            $script = Get-PackageEntry $target
            if (-not [IO.File]::Exists((Join-Path $selected $target))) { throw "First run s8 install $target." }
        }
        $forward = @($args | Select-Object -Skip 2)
        $PSNativeCommandArgumentPassing = 'Standard'
        $env:S8_TARGET_SCRIPT = $script
        & $pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'invoke-user.ps1') @forward
        exit $LASTEXITCODE
    }
    default { throw "Unknown command: $($args[0])" }
}
