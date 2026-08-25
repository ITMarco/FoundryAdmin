# =====================================================================================
#  Shared GUI chrome
#
#  DPI: forms use AutoScaleMode = Dpi with a 96-dpi baseline, and layout uses docking /
#  TableLayoutPanel rather than hard-coded pixel positions, so 125% and 150% scaling
#  (normal on enterprise laptops) do not shear the layout.
# =====================================================================================

Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
Add-Type -AssemblyName System.Drawing -ErrorAction Stop
# Needed for the typed delete confirmation (Interaction::InputBox). Type literals resolve
# lazily, so a missing assembly parses fine and only explodes when Delete is clicked.
Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction SilentlyContinue

$script:UiFont      = New-Object System.Drawing.Font('Segoe UI', 9)
$script:UiFontBold  = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
$script:UiFontTitle = New-Object System.Drawing.Font('Segoe UI', 12, [System.Drawing.FontStyle]::Bold)
$script:UiFontMono  = New-Object System.Drawing.Font('Consolas', 9.5)

# Risk colours. Deliberately readable on white and distinguishable without relying on hue
# alone - the Risk column also carries the word, so colour-blind users are not stranded.
$script:RiskColors = @{
    'Retired'  = [System.Drawing.Color]::FromArgb(140, 20, 20)
    'Critical' = [System.Drawing.Color]::FromArgb(179, 38, 30)
    'Warning'  = [System.Drawing.Color]::FromArgb(138, 97, 0)
    'Unknown'  = [System.Drawing.Color]::FromArgb(110, 110, 110)
    'OK'       = [System.Drawing.Color]::FromArgb(26, 107, 52)
}

function Initialize-FoundryUi {
    <# One-time WinForms setup. Safe to call more than once. #>
    [CmdletBinding()]
    param()
    try { [System.Windows.Forms.Application]::EnableVisualStyles() } catch { }
    try { [System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false) } catch { }
}

function New-FoundryForm {
    <# A form with DPI scaling configured before any control is added. #>
    [CmdletBinding()]
    param(
        [string]$Title,
        [int]$Width = 1200,
        [int]$Height = 760,
        [string]$StartPosition = 'CenterScreen'
    )

    $f = New-Object System.Windows.Forms.Form
    $f.Text = $Title
    $f.Font = $script:UiFont
    # Must be set before controls are added, or scaling is applied inconsistently.
    $f.AutoScaleDimensions = New-Object System.Drawing.SizeF(96, 96)
    $f.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Dpi
    $f.StartPosition = $StartPosition
    $f.ClientSize = New-Object System.Drawing.Size($Width, $Height)
    $f.MinimumSize = New-Object System.Drawing.Size(900, 600)
    $f
}

function New-FoundryButton {
    [CmdletBinding()]
    param(
        [string]$Text,
        [int]$Width = 110,
        [int]$Height = 28,
        [switch]$Primary
    )
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text
    $b.AutoSize = $false
    $b.Size = New-Object System.Drawing.Size($Width, $Height)
    $b.Margin = New-Object System.Windows.Forms.Padding(0, 0, 6, 0)
    if ($Primary) { $b.Font = $script:UiFontBold }
    $b
}

function New-FoundryLabel {
    [CmdletBinding()]
    param([string]$Text, [switch]$Bold, [switch]$Muted, [int]$Width = 0)
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $Text
    $l.AutoSize = ($Width -le 0)
    if ($Width -gt 0) { $l.Size = New-Object System.Drawing.Size($Width, 20) }
    $l.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $l.Margin = New-Object System.Windows.Forms.Padding(0, 6, 8, 0)
    if ($Bold)  { $l.Font = $script:UiFontBold }
    if ($Muted) { $l.ForeColor = [System.Drawing.Color]::DimGray }
    $l
}

function Copy-FoundryToClipboard {
    <#
    .SYNOPSIS
        Clipboard copy that survives PowerShell 7's MTA apartment.
    #>
    [CmdletBinding()]
    param([string]$Text, $Button)

    if ([string]::IsNullOrEmpty($Text)) { return }

    $ok = $false
    try { [System.Windows.Forms.Clipboard]::SetText($Text); $ok = $true }
    catch {
        try { Set-Clipboard -Value $Text -ErrorAction Stop; $ok = $true } catch { $ok = $false }
    }

    # Brief visual confirmation, then restore the caption.
    if ($Button -and $ok) {
        $original = $Button.Text
        $Button.Text = 'Copied'
        $t = New-Object System.Windows.Forms.Timer
        $t.Interval = 1100
        $t.Tag = @{ Button = $Button; Text = $original }
        $t.Add_Tick({
            $this.Tag.Button.Text = $this.Tag.Text
            $this.Stop(); $this.Dispose()
        })
        $t.Start()
    }
    $ok
}

