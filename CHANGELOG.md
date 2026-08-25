# Changelog

## 1.3.0 - tenants are chosen in the window, not on a hidden console prompt

### Fixed
- **Switching to an account in a DIFFERENT tenant failed.** Signing in to one tenant does
  not grant tokens for the others an account can reach: Conditional Access and MFA are
  evaluated per tenant. Az signed you in, then warned
  `Unable to acquire token for tenant '<guid>' ... rerun 'Connect-AzAccount' with
  additional parameter '-TenantId'`, and nothing in the window let you do that.

  There is now a **tenant dropdown in the header**, shown whenever the account can reach
  more than one. Choosing a tenant signs in again for that directory, which is exactly
  what the Az message asks for. The chosen tenant is remembered.

- **"Select a tenant and subscription: _" appeared on the console, behind the window.**
  Az asks that when no tenant is specified. The console is not where anyone is looking
  while a GUI says "signing in", so the app looked hung while it silently waited for a
  number. The tenant is now passed explicitly on every sign-in that can determine one -
  the picker, the current context, or the remembered value - and the prompt does not
  appear. When no tenant can be determined (a genuine first run), the status line now
  says to check the console window behind, instead of leaving you guessing.

- **"Switch account..." assumed you meant the same tenant.** It now asks: stay in this
  tenant, or let Azure decide and pick afterwards.

- `Save-FoundrySettings` **replaced** the settings file instead of merging it, so saving
  one value silently erased every other default. Nothing errored - a saved region just
  quietly vanished. It merges now; `-Replace` is opt-in.

### Added
- `Get-FoundryTenantList` and `Test-FoundryTenantTokenError`, which distinguishes "signed
  in, but not to the tenant holding your subscriptions" from the three failures already
  told apart. That is now four distinct auth outcomes, each with its own remedy.
- Connect-FoundryAccount verifies it landed in the tenant it was asked for, rather than
  trusting the result - being silently in the wrong directory would make every number in
  the grid wrong.
- Tests for settings merge behaviour, including that merging still refuses to persist
  secrets.


## 1.2.2 - sign-in works again

### Fixed
- **"A command that prompts the user failed because the host program or the command type
  does not support user interaction."** My regression, introduced in 1.2.0. Moving
  `Connect-AzAccount` into a background runspace fixed the frozen window and broke
  sign-in outright: a runspace created without a host gets a minimal one that throws on
  any attempt to interact, and interactive sign-in interacts by definition. It failed
  before it ever reached Azure, which is why no sign-in method worked - browser or
  account picker made no difference.

  `Start-FoundryUiJob` now accepts `-CallerHost`, and the sign-in job is handed the real
  host so prompts have somewhere to go. It also runs `-Apartment 'STA'`, which WAM's
  account picker and the browser handoff both expect. Every other job keeps the hostless
  runspace on purpose: a background scan must never be able to block on a prompt.

- **And a belt for that brace:** if the host still cannot prompt - a windowless launch,
  an unusual host - the sign-in is retried **inline on the UI thread**. The window
  freezes until the browser is done, which is a far smaller problem than not being able
  to sign in at all. `Test-FoundryInteractionError` tells the two apart, so this only
  triggers for a host problem and never for an Azure failure.

### Added
- `Test-FoundryInteractionError`, with tests that it is not confused with an expired
  session or a policy block - three different failures needing three different remedies.
- Static checks that the sign-in job passes `-CallerHost` and runs STA, and that the
  inline fallback exists. Verified by removing them: the build fails.


## 1.2.1 - device code is no longer offered; the Windows account broker is

### Changed
- **Device code sign-in is off by default and never suggested.** 1.2.0 offered it
  automatically when browser sign-in failed. That is wrong in any tenant where
  Conditional Access forbids it - a standard phishing-resistance control - because it
  hands someone who is already stuck a route that cannot work. It is now reachable only
  via `-AllowDeviceCode`, and even then only as a second fallback.

