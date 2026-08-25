# Handover — read this first

Written so a new session (or a new person) can pick this up cold. It covers what the
thing is, what is verified and what is not, the traps that already cost real debugging
time, and what is left to do.

**Current version:** 1.3.0 · **Tests:** 173 green · **HEAD:** see `git log`

---

## 1. What this is

A freeware Windows tool for managing Microsoft Foundry / Azure OpenAI model deployments
**across an entire Azure tenant** — every subscription, automatically.

Two layers, deliberately separated:

| Layer | Where | Runs on | Tested |
|---|---|---|---|
| **Engine** | `Private/`, `Public/` | anywhere PowerShell runs | Yes — 64 tests against a simulated tenant |
| **GUI** | `Gui/`, `Public/Show-FoundryAdmin.ps1` | Windows only (WinForms) | Statically + its background bodies execute in tests |

The split exists because **WinForms cannot run in the development sandbox** (Linux) or on
a CI agent. Everything that can be pulled out of the GUI and tested has been.

### The window

Header (tenant, account, sign-in, read-only toggle, log) stays visible above two tabs:

- **Manage LLMs** — default tab, one grid of every deployment in the tenant: risk, model,
  capacity, tokens used, peak %, owner, cost centre, retirement date. Search, "needs
  attention only", usage-window picker, Export CSV, Cancel mid-scan. Double-click a row
  to open the edit dialog.
- **Add LLM** — deploy a model. Live region and model dropdowns (deprecated models
  excluded), Anthropic provider-data box that enables itself for Claude, optional
  "Create project".

Edit dialog is grouped by blast radius: Details → Capacity → Ownership → Endpoints →
Access → Danger zone.

---

## 2. Run it

```powershell
# Double-click FoundryAdmin.cmd, or:
cd path\to\FoundryAdmin
.\Start-FoundryAdmin.ps1

# When something is wrong, this names the stage that failed:
.\Start-FoundryAdmin.ps1 -Diagnose

# Prove WinForms works at all, with zero dependencies:
.\Test-Window.ps1
```

## 3. Test it

All five suites run with **no Azure, no tenant, no screen** — including on Linux.

```powershell
pwsh -File Tests/Test-Engine.ps1       # 87 - engine against a simulated multi-subscription tenant
pwsh -File Tests/Test-View.ps1         # 34 - grid view model
pwsh -File Tests/Test-Static.ps1       # 23 - contracts (see below)
pwsh -File Tests/Test-WinFormsApi.ps1  #  3 - every WinForms property and enum name
pwsh -File Tests/Test-DialogJobs.ps1   # 26 - the GUI's background job bodies, executed
```

`Tests/Stub-Tenant.ps1` fakes `Invoke-AzRestMethod` for a two-subscription tenant. Its
rows deliberately live in a **different subscription than the fake context** — that is
load-bearing, see trap 5.

### The static checks are the interesting ones

`Test-Static.ps1` encodes contracts that no runtime test could catch, because the GUI
never executes here. Every one was added **after** the corresponding bug shipped:

| Check | The bug it exists to prevent |
|---|---|
| Every command resolves | `Get-RequiredProviderField` was called and never defined |
| Every parameter exists | — |
| GUI required-function list matches `Gui/*.ps1` | GUI functions never reaching module scope |
| GUI not dot-sourced at import | would break the module on Server Core |
| **No Azure call on the UI thread** | the two window freezes |
| **Every deploy parameter reachable from the Add tab** | the missing "Create project" checkbox |
| **No Az call resolving its subscription from the context** | keys failing with "resource group not found" |
| **No absolute dates in fixtures** | a hardcoded retirement date turned the suite red on its own |
| **Device code never offered unprompted** | it was, and the tenant forbids it |
| **Sign-in job gets the real host and STA** | sign-in broke entirely without it |
| Manifest exports match, and are all defined | — |

`Test-WinFormsApi.ps1` validates every WinForms property name, enum value and
`[Type]::Member` reference in the GUI against the **real API** — live reflection on
Windows, and `Tests/winforms-api.json` (a committed metadata snapshot) elsewhere. A line
may opt out with a trailing `# api-check: ignore`.

> How that snapshot was made, in case it needs regenerating: NuGet is blocked in the
> sandbox but `apt-get download libmono-system-windows-forms4.0-cil` is not. Mono's
> WinForms is API-compatible with the .NET Framework build that Windows PowerShell 5.1
> uses. Its ECMA-335 metadata was parsed with Python `dnfile`; System.Drawing came from
> live reflection. On Windows the test ignores the snapshot and reflects the real thing.

---

## 4. Traps that already cost real time

Do not re-learn these.