function New-FoundryCopyRow {
    <#
    .SYNOPSIS
        Label + read-only textbox + Copy button, as one docked row.
    .DESCRIPTION
        Used for every endpoint and key in the edit dialog.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Parent,
        [string]$Label,
        [string]$Value = '',
        [int]$LabelWidth = 150,
        [switch]$Secret
    )

    $row = New-Object System.Windows.Forms.TableLayoutPanel
    $row.ColumnCount = 3
    $row.RowCount = 1
    $row.Dock = 'Top'
    $row.Height = 30
    $row.Margin = New-Object System.Windows.Forms.Padding(0)
    [void]$row.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, $LabelWidth)))
    [void]$row.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$row.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, 80)))

    $lbl = New-FoundryLabel -Text $Label
    $lbl.Anchor = 'Left'

    $txt = New-Object System.Windows.Forms.TextBox
    $txt.Text = $Value
    $txt.ReadOnly = $true
    $txt.Dock = 'Fill'
    $txt.BackColor = [System.Drawing.Color]::White
    if ($Secret) { $txt.UseSystemPasswordChar = $true }

    $btn = New-FoundryButton -Text 'Copy' -Width 72 -Height 24
    $btn.Anchor = 'Left'
    $btn.Tag = $txt
    $btn.Add_Click({ Copy-FoundryToClipboard -Text $this.Tag.Text -Button $this | Out-Null })

    $row.Controls.Add($lbl, 0, 0)
    $row.Controls.Add($txt, 1, 0)
    $row.Controls.Add($btn, 2, 0)

    # Docked children stack in reverse insertion order, so add last-to-first at the caller.
    $Parent.Controls.Add($row)

    [PSCustomObject]@{ Row = $row; TextBox = $txt; Button = $btn; Label = $lbl }
}

# =====================================================================================
#  Console log window
# =====================================================================================

$script:LogForm = $null
$script:LogBox = $null
$script:LogRendered = 0
$script:LogForceClose = $false

function Initialize-FoundryLogWindow {
    <#
    .SYNOPSIS
        Builds the black/green console window. Hidden until asked for.
    .DESCRIPTION
        The module's log BUFFER is the source of truth; this window renders it. That
        matters because RichTextBox.SelectionColor needs a window handle, so anything
        logged before the window is first shown would otherwise be lost.
    #>
    [CmdletBinding()]
    param($Owner)

    if ($script:LogForm) { return $script:LogForm }

    $f = New-Object System.Windows.Forms.Form
    $f.Text = 'FoundryAdmin - console log'
    $f.ClientSize = New-Object System.Drawing.Size(940, 520)
    $f.AutoScaleDimensions = New-Object System.Drawing.SizeF(96, 96)
    $f.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Dpi
    $f.StartPosition = 'Manual'
    $f.BackColor = [System.Drawing.Color]::Black
    $f.ShowInTaskbar = $false

    $box = New-Object System.Windows.Forms.RichTextBox
    $box.Dock = 'Fill'
    $box.BackColor = [System.Drawing.Color]::Black
    $box.ForeColor = [System.Drawing.Color]::FromArgb(0, 255, 90)
    $box.Font = $script:UiFontMono
    $box.ReadOnly = $true
    $box.BorderStyle = 'None'
    $box.DetectUrls = $false
    $f.Controls.Add($box)

    $panel = New-Object System.Windows.Forms.FlowLayoutPanel
    $panel.Dock = 'Bottom'
    $panel.Height = 38
    $panel.BackColor = [System.Drawing.Color]::Black
    $panel.Padding = New-Object System.Windows.Forms.Padding(8, 5, 0, 0)
    $f.Controls.Add($panel)

    function New-ConsoleButton {
        param([string]$Text)
        $b = New-Object System.Windows.Forms.Button
        $b.Text = $Text
        $b.Size = New-Object System.Drawing.Size(92, 26)
        $b.FlatStyle = 'Flat'
        $b.BackColor = [System.Drawing.Color]::FromArgb(22, 22, 22)
        $b.ForeColor = [System.Drawing.Color]::FromArgb(0, 255, 90)
        $b.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(0, 140, 50)
        $panel.Controls.Add($b)
        $b
    }

    $bClear = New-ConsoleButton -Text 'Clear view'
    $bCopy  = New-ConsoleButton -Text 'Copy all'
    $bSave  = New-ConsoleButton -Text 'Save...'
    $bOpen  = New-ConsoleButton -Text 'Log folder'
    $bHide  = New-ConsoleButton -Text 'Hide'

    $bClear.Add_Click({
        # Clears the VIEW only. The buffer and the log file are evidence and stay intact.
        $script:LogBox.Clear()
        $script:LogRendered = @(Get-FoundryLogBuffer).Count
    })
    $bCopy.Add_Click({
        $all = (@(Get-FoundryLogBuffer) | ForEach-Object {
            '{0}  [{1,-5}]  {2}' -f $_.Time.ToString('yyyy-MM-dd HH:mm:ss'), $_.Level, $_.Message
        }) -join [Environment]::NewLine
        Copy-FoundryToClipboard -Text $all -Button $this | Out-Null
    })
    $bSave.Add_Click({
        $dlg = New-Object System.Windows.Forms.SaveFileDialog
        $dlg.Filter = 'Log files (*.log)|*.log|All files (*.*)|*.*'
        $dlg.FileName = "foundryadmin-$([DateTime]::Now.ToString('yyyyMMdd-HHmmss')).log"
        if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            try {
                (@(Get-FoundryLogBuffer) | ForEach-Object {
                    '{0}  [{1,-5}]  {2}' -f $_.Time.ToString('yyyy-MM-dd HH:mm:ss'), $_.Level, $_.Message
                }) | Set-Content -LiteralPath $dlg.FileName -Encoding UTF8
            }
            catch {
                [System.Windows.Forms.MessageBox]::Show("$_", 'Could not save log',
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
            }
        }
    })
    $bOpen.Add_Click({
        $p = (Get-FoundryLogPath).Root
        if ($p -and (Test-Path -LiteralPath $p)) { Start-Process explorer.exe $p }
    })
    $bHide.Add_Click({ $script:LogForm.Hide() })

    # Closing hides rather than disposes, so it can be reopened all session.
    $f.Add_FormClosing({
        param($sender, $e)
        if (-not $script:LogForceClose) { $e.Cancel = $true; $script:LogForm.Hide() }
    })

    $script:LogForm = $f
    $script:LogBox = $box
    $f
}

