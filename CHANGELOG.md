# Changelog

## 0.9.0 - Phase 1: engine

First release. Console and scheduled-task usable; GUI arrives in 1.0.

### Added
- `Get-FoundryInventory` - tenant-wide inventory of every Foundry / Azure OpenAI model
  deployment. Resource Graph for discovery with per-subscription fallback, cancellable
  at every stage, degrades rather than failing when rights are missing.
- Retirement risk annotation with a configurable warning window (default 30 days).
- `Get-FoundryTokenUsage` - consumption and peak-TPM headroom from Azure Monitor,
  one call per account rather than per deployment.
- `Get-FoundryAlert` / `Get-FoundryHealthReport` - retirement, throttling and governance
  alerts; CSV and self-contained HTML output; exit-code friendly for scheduling.
- `Export-FoundryInventory` - stable-column CSV for chargeback and audit.
- `Get-FoundryNewerVersion` - reports newer model versions. Auto-update deliberately
  not implemented.
- Write operations with `-WhatIf`/`-Confirm`, a global read-only brake, and an
  append-only audit log: capacity, owner tags, key rotation, RBAC grants, deletion.
- 41 offline tests (`Tests/Test-Engine.ps1`) - no Azure, no GUI, no Windows required.

### Notes
- TPM quota is a rate limit, not a depleting pool. "Running low" means approaching the
  per-minute ceiling, which is what the throttling alerts measure.
- Azure has no owner concept for these resources; ownership is a tag convention
  (`Owner`, `OwnerId`, `CostCenter`) that this module maintains.
- Azure Monitor retains metrics for 93 days. `Test-FoundryDiagnosticSetting` reports
  which accounts lack a Log Analytics export.

## 1.0.0 - GUI

`Show-FoundryAdmin` opens the window. Tenant/account header stays visible above two tabs.

### Added
- **Manage LLMs** (default tab) - grid of every deployment in the tenant, with risk
  colouring, free-text search across model/owner/region/provider, "needs attention only",
  a usage-window picker, Export CSV, Cancel mid-scan, and double-click to edit.
- **Add LLM** tab - live region and model dropdowns; deprecated and retired models are
  excluded; the Anthropic provider-data box enables itself for Claude models.
- **Edit dialog** grouped by blast radius: details, capacity, ownership tags, endpoints
  with copy buttons, RBAC assignments, and a separated danger zone for key rotation and
  deletion (typed-name confirmation).
- Console log window (black/green) with save, copy and a link to the log folder.
- Read-only toggle in the header, wired to the module's global write brake.
- `New-FoundryDeployment` - provisioning moved into the module, including the Anthropic
  modelProviderData block and the allowProjectManagement verification.
- View-model layer (`Core.View.ps1`) with 34 headless tests, so grid filtering, formatting
  and summarising are covered without WinForms.

### Fixed
- Scriptblock scoping: WinForms handlers fire after their builder function has returned,
  and PowerShell resolves free variables through the dynamic scope chain at invocation
  time. Tab state is published to module scope so handlers stay live - without this every
  control on both tabs was silently inert.
- Add LLM tab rendered upside-down: docked children lay out in reverse insertion order.
- `Microsoft.VisualBasic` was never loaded, so the delete confirmation threw.
- Array returns no longer use the leading-comma wrapper, which made inline `@(...)` count
  the wrapper rather than the contents.