**1. Dot-sourcing inside a function scopes to that FUNCTION.**
`Import-FoundryGui` loaded `Gui/*.ps1` with `.` from inside a function. All 16 functions
were created and destroyed the moment it returned — it reported success and left
`Show-FoundryAdmin` unable to call anything. It now promotes each one into module scope
with `Set-Item Function:script:` and verifies against **module scope**, not its own
(checking from inside the loader passes for the wrong reason).

**2. WinForms handlers fire after the builder returns.**
PowerShell resolves a scriptblock's free variables through the dynamic scope chain at
*invocation* time. State the handlers need is published to module scope
(`$script:ManageTab`, `$script:AddTab`, `$script:EditDlg`). **Not** `.GetNewClosure()` —
that rebinds to a new dynamic module and breaks lookup of module-private functions.
Locals *are* visible while `ShowDialog()` is still on the stack, but module scope is the
reliable answer.

**3. Nothing that talks to Azure may run on the UI thread.**
Two separate lock-ups came from this. Anything slow goes through
`Start-FoundryUiJob` + a `Timer`, with a body taking `($Context, $Arguments, $Sync)`.
`Test-Static.ps1` enforces it; the exception list carries a reason per entry.

**4. A background runspace gets a fresh session state, and NO HOST.**
Pass `-DefaultProfile $Context` explicitly; the runspace re-imports the module itself,
which is why `$State.ModulePath` exists. And a runspace created without a host gets a
minimal one that **throws on any attempt to interact** - "does not support user
interaction". Anything interactive (`Connect-AzAccount`) must be given the real host via
`Start-FoundryUiJob -CallerHost $Host`, plus `-Apartment 'STA'`. Everything else stays
hostless deliberately: a background scan must never be able to block on a prompt.

**5. Az cmdlets taking `-ResourceGroupName`/`-Name` resolve the subscription from the
CONTEXT.** In a tenant-wide tool the row is regularly somewhere else, and the error reads
"resource group cannot be found" for a group the grid just displayed. Address resources
by full resource id (REST, `-ResourceId`, `-Scope`), or bind first with
`Get-FoundrySubscriptionContext`.

**6. ARM returns 200 long before the property changes.**
`allowProjectManagement` and deployment provisioning both need polling until Azure
*agrees*. Reporting success on the 200 resurfaces later as a baffling error.

**7. Anthropic models need `properties.modelProviderData`** (`organizationName`,
`countryCode` 2-letter uppercase, `industry` lowercase) **and api-version
`2025-10-01-preview`**. The older `2024-10-01` silently drops the block → HTTP 400
`InvalidModelProviderData`. Submitting it accepts Anthropic's commercial terms on the
user's behalf and the values are forwarded with every request.

**8. Docked WinForms children lay out in REVERSE insertion order.** Add the fill panel
last, or the form renders upside-down.

**9. PowerShell gotchas that bit here:** an empty collection is `$false`, so
`if ($collection)` silently discarded every log entry; `, @($genericList)` throws in PS7,
use `[object[]]$x`; a hashtable literal with `-f` needs parentheses; `$PSVersionTable` is
a Hashtable so `.PSObject.Properties` does not list its entries; `$PSEdition` is
read-only and cannot be used as a variable name.

**10. `Get-AzLocation` enumerates every provider** and takes 60s+. Region lookup uses two
targeted REST calls instead.

**11. Interactive sign-in has three separate failure modes**, all covered in
`Private/Core.Auth.ps1`. Browser auth uses a throwaway `127.0.0.1:<random port>` listener;
signing in on top of a *stale* context can resume the earlier authorization request, whose
port is dead, so the browser lands on a page that cannot be reached. Always
`Reset-FoundryAuthState` before a re-login. The fallback is **WAM**, the Windows
account broker - no redirect, and not something Conditional Access usually blocks.

**Device code is NOT the fallback**, even though it also avoids the redirect: this
tenant forbids it by policy, as many do. It is reachable only via `-AllowDeviceCode`, and
a static check enforces that. Offering a blocked flow to someone already stuck is worse
than offering nothing. **Four** failures, four remedies, and conflating any two sends the user somewhere
useless: `Test-FoundryAuthError` (session expired → sign in again),
`Test-FoundryPolicyBlock` (tenant forbids this method → use another),
`Test-FoundryInteractionError` (the host cannot prompt → run it somewhere that can),
`Test-FoundryTenantTokenError` (signed in, wrong directory → pick the tenant).

**13. Tokens are per tenant.** An account reaching several tenants gets tokens for the
one it signed into, not the rest. Always pass `-TenantId` when it is known: it gets a
usable token AND suppresses Az's "Select a tenant and subscription" console prompt, which
appears *behind* the window where nobody looks.

