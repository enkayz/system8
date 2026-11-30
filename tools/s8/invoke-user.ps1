# A new pwsh process adds ambient module directories at startup. Set the
# isolated path here, before PowerShell evaluates the target's #Requires.
$ErrorActionPreference = 'Stop'
$env:S8_TOOLCHAIN_ROOT = $PSScriptRoot
$env:PSModulePath = (Join-Path $PSScriptRoot 'Modules') + [IO.Path]::PathSeparator + (Join-Path $PSHOME 'Modules')
$script = $env:S8_TARGET_SCRIPT
Remove-Item Env:S8_TARGET_SCRIPT
# Native -File binds option names to the automatic $args array. Forward it
# directly to preserve PowerShell's named-parameter metadata.
& $script @args
$succeeded = $?
if ($LASTEXITCODE) { exit $LASTEXITCODE }
if (-not $succeeded) { exit 1 }