- **The fallback is now WAM, the Windows account broker.** It signs in through Windows
  itself: no browser redirect, no listener, no port to go stale, and nothing Conditional
  Access typically objects to. Availability is probed rather than assumed, because
  `Update-AzConfig -EnableLoginByWam` only exists from Az.Accounts 2.13. It is enabled at
  **process scope only**, so the user's saved Az preferences are left alone.

### Added
- `Test-FoundryPolicyBlock` - distinguishes "your tenant forbids this method" from "this
  attempt failed". They need opposite advice: one means use a different method, the other
  means try again. A policy block now says so and stops, instead of inviting a retry that
  cannot succeed.
- `Test-FoundryWamAvailable`.
- A static check that no device-code sign-in is reachable without `-AllowDeviceCode`, and
  that the default remains the browser. Verified by removing the guard: the build fails.


## 1.2.0 - sign-in survives an expired session

Three reported symptoms, one root cause each, all in the same place.

### Fixed
- **"After the session expires, the redirect goes to a non-existent port."** Browser
  sign-in spins up a throwaway HTTP listener on `127.0.0.1:<random port>` and hands Entra
  that port as the redirect URI. The listener dies with the flow. Starting a *second*
  sign-in on top of a stale context lets MSAL resume the earlier authorization request -
  whose port is long gone - so the browser lands on a page that cannot be reached.
  Every sign-in after the first now clears the context and the token cache first
  (`Reset-FoundryAuthState`), which forces a new request and therefore a live port.

- **"It hangs on 'Signing in - finish the login in your browser'."** `Connect-AzAccount`
  ran on the UI thread, so the window was frozen for as long as the browser took - and
  when the redirect above never arrived, indefinitely. It now runs in a background
  runspace with a five-minute deadline, and the window stays usable throughout.

- **"After expiration, the login fails."** An expired context is not the same as no
  context: Az attempts a silent refresh against a refresh token that no longer exists,
  fails in a way that reads like a bug, and leaves the dead context in place. Reset then
  authenticate.

- An expired session during a tenant scan or at startup reported itself as "could not
  load inventory" / "could not load Azure data", which sends you looking in the wrong
  place. Both now say the session expired and what to do about it. A **403 is
  deliberately not** treated as an expiry - that is a missing role assignment, and
  treating it as one sends the user round a sign-in loop that cannot help.

### Added
- **Device code sign-in as a fallback.** It has no redirect at all, so the dead-port
  failure cannot happen. Offered automatically when browser sign-in fails, with the
  reason explained. Az writes the code to a stream, which nobody would ever see from a
  background runspace, so the poller extracts it, copies it to the clipboard, opens the
  page and shows it.
- `Private/Core.Auth.ps1`: `Connect-FoundryAccount`, `Reset-FoundryAuthState`,
  `Test-FoundryAuthError`, `Get-FoundryDeviceCodeMessage`. 12 tests, including that a 403
  is not mistaken for an expiry and that a trailing full stop is not swallowed into the
  device-code URL.

### Fixed (test suite)
- **A hardcoded retirement date in the fixtures made the suite fail on its own.**
  `'2026-08-31T00:00:00Z'` meant "retires in 14 days" when it was written; by the time
  the calendar caught up it meant "retires in 7", which is a different risk band. The
  code was still correct - the fixture had quietly changed meaning. Retirement fixtures
  are now offsets from today.
- A static check forbids absolute dates in fixtures. A *pinned clock* handed to the code
  under test is the opposite problem and entirely correct, so those are marked
  `# fixed-clock: intentional` rather than the rule being weakened.


## 1.1.1 - the Add tab stops freezing on region change