function Sync-FoundryLogWindow {
    <# Renders any buffer entries not yet on screen. Cheap to call on a timer. #>
    [CmdletBinding()]
    param()

    if (-not $script:LogBox -or -not $script:LogBox.IsHandleCreated) { return }

    $buffer = @(Get-FoundryLogBuffer)
    if ($script:LogRendered -ge $buffer.Count) { return }

    # Bound the control on long sessions by deleting a character range - reassigning
    # .Lines would drop the trailing newline and flatten all the colour out of the RTF.
    if ($script:LogBox.Lines.Count -gt 4000) {
        $keepFrom = $script:LogBox.Lines.Count - 2000
        $cut = ($script:LogBox.Lines[0..($keepFrom - 1)] -join [Environment]::NewLine).Length + [Environment]::NewLine.Length
        if ($cut -gt 0 -and $cut -le $script:LogBox.TextLength) {
            $script:LogBox.Select(0, $cut)
            $script:LogBox.SelectedText = ''
        }
    }

    while ($script:LogRendered -lt $buffer.Count) {
        $e = $buffer[$script:LogRendered]
        $script:LogRendered++

        $color = switch ($e.Level) {
            'OK'    { [System.Drawing.Color]::FromArgb(80, 255, 120) }
            'WARN'  { [System.Drawing.Color]::FromArgb(255, 210, 60) }
            'ERROR' { [System.Drawing.Color]::FromArgb(255, 90, 90) }
            'STEP'  { [System.Drawing.Color]::FromArgb(120, 230, 255) }
            'DATA'  { [System.Drawing.Color]::FromArgb(170, 170, 170) }
            default { [System.Drawing.Color]::FromArgb(0, 255, 90) }
        }

        $line = '{0}  [{1,-5}]  {2}' -f $e.Time.ToString('HH:mm:ss'), $e.Level, $e.Message
        $script:LogBox.SelectionStart = $script:LogBox.TextLength
        $script:LogBox.SelectionLength = 0
        $script:LogBox.SelectionColor = $color
        $script:LogBox.AppendText($line + [Environment]::NewLine)
        $script:LogBox.SelectionColor = $script:LogBox.ForeColor
    }
    $script:LogBox.ScrollToCaret()
}

function Show-FoundryLogWindow {
    [CmdletBinding()]
    param($Owner, [switch]$Toggle)

    Initialize-FoundryLogWindow -Owner $Owner | Out-Null

    if ($Toggle -and $script:LogForm.Visible) {
        $script:LogForm.Hide()
        return $false
    }

    if ($Owner) {
        # Park beside the main window, nudged back on-screen if it would spill off.
        $screen = [System.Windows.Forms.Screen]::FromControl($Owner).WorkingArea
        $x = $Owner.Left + $Owner.Width + 8
        if (($x + $script:LogForm.Width) -gt ($screen.X + $screen.Width)) {
            $x = [Math]::Max($screen.X, $screen.X + $screen.Width - $script:LogForm.Width)
        }
        $script:LogForm.Location = New-Object System.Drawing.Point($x, $Owner.Top)
    }

    $script:LogForm.Show()
    Sync-FoundryLogWindow
    return $true
}

