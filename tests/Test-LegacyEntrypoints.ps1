$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$repo=Split-Path $PSScriptRoot
$work=Join-Path ([IO.Path]::GetTempPath()) ('s8-legacy-'+[guid]::NewGuid())
$oldLocal=$env:LOCALAPPDATA;$beforeUserPath=[Environment]::GetEnvironmentVariable('Path','User');$oldTemp=$env:TEMP;$oldXdg=$env:XDG_CONFIG_HOME;$oldToolchain=$env:S8_TOOLCHAIN_ROOT;$oldModules=$env:PSModulePath
$tenant='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';$client='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
$originalConfig = if($oldLocal){Join-Path $oldLocal 'System8/connection.json'}else{$null}
$originalConfigHash = if($originalConfig -and (Test-Path -LiteralPath $originalConfig)){(Get-FileHash -LiteralPath $originalConfig).Hash}else{$null}
function Assert($value,$message){if(-not$value){throw $message}}
try{
 $env:LOCALAPPDATA=Join-Path $work 'fixture-user';$env:XDG_CONFIG_HOME=Join-Path $work 'config';$env:S8_TOOLCHAIN_ROOT=Join-Path $work 'runtime'
 $modules=Join-Path $env:S8_TOOLCHAIN_ROOT 'Modules'
 foreach($name in 'Microsoft.Graph.Authentication','Microsoft.Graph.Users','Microsoft.Graph.Groups','Microsoft.Graph.Identity.DirectoryManagement','Microsoft.Graph.Sites'){
  $dir=Join-Path $modules "$name/2.38.1";New-Item -ItemType Directory -Path $dir -Force|Out-Null
  "@{RootModule='$name.psm1';ModuleVersion='2.38.1';FunctionsToExport='*'}"|Set-Content (Join-Path $dir "$name.psd1")
  ''|Set-Content (Join-Path $dir "$name.psm1")
 }
 $auth=Join-Path $modules 'Microsoft.Graph.Authentication/2.38.1/Microsoft.Graph.Authentication.psm1'
 @'
function Get-MgContext {$global:LegacyContext}
function Connect-MgGraph {param($Scopes,$TenantId,$ClientId,$ContextScope,$Environment,[switch]$NoWelcome,[switch]$UseDeviceCode) $global:RequestedLegacyScopes=$Scopes; $global:LegacyContext=[pscustomobject]@{TenantId=$TenantId;ClientId=$ClientId;ContextScope=$ContextScope;Environment=$Environment;AuthType='Delegated';Scopes=$Scopes}}
function Disconnect-MgGraph {$global:LegacyContext=$null}
function Get-MgSubscribedSku {param([switch]$All) $global:LegacySkus}
function Get-MgUser {param([switch]$All,$Property) $global:LegacyUsers}
function Invoke-MgGraphRequest {param($Method,$Uri,$OutputType)
 $global:LegacyCalls.Add([string]$Uri)
 if($Uri -like '*subscribedSkus*'){
  if($global:LegacyMode -eq 'switch'){$global:LegacyContext.TenantId='cccccccc-cccc-cccc-cccc-cccccccccccc';return [pscustomobject]@{value=@($global:LegacySkus);'@odata.nextLink'='https://graph.microsoft.com/v1.0/subscribedSkus?$skiptoken=next'}}
  if($global:LegacyMode -eq 'foreign'){return [pscustomobject]@{value=@($global:LegacySkus);'@odata.nextLink'='https://outside.invalid/page'}}
  if($global:LegacyMode -eq 'pages' -and $Uri -notlike '*skiptoken*'){return [pscustomobject]@{value=@($global:LegacySkus);'@odata.nextLink'='https://graph.microsoft.com/v1.0/subscribedSkus?$skiptoken=next'}}
  if($Uri -like '*skiptoken*'){return [pscustomobject]@{value=@()}}
  return [pscustomobject]@{value=@($global:LegacySkus)}
 }
 if($Uri -like '*servicePrincipals*'){
  if($Uri -like '*skiptoken*'){return [pscustomobject]@{value=@()}}
  if($global:LegacyMode -eq 'switch'){$global:LegacyContext.TenantId='cccccccc-cccc-cccc-cccc-cccccccccccc'}
  if($global:LegacyMode -eq 'foreign'){return [pscustomobject]@{value=@();'@odata.nextLink'='https://outside.invalid/page'}}
  return [pscustomobject]@{value=@();'@odata.nextLink'='https://graph.microsoft.com/v1.0/servicePrincipals?$skiptoken=next'}
 }
 if($Uri -like '*oauth2PermissionGrants*'){return [pscustomobject]@{value=@()}}
 if($Uri -like '*organization*'){return [pscustomobject]@{value=@([pscustomobject]@{id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';displayName='Synthetic';createdDateTime='2026-01-01T00:00:00Z';verifiedDomains=@()})}}
 if($Uri -like '*groups*' -or $Uri -like '*directoryRoles*'){return [pscustomobject]@{value=@()}}
 if($Uri -like '*users*'){return [pscustomobject]@{value=@($global:LegacyUsers)}}
 throw 'Unexpected synthetic Graph route'
}
Export-ModuleMember -Function *-Mg*
'@|Set-Content $auth
 $env:PSModulePath=$modules+[IO.Path]::PathSeparator+$oldModules
 Import-Module (Join-Path $repo 'tools/s8/packages/_shared/S8.M365.psd1') -Force
 Set-S8Configuration -TenantId $tenant -ClientId $client|Out-Null
 $entry=Join-Path $repo 'tools/s8/packages/m365/m365.ps1';$out=Join-Path $work 'out'
 function Reset-Case {
  $global:LegacyContext=[pscustomobject]@{TenantId=$tenant;ClientId=$client;ContextScope='Process';Environment='Global';AuthType='Delegated';Scopes=@('LicenseAssignment.Read.All','User.Read.All')}
  $global:LegacyMode='normal';$global:LegacyCalls=[Collections.Generic.List[string]]::new()
 }
 $global:LegacySkus=@([pscustomobject]@{SkuId=$tenant;SkuPartNumber='BUSINESS_PREMIUM';CapabilityStatus='Enabled';ConsumedUnits=1;PrepaidUnits=[pscustomobject]@{Enabled=2;Warning=0;Suspended=0}})
 $global:LegacyUsers=@([pscustomobject]@{Id='one';DisplayName='One';UserPrincipalName='one@example.com';AccountEnabled=$true;UserType='Member';AssignedLicenses=@([pscustomobject]@{SkuId=$tenant})},[pscustomobject]@{Id='two';DisplayName='Two';UserPrincipalName='two@example.com';AccountEnabled=$true;UserType='Member';AssignedLicenses=@()})
 Reset-Case
 & $entry licenses -OutputPath $out
 $unlicensed=Get-Content (Join-Path $out 'unlicensed-enabled-users.json') -Raw|ConvertFrom-Json
 Assert ($unlicensed.UPN -eq 'two@example.com') 'Actual entrypoint lost the unlicensed member'
 Write-Host 'PASS actual licensed and unlicensed entrypoint'
 foreach($user in $global:LegacyUsers){$user|Add-Member -NotePropertyName CreatedDateTime -NotePropertyValue '2026-01-01T00:00:00Z'}
 Reset-Case;$global:LegacyContext=$null;$global:RequestedLegacyScopes=@()
 & $entry inventory -OutputPath $out
 $inventory=@(Get-Content (Join-Path $out 'users.json') -Raw|ConvertFrom-Json)
 Assert ($inventory.Count -eq 2 -and $null -eq $inventory[0].LastSignIn) 'Unknown sign-in activity was not preserved'
 Assert ('AuditLog.Read.All' -in $global:RequestedLegacyScopes) 'Inventory requests signInActivity without its required audit permission'
 Write-Host 'PASS actual inventory audit permission and unknown sign-in evidence'
 $global:LegacySkus=@();$global:LegacyUsers=@();Reset-Case
 & $entry licenses -OutputPath $out
 Assert ((Get-Content (Join-Path $out 'user-licenses.json') -Raw).Trim() -eq '[]') 'Empty entrypoint kept stale user evidence'
 Assert ((Get-Content (Join-Path $out 'license-skus.json') -Raw).Trim() -eq '[]') 'Empty entrypoint kept stale SKU evidence'
 Write-Host 'PASS populated to empty actual export'
 foreach($mode in 'switch','foreign'){
  Reset-Case;$global:LegacyMode=$mode;$failed=$false
  try{& $entry licenses -OutputPath $out}catch{$failed=$true}
  Assert $failed "Actual entrypoint accepted $mode pagination"
  Assert ($global:LegacyCalls.Count -eq 1) 'Unsafe second request reached Graph boundary'
 }
 Reset-Case;$global:LegacyMode='pages'
 & $entry licenses -OutputPath $out
 Assert ($global:LegacyCalls.Count -eq 3) 'Actual entrypoint did not collect both SKU pages and users'
 Write-Host 'PASS actual entrypoint complete/trusted pagination'
 $gov=Join-Path $repo 'tools/s8/packages/m365-governance/governance.ps1'
 foreach($mode in 'switch','foreign','pages'){
  Reset-Case;$global:LegacyMode=$mode
  $global:LegacyContext.Scopes=@('Directory.Read.All','Policy.Read.All','Application.Read.All','AuditLog.Read.All','User.Read.All','Group.Read.All','Sites.Read.All','Team.ReadBasic.All','Reports.Read.All')
  $failed=$false
  try{& $gov apps -OutputPath $out | Out-Null}catch{$failed=$true}
  if($mode -eq 'pages'){
   Assert (-not $failed -and $global:LegacyCalls.Count -eq 3) 'Governance did not collect both trusted pages'
   Assert ((Get-Content (Join-Path $out 'app-consent.json') -Raw).Trim() -eq '[]') 'Governance empty JSON is not explicit'
  }else{Assert ($failed -and $global:LegacyCalls.Count -eq 1) 'Governance allowed an unsafe second request'}
 }
 Write-Host 'PASS actual governance trusted/bound pagination and empty export'
 # Exercise the existing dashboard installer, not a hand-copied layout.
 $fixtureLocal=$env:LOCALAPPDATA;$env:TEMP=$work;$env:LOCALAPPDATA=Join-Path $work 'dashboard-user'
 $bundles=Join-Path $work 'bundles';$zipSource=Join-Path $work 'zip-source'
 $payloadRoot=Join-Path $zipSource 'system8-main/tools/s8/packages'
 New-Item -ItemType Directory -Path $bundles,$payloadRoot -Force|Out-Null
 foreach($name in 'm365','m365-governance','_shared'){Copy-Item -LiteralPath (Join-Path $repo "tools/s8/packages/$name") -Destination $payloadRoot -Recurse}
 $zip=Join-Path $bundles 'system8.zip';[IO.Compression.ZipFile]::CreateFromDirectory($zipSource,$zip)
 $defs=@('m365','m365-governance')|ForEach-Object{[pscustomobject]@{name=$_;version='fixture';sha256=(Get-FileHash $zip).Hash;url='https://fixture.invalid/system8.zip';installScript="system8-main/tools/s8/packages/$_/install.ps1"}}
 ConvertTo-Json -InputObject @{packages=@($defs)} -Depth 5|Set-Content (Join-Path $bundles 'stable.json')
 $runtime=Join-Path $env:LOCALAPPDATA 'System8/Toolchain/PowerShell';New-Item -ItemType Directory -Path $runtime -Force|Out-Null;''|Set-Content (Join-Path $runtime 'pwsh.exe')
 if([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT){
 foreach($name in 'm365','m365-governance'){
  & (Join-Path $repo 'tools/s8/install-user.ps1') install $name -BundleRoot $bundles | Out-Null
  Assert (Test-Path (Join-Path $env:LOCALAPPDATA "System8/Packages/$name/S8.M365.psd1")) 'Dashboard installed package without its public module manifest'
 }
 Write-Host 'PASS real dashboard installer preserves both module files'
 }else{Write-Host 'SKIP dashboard installer HKCU PATH mutation outside a disposable Windows profile'}
 $env:LOCALAPPDATA=$fixtureLocal
 foreach($relative in 'm365/m365.ps1','m365-governance/governance.ps1'){
  $flat=Join-Path $work ($relative.Split('/')[0]+'-flat');New-Item -ItemType Directory -Path $flat -Force|Out-Null
  Copy-Item (Join-Path $repo "tools/s8/packages/$relative") $flat
  Copy-Item (Join-Path $repo 'tools/s8/packages/_shared/S8.M365.psm1'),(Join-Path $repo 'tools/s8/packages/_shared/S8.M365.psd1') $flat
  & (Join-Path $flat ($relative.Split('/')[1])) doctor|Out-Null
 }
 Write-Host 'PASS flat package module loading'
 Write-Host 'LEGACY_ENTRYPOINTS_PASS'
}finally{
 $env:LOCALAPPDATA=$oldLocal;$env:TEMP=$oldTemp;$env:XDG_CONFIG_HOME=$oldXdg;$env:S8_TOOLCHAIN_ROOT=$oldToolchain;$env:PSModulePath=$oldModules
 $afterConfigHash=if($originalConfig -and (Test-Path -LiteralPath $originalConfig)){(Get-FileHash -LiteralPath $originalConfig).Hash}else{$null}
 Assert ($originalConfigHash -ceq $afterConfigHash) 'Fixture modified the real saved connection'
 Assert ([Environment]::GetEnvironmentVariable('Path','User') -ceq $beforeUserPath) 'Fixture modified the real user PATH'
 Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}
