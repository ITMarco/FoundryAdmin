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

## Unreleased - Phase 2: GUI
- Tenant/account header above a tab control.
- "Manage LLMs" grid (default tab): search, sort, export, cancel, double-click to edit.
- "Add LLM" tab ported from the standalone deployment tool.
- Edit dialog: capacity, ownership, endpoints with copy, RBAC, key rotation.
- DPI-aware layout.