function Close-FoundryLogWindow {
    [CmdletBinding()]
    param()
    $script:LogForceClose = $true
    if ($script:LogForm) {
        try { $script:LogForm.Close(); $script:LogForm.Dispose() } catch { }
        $script:LogForm = $null; $script:LogBox = $null
    }
    # Reset for a second Show-FoundryAdmin in the same session: without this the next
    # console opens blank (stale render index) and the FormClosing guard no longer
    # cancels, so closing it disposes a form the next Show() would still try to use.
    $script:LogForceClose = $false
    $script:LogRendered = 0
}

# =====================================================================================
#  Background jobs
#
#  A tenant scan takes seconds to minutes. Running it on the UI thread greys the window
#  out as "Not Responding", so work runs in a runspace and the UI polls with a Timer.
#
#  The Az context must be passed EXPLICITLY into the runspace and threaded through every
#  cmdlet as -DefaultProfile: Az context is per-runspace, so a background runspace would
#  otherwise look signed out.
# =====================================================================================

function Start-FoundryUiJob {
    <#
    .SYNOPSIS
        Runs a scriptblock in a background runspace with the module loaded.
    .PARAMETER Body
        Receives ($Context, $Args, $Sync). Put results on $Sync.Result.
    .OUTPUTS
        Handle for Test-FoundryUiJob / Complete-FoundryUiJob.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][scriptblock]$Body,
        $Context,
        $Arguments,
        [Parameter(Mandatory = $true)][string]$ModulePath,
        # Pass $Host here for work that must be able to prompt. See the note below.
        $CallerHost,
        [ValidateSet('MTA', 'STA')][string]$Apartment = 'MTA'
    )

    $sync = [hashtable]::Synchronized(@{
        Status    = 'Starting...'
        Result    = $null
        Error     = $null
        Done      = $false
        Cancel    = (New-FoundryCancellation)
    })

    # A runspace created with no host gets a minimal one that THROWS on any attempt to
    # interact: "A command that prompts the user failed because the host program or the
    # command type does not support user interaction." Connect-AzAccount does interact,
    # so the sign-in job has to be handed the real host. Everything else is better off
    # without it - a background scan must never be able to block on a prompt.
    $rs = if ($CallerHost) {
        [runspacefactory]::CreateRunspace($CallerHost)
    } else {
        [runspacefactory]::CreateRunspace()
    }
    # WAM's account picker and the browser handoff both want a single-threaded apartment.
    $rs.ApartmentState = $Apartment
    $rs.ThreadOptions = 'ReuseThread'
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('Sync', $sync)

    $wrapper = {
        param($ModulePath, $Context, $Arguments, $BodyText)

        # A fresh runspace inherits none of the caller's preferences.
        $ErrorActionPreference = 'Stop'
        $ProgressPreference = 'SilentlyContinue'

        try {
            Import-Module $ModulePath -Force -ErrorAction Stop
            $body = [scriptblock]::Create($BodyText)
            $Sync.Result = & $body $Context $Arguments $Sync
        }
        catch {
            $Sync.Error = "$($_.Exception.Message)`r`n$($_.ScriptStackTrace)"
        }
        finally {
            $Sync.Done = $true
        }
    }

    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    $null = $ps.AddScript($wrapper.ToString()).
        AddArgument($ModulePath).
        AddArgument($Context).
        AddArgument($Arguments).
        AddArgument($Body.ToString())

    [PSCustomObject]@{
        Sync     = $sync
        Ps       = $ps
        Runspace = $rs
        Handle   = $ps.BeginInvoke()
    }
}

function Test-FoundryUiJob {
    [CmdletBinding()]
    param($Job)
    if ($null -eq $Job) { return $true }
    return [bool]$Job.Handle.IsCompleted
}

function Complete-FoundryUiJob {
    <# Collects the result and disposes the runspace. Safe to call once. #>
    [CmdletBinding()]
    param($Job)

    if ($null -eq $Job) { return $null }

    $result = $null
    $err = $null
    try {
        $null = $Job.Ps.EndInvoke($Job.Handle)
        $result = $Job.Sync.Result
        $err = $Job.Sync.Error
        if (-not $err -and $Job.Ps.Streams.Error.Count -gt 0 -and $null -eq $result) {
            $err = ($Job.Ps.Streams.Error | ForEach-Object { $_.ToString() }) -join "`r`n"
        }
    }
    catch { $err = "$($_.Exception.Message)" }
    finally {
        try { $Job.Ps.Dispose() } catch { }
        try { $Job.Runspace.Close(); $Job.Runspace.Dispose() } catch { }
    }

    [PSCustomObject]@{ Result = $result; Error = $err }
}