**12. A fixed date in a fixture is a time bomb.** `'2026-08-31T00:00:00Z'` meant "retires
in 14 days" when written and "retires in 7" by the time the calendar caught up — the suite
went red while the code was still correct. Express fixtures as offsets. A *pinned clock*
passed into the code (`-Now`, `-RefreshedAt`) is the opposite and is correct; mark those
`# fixed-clock: intentional`.

---

## 5. Domain facts worth keeping

- **TPM quota is a per-minute RATE LIMIT, not a depleting pool.** "Running out" means
  HTTP 429 throttling, not month-end exhaustion. `TokensUsed` answers the cost question;
  `QuotaUsedPercent` (observed peak TPM vs ceiling) answers the throttling question and
  is the one worth alerting on.
- **Azure Monitor retains metrics for 93 days.** Longer history needs a diagnostic
  setting to Log Analytics — `Test-FoundryDiagnosticSetting` reports which accounts lack
  one.
- **Azure has no "owner" concept** for these resources. Ownership is a tag convention
  this tool maintains: `Owner`, `OwnerId`, `CostCenter`. Deployment tags override account
  tags. RBAC is a *different* question — both are shown, separately, on purpose.
- **A project is a child of the account** (`Microsoft.CognitiveServices/accounts/projects`)
  and requires kind `AIServices` **and** `allowProjectManagement = true`. The project
  endpoint `https://<resource>.services.ai.azure.com/api/projects/<project>` is
  **Entra ID only — API keys do not work there**.
- **Keys belong to the ACCOUNT, not the deployment.** Rotating one breaks every
  application using it across every deployment on that resource, with no grace period.
- **Auto-update of model versions is deliberately not implemented.** Silently moving a
  production deployment changes output quality, latency and cost without anyone
  approving it. `Get-FoundryNewerVersion` reports; a human chooses.

---

## 6. Verified vs unverified

**Confirmed working against the user's real tenant:**
launcher · module import · sign-in · tenant scan and grid · edit dialog opening without
freezing · reading and rotating API keys across subscriptions.

**Reported broken and fixed, but the fix is not yet confirmed live:** re-authentication
after the session expires (dead redirect port, hang on "Signing in", failed login). See
`Private/Core.Auth.ps1`. Hard to test deliberately — the session has to actually expire,
which takes hours of idling.

**Never exercised against real Azure:**

| Area | Risk |
|---|---|
| **Add tab / deploy** | Highest. The checkbox is brand new; `Get-FoundrySubscriptionContext` calls `Set-AzContext`, which cannot be tested without a live session. Test in a throwaway resource group. |
| **Enable projects button** | New. Logic covered against a stub including the lagging-property case. |
| Grant role / RBAC | Graph resolution untested live. |
| Delete deployment | Typed-confirmation path untested live. |
| Capacity, tags | Untested live. |
| **Re-auth after expiry** | Fixed blind, from a bug report. The WAM fallback is entirely untested live. |

**Structurally unverifiable here:** everything visual — layout, DPI at 125/150%, colours,
tab order, scrollbars. WinForms does not exist in the sandbox.

---

## 7. Open work

**Known rough edges**
- First load of a region is genuinely slow (Azure, not the tool). It now shows per-page
  progress and can be cancelled, but it is still a wait.
- Short ARM writes in the edit dialog (capacity, tags, rotate, delete) remain synchronous
  — one request each, buttons disabled meanwhile. Listed with reasons in
  `Test-Static.ps1`. Move them if they feel sticky.
- `Set-AzContext` mutates the process-wide default context. Every other call passes
  `-DefaultProfile` explicitly, so this is contained, but it is worth knowing.

**Approved but not built** (from the original scope conversation)
- Cost in euro via the Cost Management API
- Quota headroom per region
- PTU vs PAYG, RAI policy, private-endpoint columns
- Code signing
- ETag `If-Match` concurrency (documented in a comment, not implemented)

**Housekeeping**
- **Push is outstanding.** 12 commits sit locally; the sandbox has no push rights to
  `github.com/ITMarco/FoundryAdmin`. See `PUSH-TO-GITHUB.md`.
- User's standing instruction: **commit after each successful iteration**.

---

## 8. Working agreement

Things this project has settled on, worth preserving:

- **The GUI is the point.** Command-line tools are the engine underneath it, not the
  deliverable.
- **Fail loudly, never silently.** Every launcher stage announces itself; a silent exit
  is treated as a bug in its own right.
- **When a bug escapes, add the check that would have caught it.** That is where the
  static suite came from. A missing feature has no error message, so checks that notice
  *absence* matter as much as ones that notice failure.
- **Prefer resource ids over name+group.** See trap 5.
- **Respect the tenant's policy.** Device code is disabled here; the tool must not
  suggest it. Assume the same of anything else Conditional Access commonly restricts.
- **Write operations are audited, support `-WhatIf`, and honour the read-only brake.**
  Key material never reaches the log, the audit file or settings.
