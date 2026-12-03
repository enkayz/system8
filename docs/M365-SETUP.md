# Per-user M365 setup on Windows

Use the release's one-paste command in an ordinary Windows PowerShell 5.1 or PowerShell 7 session on x64 Windows. The command verifies the SHA256 of a specific source archive before it runs setup. Have your directory (tenant) ID ready. It is a GUID. S8 uses the Microsoft Graph PowerShell SDK’s built-in application by default; you do not need to create an app registration. The account will sign in when it runs a script that needs Graph.

## One paste

Preview release: automated fixture and browser checks pass; native Windows and customer-tenant acceptance remain pending. Paste the complete line into an ordinary Windows PowerShell terminal. It prompts for your public tenant ID, verifies the immutable source archive before running setup, and verifies each runtime/module download.

```powershell
$ErrorActionPreference='Stop'; $s8Ref='adc144c8440b0fb87a51b1894fe53feea9310bc6'; $s8Dir=Join-Path $env:TEMP ('s8-'+[guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $s8Dir | Out-Null; try { if($PSVersionTable.PSVersion.Major -eq 5){[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12}; $s8Zip=Join-Path $s8Dir 'source.zip'; Invoke-WebRequest -UseBasicParsing -Uri ('https://github.com/enkayz/system8/archive/'+$s8Ref+'.zip') -OutFile $s8Zip; if((Get-FileHash -LiteralPath $s8Zip -Algorithm SHA256).Hash.ToLowerInvariant() -ne '998b46b28e0358bae495824f404660f8fadeab02cd4448331b9e72d608d12599'){throw 'SHA256 mismatch; installation stopped.'}; Expand-Archive -LiteralPath $s8Zip -DestinationPath $s8Dir; $s8Setup=Join-Path $s8Dir ('system8-'+$s8Ref+'/tools/s8/setup.ps1'); & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File $s8Setup; if($LASTEXITCODE -ne 0){throw 'S8 setup failed.'}; $env:Path="$env:LOCALAPPDATA\System8\Standalone\bin;$env:Path"; & "$env:LOCALAPPDATA\System8\Standalone\bin\s8.exe" doctor } finally { Remove-Item -LiteralPath $s8Dir -Recurse -Force }
```

Pinned source: `adc144c8440b0fb87a51b1894fe53feea9310bc6`. Archive SHA256: `998b46b28e0358bae495824f404660f8fadeab02cd4448331b9e72d608d12599`. These are public release identifiers, not tenant data. Setup installs/configures locally; Graph login happens when you run a read-only command.

## Install from an already verified source archive

From the extracted repository root, run:

```powershell
& .\tools\s8\setup.ps1
```

To supply the public tenant ID directly, set `$tenantId` to its value in your shell, then run:

```powershell
& .\tools\s8\setup.ps1 -TenantId $tenantId
s8 doctor
```

For an offline installation check, use `-SkipConfigure` and `-CacheDirectory` with a folder containing `powershell.zip` and each of the five `Microsoft.Graph.*.nupkg` files named for the corresponding module. Setup checks each archive against the SHA256 recorded in the source's toolchain lock. The normal online path downloads these same pinned archives from the PowerShell release and PowerShell Gallery. The Windows .NET Framework 4.x x64 compiler builds the small command launcher locally.

## Use the installed command

```powershell
s8 configure -TenantId $tenantId
s8 doctor
s8 run m365 help
s8 install m365-license-optimizer
s8 run m365-license-optimizer help
s8 run ".\Get-S8LicenseCapacity.ps1" -DeviceCode -OutputPath ".\license-capacity.json"
```

Download and review the example script before running the last command. A quoted local script path can include spaces. Arguments after that path go to the script. PowerShell's normal shell quoting applies, including single quotes for a literal argument containing spaces or metacharacters. In Command Prompt, use double quotes around such arguments.

Setup enables `m365` initially. Use `s8 install <package>` to enable any other M365 package in the bundled catalogue, then `s8 run <package> help` for its command syntax. The versioned runtime exposes `S8.M365` 1.1.1 to scripts started with `s8 run`. The config file at `%LOCALAPPDATA%\System8\connection.json` contains the public tenant ID and, only if supplied, a custom client ID. Running `s8 configure -TenantId $tenantId` selects the SDK default and removes a previously saved custom client ID.

## Authentication and consent

A script that uses `Connect-S8Graph -DeviceCode` signs in through Microsoft’s tenant-bound device-code flow. S8 passes the tenant ID and requested read scopes to the pinned Graph SDK without a custom `ClientId`. The SDK supplies its own application identity. User sign-in, consent, account permissions and tenant policies still apply; knowing a tenant ID alone does not authorize access.

An organization that requires its own approved public-client registration can opt in with `s8 configure -TenantId $tenantId -ClientId $clientId` or the same arguments to setup. Existing custom-client configurations remain supported.

This CLI flow is separate from the browser dashboard. A browser application needs a registered web client with its own redirect URI; a publisher-owned multitenant registration could remove per-customer registration work, but that browser setup is not part of this CLI release.

See [Connect-MgGraph authentication](https://learn.microsoft.com/en-us/powershell/module/microsoft.graph.authentication/connect-mggraph?view=graph-powershell-1.0) and [tenant consent policies](https://learn.microsoft.com/en-us/entra/identity/enterprise-apps/configure-user-consent).

## Find or repair a release

The standalone releases and command live under `%LOCALAPPDATA%\System8\Standalone`. Setup adds its `bin` directory to the current process and current user's PATH. If an existing terminal or a machine-wide S8 command resolves elsewhere, invoke the per-user command directly:

```powershell
& "$env:LOCALAPPDATA\System8\Standalone\bin\s8.exe" doctor
```

Repeat the release command to repair an incomplete setup. Setup reuses a matching healthy release and stages changed source separately. Once the pinned downloads, bundled entry points, and local runtime check succeed, an atomic selection file activates the new release. Setup stages any new connection IDs and publishes them after activation. If it detects a concurrent connection edit or the connection cannot be saved, it restores the previous release selection. Previous releases stay available to running processes. Doctor reports local runtime and module information, the configured public tenant ID, and whether the SDK default or a custom application is selected. Live tenant access requires a separate sign-in and read.
