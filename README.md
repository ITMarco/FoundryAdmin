# FoundryAdmin

Inventory, govern and deploy Microsoft Foundry / Azure OpenAI models across an Azure tenant.

---

# ▶ HOW TO RUN IT

**Double-click `FoundryAdmin.cmd`.**

That is the whole answer. It handles execution policy, STA mode and the module import.

If you prefer a console:

```powershell
cd path\to\FoundryAdmin
.\Start-FoundryAdmin.ps1
```

### Nothing happens?

```powershell
.\Start-FoundryAdmin.ps1 -Diagnose
```

That prints PowerShell version, apartment state, which Az modules are present, where the
logs live, whether you are signed in, and whether WinForms loads — then tells you which
one is wrong.

### Do NOT run these — they do nothing

| File | Why |
|---|---|
| `Public\Show-FoundryAdmin.ps1` | Only *defines* a function. Running it produces no output and no window. |
| `Gui\*.ps1` | Same — definitions only. |
| `FoundryAdmin.psm1` | The module body. Import it, don't execute it. |

Only `Start-FoundryAdmin.ps1` (or `FoundryAdmin.cmd`) starts anything.

### First run

Requires Windows and PowerShell 5.1+. The launcher offers to install the three Az modules
if they are missing. Then click **Sign in** in the window header — nothing loads until
you are signed in, and the grid stays empty until you press **Refresh**.

---

## Status — GUI + engine, 75 tests green

| Capability | State |
|---|---|
| Tenant-wide inventory of every model deployment | Done, 41 tests green |
| Retirement risk (30-day warning) | Done |
| Token usage + throttling headroom | Done |
| Alerts, health report (CSV + HTML) | Done |
| Export for chargeback/audit | Done |
| Append-only audit log of changes | Done |
| Write ops (capacity, tags, keys, RBAC, delete) | Done, `-WhatIf` + read-only brake |
| **Multi-tab GUI (Manage LLMs / Add LLM)** | Done — `Show-FoundryAdmin` |

Everything below works today from the console and from Task Scheduler.

---

## Install

```powershell
Install-Module Az.Accounts, Az.Resources, Az.CognitiveServices -Scope CurrentUser
Import-Module .\FoundryAdmin\FoundryAdmin.psd1
Show-FoundryAdmin
```

That opens the window. Sign in from the header — everything else follows from there.

Header (tenant, account, sign-in, read-only toggle, log) stays visible above two tabs:

* **Manage LLMs** — default. Every deployment in the tenant: risk, model, capacity,
  tokens used, peak %, owner, cost centre, retirement date. Search, "needs attention
  only", usage-window picker, Export CSV, Cancel mid-scan. Double-click a row to edit.
* **Add LLM** — deploy a model. Region and model dropdowns are live; deprecated models
  are excluded. The Anthropic provider-data box enables itself for Claude models.

Prefer the console? Everything below still works without the GUI.

## The three things it answers

### 1. What LLMs exist in my tenant, and who owns them?

```powershell
$inv = Get-FoundryInventory -IncludeRisk -IncludeUsage -UsageHours 168
$inv | Format-Table DeploymentName, ModelName, Capacity, Owner, CostCenter, RiskLevel
$inv | Export-FoundryInventory -Path .\inventory.csv -UseCultureDelimiter
```

### 2. What is about to break?

```powershell
$r = Get-FoundryHealthReport -OutputPath C:\Reports -AsHtml
"$($r.Critical) critical, $($r.Warning) warning, $($r.Retiring) retiring soon"
```

### 3. Run it daily and tell me only when it matters

```powershell
# Save as Check-Foundry.ps1, point Task Scheduler at it
Import-Module FoundryAdmin
Connect-AzAccount -Identity          # or a service principal
$r = Get-FoundryHealthReport -OutputPath D:\FoundryReports -AsHtml
if ($r.Critical -gt 0) { exit 2 }
if ($r.Warning  -gt 0) { exit 1 }
exit 0
```

---

## About "running out of tokens"

**TPM quota is a rate limit, not a pool.** You do not run out at month end — you get
throttled (HTTP 429) when your per-minute rate exceeds the deployment's capacity.

So the tool reports two different things:

- **`TokensUsed`** — total consumed over the window. The cost/chargeback question.
- **`QuotaUsedPercent`** — observed peak TPM against the deployment ceiling. The
  *throttling risk* question, and the one worth alerting on.

Azure Monitor keeps metrics for **93 days**. For longer history you need a diagnostic
setting exporting to Log Analytics — `Test-FoundryDiagnosticSetting` tells you whether
an account has one.

## About "owner"

Azure has **no owner concept** for Cognitive Services accounts or deployments. Ownership
here is a tag convention this tool owns: `Owner`, `OwnerId`, `CostCenter`. Deployment
tags override account tags. Use `Set-FoundryOwnerTag` to maintain them, and
`Get-FoundryRoleAssignment` to see who actually has *access* (a different question).

## About model versions

`Get-FoundryNewerVersion` tells you a newer version of a deployed model exists.
**Auto-update is deliberately not implemented** — silently moving a production
deployment to a new model version changes output quality, latency and cost without
anyone approving it. Choose the new version explicitly.

---

## Safety

```powershell
Set-FoundryReadOnly -Enabled $true      # global brake; every write refuses and is audited
Set-FoundryDeploymentCapacity -Row $row -Capacity 50 -WhatIf
```

- Every mutating cmdlet supports `-WhatIf` / `-Confirm`.
- `Remove-FoundryDeployment` requires the deployment name typed back via `-Confirmation`.
- `New-FoundryApiKey` rotates a key on the **account** — it breaks every application using
  that key across all its deployments, with no grace period. Rotate key2 while apps use
  key1, then swap.
- Key material is never written to the log, the audit file, or settings.

## Files it writes

```
%APPDATA%\FoundryAdmin\
    settings.json                       defaults (never secrets)
    audit.csv                           append-only record of every change
    logs\foundryadmin-<timestamp>.log   per-run diagnostics
```

## Permissions

| To do this | You need |
|---|---|
| Inventory | Reader on the subscriptions |
| Token usage | Monitoring Reader (degrades gracefully without it) |
| Capacity / tags | Contributor on the resource |
| Regenerate keys | Cognitive Services Contributor |
| Assign roles | User Access Administrator or Owner |

Missing rights never crash the scan — the affected columns are simply empty.

## Tests

```powershell
pwsh -File .\Tests\Test-Engine.ps1     # 41 tests, no Azure needed
```

The harness stubs `Invoke-AzRestMethod` and simulates a two-subscription tenant, so the
whole pipeline runs offline.