### Fixed
- **"It locks up loading the models."** Selecting a region called
  `Get-FoundryDeployableModel` on the UI thread. That is a *paged* ARM query - up to 100
  sequential requests, each with its own retry and backoff - so the window froze solid
  for as long as the catalog took, which is indistinguishable from a crash. Same root
  cause as the edit-dialog freeze in 1.0.5, in the one place still on the exception list.

  It now runs in a background runspace with per-page progress ("Reading the model catalog
  - page 3, 120 entries so far..."), a 180-second deadline, and Deploy disabled while it
  loads.

  Changing region mid-load **cancels** the in-flight load rather than queueing behind it,
  and a generation counter discards the result of a load whose region is no longer
  selected - otherwise a slow first region silently overwrites the models of the region
  you switched to.

- The exception that allowed this call to stay on the UI thread is gone from
  `Tests/Test-Static.ps1`, so it cannot come back unnoticed. Verified: moving the call
  back out of a background body fails the build.

### Added
- `Invoke-FoundryRestPaged -Progress` - fires once per page with the page number and the
  running count. Threaded through `Get-FoundryRegionCatalog` and
  `Get-FoundryDeployableModel`. Without it a long catalog read has nothing to show for
  the wait, which is how "slow" gets reported as "stuck".
- The tenant stub can now return multi-page catalogs, so paging, progress and
  cancellation are covered: three tests that progress fires per page, that cancelling
  mid-page actually stops the paging, and that a repeat load of the same region is served
  from cache without touching the network.
- Four more tests in `Tests/Test-DialogJobs.ps1` executing the new catalog job body.


## 1.1.0 - "Create project" is back, and can be fixed on existing resources

### Fixed
- **The "Create project" checkbox was missing from the Add tab.** It existed in the
  single-window tool and was lost in the port to tabs. The engine kept
  `New-FoundryDeployment -CreateProject`/`-ProjectName` and the whole
  `allowProjectManagement` handling behind them - but with no control to set them, that
  code was unreachable. Nothing errored; the option simply was not there, which is the
  worst kind of regression because there is nothing to debug.

  The Add tab now has the checkbox plus a project name field, which prefills to
  `<resource>-project` and is disabled until the box is ticked.

- **"Project can only be created under AIServices kind account with
  allowProjectManagement set to true" on an EXISTING resource.** Because the checkbox
  was gone, the code that turns that flag on could never run - so resources created
  through this tool still have it false, and no amount of redeploying fixed it.

  The edit dialog now has an **Enable projects** button next to Save tags, and the
  Details block states plainly whether projects are enabled and what kind the account
  is. The button runs in the background like the other slow operations, and disables
  itself once the flag is on.

### Added
- `Enable-FoundryProjectManagement` - one implementation, used by both the deploy path
  and the new button. It checks the account kind first (the flag will not help on a
  non-AIServices account, and saying so beats a generic ARM rejection), PATCHes, then
  **polls until Azure actually reports the flag true**. ARM returns 200 on the PATCH well
  before the property flips, and reporting success on the 200 is precisely how this
  resurfaced later as the confusing project error. Audited, honours `-WhatIf` and the
  read-only brake.
- Eight engine tests for it, including the lagging-property case: the stub accepts the
  PATCH but only reports true after two further reads, so a version that trusts the 200
  fails.
- A static check that every parameter of `New-FoundryDeployment` is actually reachable
  from the Add tab. Removing the `CreateProject` line from `$deployArgs` fails the build.
  This is the check that would have caught the missing checkbox.


## 1.0.6 - keys work across subscriptions

### Note
`Get-FoundrySubscriptionContext` sits on the hot path of every deployment and calls
`Set-AzContext`, which cannot be exercised without a real Azure session. Its decision
logic is covered against a stub - no switch when the subscription already matches, one
switch when it does not, a throw when the switch lands on a different subscription than
asked for, and a readable error when the account has no access - but the live
`Set-AzContext` call itself is unverified. The Add tab is worth a deliberate test.

### Fixed
- **"The resource group cannot be found" when reading or rotating a key, on a resource
  the grid had just listed.** Diagnosed correctly by the user: the context was on a
  different subscription.

  `Get-FoundryAccountKey` and `New-FoundryApiKey` were the only two operations that
  identified the account by `-ResourceGroupName` + `-Name`. Those Az cmdlets resolve the
  subscription from the *context*, not from the row - and this tool inventories every
  subscription in the tenant, so the row being edited is regularly somewhere else. Being
  Owner made no difference: Azure was looking in the wrong subscription.

  Both now go through ARM on the account's full resource id
  (`{accountId}/listKeys`, `{accountId}/regenerateKey`), which carries its own
  subscription and cannot drift. Everything else - capacity, tags, delete, role
  assignments - was already addressed by resource id or scope, which is why only the
  keys failed.

- **Deploying into a subscription other than the context's would have created the
  resource group and the account in the wrong one.** `New-FoundryDeployment` accepted a
  `-SubscriptionId` and then called `Get-AzResourceGroup` / `New-AzCognitiveServicesAccount`,
  which ignore it. It now binds the context with the new
  `Get-FoundrySubscriptionContext` first, and fails loudly if it cannot.

- The edit dialog showed an empty masked box whether the key was empty or unreadable.
  It now says "Reading key..." while loading and gives the actual Azure error if it
  fails, instead of a generic "check permissions".

### Added
- `Get-FoundrySubscriptionContext` - returns a context bound to a given subscription,
  verifies the switch took effect, and explains the failure if the account has no access.
- A subscription-safety check in `Tests/Test-Static.ps1`: any Az call that identifies its
  target by name and resource group, rather than by resource id or scope, fails the
  build. This is the check that would have caught it.
- Nine engine tests covering the key path, run against a stubbed tenant whose rows are
  deliberately in a *different* subscription than the context - so a regression to the
  context-relative form fails immediately. The stub refuses any key call whose URL has
  no subscription in it.


## 1.0.5 - the edit dialog no longer freezes

### Fixed
- **The edit dialog locked up the moment it opened.** `Add_Shown` called
  `Get-FoundryAccountKey` and `Get-FoundryRoleAssignment` directly, on the UI thread.
  `Get-AzRoleAssignment` resolves every principal through Microsoft Graph and routinely
  takes tens of seconds - minutes on a large tenant - and for all that time the window
  was painted but frozen, with an empty API key box and an empty Access grid. Exactly
  what the screenshot showed.

  Both reads now run in a background runspace polled by a timer, the same way the tenant
  scan on the Manage tab already worked. The dialog paints immediately, shows
  "(loading...)", reports what it is doing in the footer, disables the action buttons
  while busy, and can be closed at any point - closing cancels the work instead of
  waiting for it. A 180-second deadline turns a hung Graph call into a message with a
  Reload button rather than a permanent freeze.

  A failed key read no longer abandons the role read, or the reverse: having rights to
  one but not the other is the common case, so each is reported separately.

- **Grant role** made two Graph calls (`Get-AzADUser` twice, then the assignment) on the
  UI thread. It is now two background phases with the confirmation prompt in between.
- Rotating a key re-read the keys from Azure afterwards. `New-FoundryApiKey` already
  returns both, so the box is refreshed from its return value.
- Re-enabling the buttons after an operation ignored read-only mode, which could hand
  back a write button the brake was holding down.

### Added
- `Tests/Test-DialogJobs.ps1` - 21 tests that execute the actual background job bodies.
  They are found in the GUI source by their `($Context, $Arguments, $Sync)` signature,
  so a body added later is picked up without editing the test, and they contain no
  WinForms, so they run anywhere. Covers the happy path, key-fails-roles-succeed,
  roles-fail-key-succeeds, both-fail, UPN resolution, object-id passthrough and an
  unresolvable principal.
- A UI-thread check in `Tests/Test-Static.ps1`: any Azure call reachable from a WinForms
  handler that is not inside a background body fails the build unless it is on an
  explicit exception list, where each entry carries the reason it is safe. This is the
  check that would have caught the freeze.


## 1.0.4 - every WinForms name checked against the real API

### Fixed
- **`$grid.BorderStyle = 'SingleBorder'`** - `SingleBorder` belongs to the
  `DataGridView*BorderStyle` enums, not to `System.Windows.Forms.BorderStyle`, whose only
  members are `None`, `FixedSingle` and `Fixed3D`. The grid now uses `FixedSingle`.
  A wrong enum name is invisible until the line executes on a machine with a screen,
  which is why it reached a user.

### Added
- `Tests/Test-WinFormsApi.ps1` - validates every WinForms name the GUI uses, without
  running the GUI. It infers the type of each variable assigned from `New-Object` (or
  from the `New-Foundry*` factories), follows property chains and inheritance, then
  checks that every property exists, every string assigned to an enum property is a
  member of that enum (respecting `[Flags]`, so `'Top,Right'` is accepted), and every
  `[System.Windows.Forms.X]::Member` reference resolves. Current sweep: 287 assignments
  and 134 static references, all verified.

  On Windows it reflects over the real assemblies. Elsewhere it uses
  `Tests/winforms-api.json`, a committed metadata snapshot, so it runs on a Linux agent
  too. A line may opt out with a trailing `# api-check: ignore` comment - used for the
  one deliberate feature probe (`TextBox.PlaceholderText` exists on .NET Core WinForms
  but not on the .NET Framework build that Windows PowerShell 5.1 uses, so it is set
  inside try/catch).


## 1.0.3 - the GUI functions actually exist

### Fixed
- **"The term 'Initialize-FoundryUi' is not recognized."** `Import-FoundryGui`
  dot-sourced `Gui/*.ps1` from inside a function. In PowerShell that puts the loaded
  functions into the FUNCTION'S scope, where they are destroyed the instant it returns -
  so the loader reported success and left `Show-FoundryAdmin` unable to call a single
  GUI function. It now snapshots the function table, dot-sources, promotes every newly
  defined function into module scope with `Set-Item Function:script:`, and verifies all
  16 against the module scope itself rather than its own. Module scope is also where
  they have to be for WinForms event handlers, which resolve names through the module
  scope chain at invocation time.
- `Get-RequiredProviderField` was called on the deployment-failure path and never
  defined anywhere. A rejected deployment would have replaced Azure's error with
  "the term is not recognized". Implemented: parses the ARM error, names the
  `modelProviderData` fields that are missing, returns nothing for unrelated failures,
  and never throws from inside an error path.

### Added
- `Tests/Test-Static.ps1` - 12 checks that run with no Windows, no Azure and no WinForms:
  every file parses, every command resolves, every parameter exists, the GUI required
  list matches the GUI files, the GUI is not eagerly dot-sourced, and the manifest
  exports match `Export-ModuleMember` and are all defined. Both bugs above are caught by
  it. Wired into CI.


## 1.0.2 - the launcher actually launches

### Fixed
- **`.\Start-FoundryAdmin.ps1` appeared to do nothing.** The launcher detected a
  non-STA apartment (PowerShell 7 is MTA), spawned a replacement process and then
  `exit 0`-ed itself. If the child failed for any reason - `pwsh` not on PATH, `-STA`
  rejected, a window closing before the error could be read - both windows were gone and
  the user saw a flash and nothing else. The relaunch is now opt-in via `-ForceSTA`,
  targets the running host by full path instead of a bare command name, adds `-NoExit`
  so the child window stays open, passes `-NoRelaunch` to prevent a loop, and falls back
  to continuing in the current window if `Start-Process` throws. MTA is now a warning:
  the window, tabs and dialogs all work there, and clipboard copy already falls back to
  `Set-Clipboard`.
- The window could open *behind* the console that started it. It now flashes `TopMost`
  and activates itself on `Shown`.
- `Read-Host` prompts crashed in non-interactive hosts. The launcher detects that and
  skips the pauses instead of throwing.
- Files extracted from a downloaded `.zip` kept their `Zone.Identifier` mark, which can
  break `Import-Module` in a way that looks like a silent failure. The launcher now
  detects and unblocks them.
- The manifest-import fallback swallowed the manifest's own error message. It is now
  shown as a warning before the `.psm1` fallback is attempted.

### Added
- `-ForceSTA`, `-NoRelaunch`. `-SkipModuleCheck` is now announced when used.
- `-Diagnose` additionally reports execution policy, apartment state, and whether the
  four GUI files load - the last stage that could previously fail without explanation.
- `FoundryAdmin.cmd` resolves `powershell.exe` by absolute path, falls back to `pwsh`,
  and always pauses so nothing scrolls away.

## 1.0.1 - entry point

### Added
- `Start-FoundryAdmin.ps1` and `FoundryAdmin.cmd`. The module had no runnable entry
  point: `Public\Show-FoundryAdmin.ps1` only defines a function.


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
