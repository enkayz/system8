<div align="center">

<img src="assets/brand/system8-repo-banner.svg" alt="System 8 — Integration, automation and control" width="100%" />

<br />

[![PowerShell 5.1+](https://img.shields.io/badge/PowerShell-5.1%20%7C%207-32f5c8?style=flat-square&logo=powershell&logoColor=050608)](tools/s8)
[![Platform](https://img.shields.io/badge/platform-Windows-32f5c8?style=flat-square&logo=windows&logoColor=050608)](#system-8-package-manager)
[![Microsoft 365](https://img.shields.io/badge/Microsoft%20365-assessment-32f5c8?style=flat-square&logo=microsoft365&logoColor=050608)](#microsoft-365-toolkit)
[![License](https://img.shields.io/badge/license-MIT-536579?style=flat-square)](LICENSE)
[![Status](https://img.shields.io/badge/status-active-32f5c8?style=flat-square)](#current-surface)

**Make incompatible systems behave like one system.**

[Install](#one-line-install) · [Capabilities](#integration-surface) · [Tools](#current-surface) · [Architecture](docs/INTEGRATION-MODEL.md) · [Contributing](CONTRIBUTING.md)

</div>

---

## System 8

System 8 is an integration and automation practice focused on the joins between systems: identity, Microsoft 365, endpoints, infrastructure, applications, agents, data and the humans operating them.

The work is not limited to a vendor stack or interface. The operating problem is treated as one system, then reduced to explicit contracts, observable state and recoverable execution.

```text
people  →  interfaces  →  applications  →  automation  →  platforms  →  infrastructure
  L0           L8              L7               L6             L5–3             L2–1
```

**Layer 0 is human context.** A technically correct system that people cannot operate, trust or recover is incomplete.

## Integration surface

| Domain | Typical work |
|---|---|
| **Microsoft 365** | SharePoint, Teams, Purview, Entra ID, Power Platform, Graph, licensing and governance |
| **Identity and access** | Authentication, authorization, lifecycle, conditional access and cross-system identity mapping |
| **Infrastructure** | Windows, networking, TLS, DNS, endpoints, policy, deployment and operational diagnostics |
| **Automation** | PowerShell, APIs, browser automation, scheduled workflows, agents and event-driven orchestration |
| **Data and middleware** | Schema translation, adapters, migration, synchronization, audit trails and compatibility layers |
| **Interfaces** | Web, desktop, mobile, voice, DTMF, kiosk, dashboard and operator tooling |
| **Operational control** | Validation, dry runs, snapshots, rollback, observability and deterministic recovery |

## System 8 Package Manager

The repository includes a PowerShell 5.1/7-compatible package manager for System 8 tools.

### One-line install

For the per-user Windows M365 preview, use the [verified install-and-configure command](docs/M365-SETUP.md#one-paste). It includes the isolated runtime and S8.M365 1.1.1. No administrator elevation is required. Native Windows and live-tenant acceptance remain pending.

```powershell
$ErrorActionPreference='Stop'; $s8Ref='d015294cd486d0b2f13ea076bbafd3b876ce769f'; $s8Dir=Join-Path $env:TEMP ('s8-'+[guid]::NewGuid().ToString('N')); New-Item -ItemType Directory -Path $s8Dir | Out-Null; try { if($PSVersionTable.PSVersion.Major -eq 5){[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12}; $s8Zip=Join-Path $s8Dir 'source.zip'; Invoke-WebRequest -UseBasicParsing -Uri ('https://github.com/enkayz/system8/archive/'+$s8Ref+'.zip') -OutFile $s8Zip; if((Get-FileHash -LiteralPath $s8Zip -Algorithm SHA256).Hash.ToLowerInvariant() -ne '81601dd41ec8d04dfcb7593816bf6922e5abadea86bb3a97b7284d68b3e79866'){throw 'SHA256 mismatch; installation stopped.'}; Expand-Archive -LiteralPath $s8Zip -DestinationPath $s8Dir; $s8Setup=Join-Path $s8Dir ('system8-'+$s8Ref+'/tools/s8/setup.ps1'); & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File $s8Setup; if($LASTEXITCODE -ne 0){throw 'S8 setup failed.'}; $env:Path="$env:LOCALAPPDATA\System8\Standalone\bin;$env:Path"; & "$env:LOCALAPPDATA\System8\Standalone\bin\s8.exe" doctor } finally { Remove-Item -LiteralPath $s8Dir -Recurse -Force }
```

#### Existing machine-wide CLI

```powershell
$url='https://raw.githubusercontent.com/enkayz/system8/0bb95a0eecd2302a46bd48ea73b7f30f710e06c9/tools/s8/install.ps1'; $path=Join-Path $env:TEMP 'system8-install.ps1'; Invoke-WebRequest -UseBasicParsing $url -OutFile $path; if((Get-FileHash $path -Algorithm SHA256).Hash.ToLowerInvariant() -ne '638e863bc2ae3a24af631b9d0fd88f71eef44c02d6229fe52ae85a880caf9069'){Remove-Item $path -Force; throw 'SHA256 mismatch; installation stopped.'}; & $path -NoAdmx
```

The bootstrap is pinned to an immutable commit and verified before it self-elevates, installs `s8`, and adds it to the machine `PATH`. The installed CLI independently verifies its pinned payload, stable manifest and package archive. Automatic ADMX installation remains disabled; operators can install the now-verified package explicitly with `s8 install admx`.

```powershell
s8 list
s8 search m365
s8 install m365
s8 update m365
s8 doctor
s8 rollback m365
s8 remove m365
```

### Non-admin dashboard

The previous `dashboard-v1.0.0` binary is withdrawn from supported installation paths because its per-user command map predates the current launchers. Do not install that release. The corrected dashboard source remains available for review, and a new Windows artifact must pass the same immutable-chain and launcher-parity checks before publication.

Source and current release status: [`tools/s8/dashboard`](tools/s8/dashboard)

### Public land asset sales migration features

The government-generic feature pack focuses on a portable public catalogue rather than one buyer or one platform:

- [Land asset sales migration](docs/examples/government/land-asset-sales-migration.md) — catalogue, GIS, temporal history, portability, legacy automation, security and migration gates.
- [Machine-readable feature registry](docs/examples/government/land-asset-features.json) — ten outcomes with explicit evidence requirements.
- [GitHub and library discovery keywords](docs/examples/government/github-discovery-keywords.md) — Australian GIS, open standards, temporal maps, platform migration and security candidates.
- [TLS management](docs/examples/government/tls-management.md) and [DLP management](docs/examples/government/dlp-management.md) — bounded public-edge and information-protection controls.

The [synthetic source inventory](docs/examples/government/land-asset-source-inventory.csv) contains no production data and can be executed through the offline migration estimator.

## Current surface

### `s8` package manager

A common bootstrap and lifecycle layer for System 8 utilities.

- PowerShell 5.1 and 7 runtime support
- UAC self-elevation
- machine-level command registration
- stable, preview and nightly channel model
- package installation state
- update, diagnostics, removal and rollback

Source: [`tools/s8`](tools/s8)

### Microsoft 365 Toolkit

Read-only tenant assessment utilities built around Microsoft Graph and explicit evidence output.

```powershell
s8 install m365
s8m365 inventory -InstallDependencies
s8m365 licenses
s8m365 labels
s8m365 sharing
s8m365 full
```

- tenant, user, group and directory-role inventory
- licence capacity, consumption and utilization analysis
- enabled unlicensed account detection
- disabled accounts retaining licence assignments
- sensitivity-label and policy-readiness evidence
- SharePoint site, guest identity and external-domain assessment
- JSON, CSV and styled HTML output
- partial-collection error reporting without invented results

Source: [`tools/s8/packages/m365`](tools/s8/packages/m365)

### Microsoft 365 operator packages

The stable catalogue also contains focused tools for recurring discovery, assurance and planning work:

| Package | Installed command | Operator output |
|---|---|---|
| `m365-governance` | `s8gov` | Entra, consent, Conditional Access, stale identity, Teams and SharePoint governance evidence |
| `m365-license-optimizer` | `s8license` | SKU utilization, dormant or disabled licensed users and customer-priced savings candidates |
| `m365-tenant-diff` | `s8diff` | Normalized point-in-time snapshots and offline added/removed/changed configuration reports |
| `m365-sharepoint-modernizer` | `s8spmodern` | Site and library inventory, stale/scale flags and an advisory modernization plan |
| `m365-security-baseline` | `s8baseline` | Conditional Access, privileged-role and enterprise-application baseline findings |
| `m365-migration-estimator` | `s8migrate` | Offline migration effort, elapsed-time, risk and optionally customer-priced cost estimates |
| `m365-entitlement-advisor` | `s8entitlement` | Live service-plan entitlement compared with explicit persona and capability requirements |
| `m365-change-impact` | `s8changes` | Service health and Message Center changes prioritized against tenant scale |
| `m365-copilot-readiness` | `s8copilot` | Copilot licence, site lifecycle, collaboration-risk and pilot-gate evidence |
| `m365-access-explainer` | `s8access` | User access paths through nested membership, applications, ownership and licensing |
| `m365-leaver-readiness` | `s8leaver` | Ownership, reporting-line, membership and OneDrive dependencies before offboarding |
| `m365-recovery-readiness` | `s8resilience` | Emergency access, privileged redundancy, domain and application credential recovery posture |

```powershell
s8 install m365-license-optimizer
s8 install m365-tenant-diff
s8 install m365-sharepoint-modernizer
s8 install m365-security-baseline
s8 install m365-migration-estimator
s8 install m365-entitlement-advisor
s8 install m365-change-impact
s8 install m365-copilot-readiness
s8 install m365-access-explainer
s8 install m365-leaver-readiness
s8 install m365-recovery-readiness

s8license full -InstallDependencies
s8diff capture -InstallDependencies -OutputPath .\tenant-baseline
s8spmodern full -InstallDependencies
s8baseline full -InstallDependencies
s8migrate template -OutputPath .\migration-estimate
s8entitlement template -OutputPath .\entitlement
s8changes full -InstallDependencies
s8copilot full -InstallDependencies
s8access explain -UserPrincipalName user@contoso.com -InstallDependencies
s8leaver assess -UserPrincipalName leaver@contoso.com -InstallDependencies
s8resilience full -InstallDependencies
```

Graph-connected packages request delegated read scopes and preserve partial collection failures in `collection-evidence.csv` and JSON. The migration estimator is offline. The focused operator packages produce CSV, JSON and styled HTML, and none performs remediation.

The rationale for the newest operator workflows, including the market gaps they address and their external references, is documented in [`docs/M365-OPERATOR-GAPS.md`](docs/M365-OPERATOR-GAPS.md).

### ADMX Repository Manager

Windows-native administrative-template repository manager designed for local `PolicyDefinitions` stores and Active Directory Central Stores.

- package import and staging
- ADMX/ADML XML validation
- SHA-256 inventory
- deployment dry runs
- pre-deployment snapshots
- transactional store replacement
- rollback and failure recovery

Source: [`tools/admx-manager`](tools/admx-manager)

## Operating model

System 8 integrations are built around five invariants:

1. **Contract first** — every boundary has an explicit input, output, ownership and failure mode.
2. **Observable state** — operators can determine what happened without reverse-engineering the implementation.
3. **Reversible change** — deployment includes validation, snapshot and rollback paths.
4. **Minimum coupling** — adapters isolate vendor and platform assumptions.
5. **Layer 0 included** — workflows are designed around the actual operator, not an imaginary perfect user.

The full model is documented in [`docs/INTEGRATION-MODEL.md`](docs/INTEGRATION-MODEL.md).

## Repository map

```text
.
├── assets/brand/          System 8 visual assets
├── docs/                  architecture and operating model
├── tools/
│   ├── s8/                System 8 package manager and package catalog
│   │   └── packages/
│   │       ├── admx/      ADMX package lifecycle
│   │       ├── m365/      Microsoft 365 assessment toolkit
│   │       ├── _shared/   shared Graph authentication, evidence and reporting utilities
│   │       └── m365-*/    focused governance, security, optimization and planning packages
│   └── admx-manager/      ADMX repository and rollback tooling
├── src/                   existing application source
├── convex/                existing Convex backend source
└── public/                static application assets
```

## Engineering standard

A System 8 tool should provide, where applicable:

- unattended and interactive execution paths
- PowerShell 5.1 and 7 compatibility for Windows administration tooling
- idempotent operations
- structured logs
- explicit exit conditions
- preflight diagnostics
- dry-run support
- checksums or signatures for downloaded artifacts
- transaction boundaries
- rollback or compensating actions
- documentation that reflects the actual implementation

## Security

Do not report vulnerabilities through public issues. See [`SECURITY.md`](SECURITY.md).

## Contributing

Small, independently verifiable changes are preferred. See [`CONTRIBUTING.md`](CONTRIBUTING.md).

---

<div align="center">

**Carry the zero.**

`System 8 · Perth, Western Australia`

</div>
