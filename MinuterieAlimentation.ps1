#Requires -Version 5.1
<#
.SYNOPSIS
    Minuterie d'alimentation : met le PC en veille, en veille prolongée ou l'éteint
    après un délai réglable ou à une heure précise.

.NOTES
    Lancement sans console (c'est ce que fait le raccourci) :
      powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "MinuterieAlimentation.ps1"

    - Les derniers réglages sont mémorisés dans %APPDATA%\MinuterieAlimentation\settings.json.
    - Tant qu'une minuterie tourne, le PC est empêché de se mettre en veille tout seul
      (l'écran peut toujours s'éteindre), pour que l'action ait lieu à l'heure prévue.
    - Une minute avant l'action, la fenêtre repasse au premier plan pour pouvoir annuler.
    - Une seule instance : relancer l'application réaffiche la minuterie en cours.
      Fermer la fenêtre pendant un compte à rebours la cache sans annuler
      (pour quitter : clic droit sur l'icône de notification > Quitter).
#>

Add-Type -AssemblyName System.Windows.Forms, System.Drawing

Add-Type -Namespace MinuterieAlim -Name Native -MemberDefinition @'
[DllImport("user32.dll")]
public static extern bool SetProcessDPIAware();

[DllImport("powrprof.dll")]
[return: MarshalAs(UnmanagedType.U1)]
public static extern bool IsPwrHibernateAllowed();

[DllImport("kernel32.dll")]
public static extern uint SetThreadExecutionState(uint esFlags);

[DllImport("shell32.dll", CharSet = CharSet.Unicode)]
public static extern uint ExtractIconEx(string file, int index, IntPtr[] large, IntPtr[] small, uint count);

[DllImport("user32.dll")]
public static extern bool AllowSetForegroundWindow(int processId);
'@

# ------------------------------------------------------------------ instance unique
# Si l'application tourne déjà (éventuellement cachée dans la zone de notification),
# on lui demande de s'afficher, avec la minuterie en cours, au lieu d'en ouvrir une seconde.
$createdNew  = $false
$Mutex       = [System.Threading.Mutex]::new($true, 'Local\MinuterieAlimentation', [ref]$createdNew)
$ShowRequest = [System.Threading.EventWaitHandle]::new($false, 'AutoReset', 'Local\MinuterieAlimentation.Afficher')
if (-not $createdNew) {
    [void][MinuterieAlim.Native]::AllowSetForegroundWindow(-1)   # ASFW_ANY : l'autre instance peut passer devant
    [void]$ShowRequest.Set()
    return
}

[void][MinuterieAlim.Native]::SetProcessDPIAware()
[System.Windows.Forms.Application]::EnableVisualStyles()
try { [System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false) } catch { }

# ------------------------------------------------------------------ constantes
$AppTitle      = "Minuterie d'alimentation"
$WarnSeconds   = 60                       # la fenêtre revient au premier plan à T-60 s
$ES_CONTINUOUS = [uint32]2147483648       # 0x80000000
$ES_KEEP_AWAKE = [uint32]2147483649       # ES_CONTINUOUS | ES_SYSTEM_REQUIRED
$SettingsFile  = Join-Path $env:APPDATA 'MinuterieAlimentation\settings.json'

$Actions = @{
    sleep     = @{ Name = 'mise en veille';   Soon = 'imminente' }
    hibernate = @{ Name = 'veille prolongée'; Soon = 'imminente' }
    shutdown  = @{ Name = 'arrêt';            Soon = 'imminent' }
}

$ColorWarn  = [System.Drawing.Color]::FromArgb(157, 93, 0)
$ColorError = [System.Drawing.Color]::Firebrick
$ColorMuted = [System.Drawing.SystemColors]::GrayText
$ColorText  = [System.Drawing.SystemColors]::ControlText

$g = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
$Scale = $g.DpiX / 96
$g.Dispose()

$FontUi     = New-Object System.Drawing.Font('Segoe UI', 10)
$FontSmall  = New-Object System.Drawing.Font('Segoe UI', 9)
$FontHeader = New-Object System.Drawing.Font('Segoe UI Semibold', 10)
$FontBig    = New-Object System.Drawing.Font('Segoe UI Semilight', 32)

$script:Run = $null        # minuterie en cours : @{ Action; Force; Target; Total; Warned }
$script:TrayHintShown = $false
$script:Quitting = $false  # vrai quand l'utilisateur quitte explicitement (menu de l'icône)

# ------------------------------------------------------------------ utilitaires
function Px([int]$n) { [int][math]::Round($n * $Scale) }

function New-Pad([int]$l, [int]$t = $l, [int]$r = $l, [int]$b = $t) {
    New-Object System.Windows.Forms.Padding((Px $l), (Px $t), (Px $r), (Px $b))
}

function New-Control([string]$type, [hashtable]$props = @{}) {
    $c = New-Object "System.Windows.Forms.$type"
    foreach ($k in $props.Keys) { $c.$k = $props[$k] }
    $c
}

function New-Flow {
    New-Control FlowLayoutPanel @{
        FlowDirection = 'LeftToRight'; WrapContents = $false
        AutoSize = $true; AutoSizeMode = 'GrowAndShrink'; Margin = (New-Pad 0)
    }
}

function Get-ShellIcon([int]$index) {
    $large = New-Object IntPtr[] 1
    $small = New-Object IntPtr[] 1
    $n = [MinuterieAlim.Native]::ExtractIconEx("$env:SystemRoot\System32\shell32.dll", $index, $large, $small, 1)
    if ($n -eq 0 -or $large[0] -eq [IntPtr]::Zero) { return $null }
    [System.Drawing.Icon]::FromHandle($large[0])
}

function ConvertTo-Capitalized([string]$s) { $s.Substring(0, 1).ToUpper() + $s.Substring(1) }

function Format-Duration([double]$seconds) {
    $s = [int][math]::Max(0, [math]::Ceiling($seconds))
    '{0:00}:{1:00}:{2:00}' -f [math]::Floor($s / 3600), [math]::Floor(($s % 3600) / 60), ($s % 60)
}

function Format-When([datetime]$t) {
    $hm = $t.ToString('HH:mm')
    switch (($t.Date - (Get-Date).Date).Days) {
        0       { "à $hm" }
        1       { "demain à $hm" }
        default { "le $($t.ToString('dd/MM')) à $hm" }
    }
}

function Format-Preset([int]$minutes) {
    $h = [math]::Floor($minutes / 60); $m = $minutes % 60
    if ($h -eq 0) { "$m min" } elseif ($m -eq 0) { "$h h" } else { "$h h $m" }
}

function Test-Hibernate { [MinuterieAlim.Native]::IsPwrHibernateAllowed() }

# ------------------------------------------------------------------ réglages
function Read-Settings {
    $s = [pscustomobject]@{ Action = 'sleep'; Mode = 'in'; Hours = 0; Minutes = 30; At = '23:00'; Force = $false }
    if (Test-Path $SettingsFile) {
        try {
            $saved = Get-Content $SettingsFile -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $saved.PSObject.Properties) {
                if ($s.PSObject.Properties[$p.Name]) { $s.($p.Name) = $p.Value }
            }
        } catch { }
    }
    $s
}

function Save-Settings {
    $s = [ordered]@{
        Action  = Get-SelectedAction
        Mode    = if ($rbAt.Checked) { 'at' } else { 'in' }
        Hours   = [int]$nudH.Value
        Minutes = [int]$nudM.Value
        At      = $dtpAt.Value.ToString('HH:mm')
        Force   = $chkForce.Checked
    }
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path $SettingsFile) | Out-Null
        $s | ConvertTo-Json | Set-Content -Path $SettingsFile -Encoding UTF8
    } catch { }
}

# ------------------------------------------------------------------ interface
$form = New-Control Form @{
    Text = $AppTitle; Font = $FontUi
    FormBorderStyle = 'FixedSingle'; MaximizeBox = $false; StartPosition = 'CenterScreen'
    AutoSize = $true; AutoSizeMode = 'GrowAndShrink'
    Padding = (New-Pad 16 6 16 14); BackColor = [System.Drawing.SystemColors]::Window
}
$AppIcon = Get-ShellIcon 27   # icône « arrêt » de Windows
if ($AppIcon) { $form.Icon = $AppIcon }

$tip = New-Object System.Windows.Forms.ToolTip
$root = New-Control TableLayoutPanel @{ ColumnCount = 1; AutoSize = $true; AutoSizeMode = 'GrowAndShrink'; Dock = 'Fill' }
$form.Controls.Add($root)

function New-Header([string]$text) {
    New-Control Label @{ Text = $text; AutoSize = $true; Font = $FontHeader; Margin = (New-Pad 0 10 0 4) }
}

# --- Action
$root.Controls.Add((New-Header 'Action'))

$flowRadios = New-Flow
$rbSleep = New-Control RadioButton @{ Text = 'Veille';           AutoSize = $true; Margin = (New-Pad 0 0 16 0) }
$rbHib   = New-Control RadioButton @{ Text = 'Veille prolongée'; AutoSize = $true; Margin = (New-Pad 0 0 16 0) }
$rbShut  = New-Control RadioButton @{ Text = 'Arrêt';            AutoSize = $true; Margin = (New-Pad 0) }
$flowRadios.Controls.AddRange(@($rbSleep, $rbHib, $rbShut))
$root.Controls.Add($flowRadios)

$chkForce = New-Control CheckBox @{ Text = 'Forcer la fermeture des applications'; AutoSize = $true; Margin = (New-Pad 0 4 0 0) }
$tip.SetToolTip($chkForce, "Pour l'arrêt uniquement.`nCoché : les applications sont fermées de force (documents non enregistrés perdus).`nDécoché : une application avec un document ouvert peut bloquer l'arrêt.")
$root.Controls.Add($chkForce)

$flowHib = New-Flow
$flowHib.Margin = New-Pad 0 4 0 0
$lblHib = New-Control Label     @{ Text = '⚠ Veille prolongée désactivée sur ce PC.'; AutoSize = $true; Font = $FontSmall; ForeColor = $ColorWarn; Margin = (New-Pad 0) }
$lnkHib = New-Control LinkLabel @{ Text = 'Activer (admin)…'; AutoSize = $true; Font = $FontSmall; Margin = (New-Pad 4 0 0 0) }
$tip.SetToolTip($lnkHib, 'Exécute « powercfg /hibernate on » (demande les droits administrateur).')
$flowHib.Controls.AddRange(@($lblHib, $lnkHib))
$root.Controls.Add($flowHib)

# --- Quand
$root.Controls.Add((New-Header 'Quand'))

$tblWhen = New-Control TableLayoutPanel @{ ColumnCount = 5; RowCount = 2; AutoSize = $true; AutoSizeMode = 'GrowAndShrink'; Margin = (New-Pad 0) }
$rbIn  = New-Control RadioButton    @{ Text = 'Dans'; AutoSize = $true; Anchor = 'Left' }
$nudH  = New-Control NumericUpDown  @{ Minimum = 0; Maximum = 99; Width = (Px 56); TextAlign = 'Right'; Anchor = 'Left' }
$lblH  = New-Control Label          @{ Text = 'h'; AutoSize = $true; Anchor = 'Left' }
$nudM  = New-Control NumericUpDown  @{ Minimum = 0; Maximum = 59; Width = (Px 56); TextAlign = 'Right'; Anchor = 'Left' }
$lblM  = New-Control Label          @{ Text = 'min'; AutoSize = $true; Anchor = 'Left' }
$rbAt  = New-Control RadioButton    @{ Text = 'À'; AutoSize = $true; Anchor = 'Left' }
$dtpAt = New-Control DateTimePicker @{ Format = 'Custom'; CustomFormat = 'HH:mm'; ShowUpDown = $true; Width = (Px 80); Anchor = 'Left' }
$tip.SetToolTip($dtpAt, "Heure de déclenchement (si elle est déjà passée aujourd'hui : demain).")
$tblWhen.Controls.Add($rbIn, 0, 0)
$tblWhen.Controls.Add($nudH, 1, 0)
$tblWhen.Controls.Add($lblH, 2, 0)
$tblWhen.Controls.Add($nudM, 3, 0)
$tblWhen.Controls.Add($lblM, 4, 0)
$tblWhen.Controls.Add($rbAt, 0, 1)
$tblWhen.Controls.Add($dtpAt, 1, 1)
$tblWhen.SetColumnSpan($dtpAt, 4)
$root.Controls.Add($tblWhen)

$flowPresets = New-Flow
$flowPresets.Margin = New-Pad 0 6 0 0
$presetButtons = foreach ($m in 15, 30, 45, 60, 90, 120) {
    $b = New-Control Button @{
        Text = (Format-Preset $m); Tag = $m; Font = $FontSmall
        AutoSize = $true; AutoSizeMode = 'GrowAndShrink'; Padding = (New-Pad 6 2); Margin = (New-Pad 0 0 6 0)
    }
    $b.Add_Click({ param($s, $e) Set-Preset ([int]$s.Tag) })
    $flowPresets.Controls.Add($b)
    $b
}
$root.Controls.Add($flowPresets)

# --- Compte à rebours
$sep = New-Control Label @{ AutoSize = $false; Height = 1; BackColor = [System.Drawing.SystemColors]::ControlLight; Anchor = 'Left, Right'; Margin = (New-Pad 0 14 0 0) }
$root.Controls.Add($sep)

$lblCountdown = New-Control Label @{ Text = '00:00:00'; AutoSize = $true; Font = $FontBig; Anchor = 'None'; Margin = (New-Pad 0 6 0 0) }
$lblStatus    = New-Control Label @{ AutoSize = $true; Anchor = 'None'; ForeColor = $ColorMuted; Margin = (New-Pad 0) }
$lblNotice    = New-Control Label @{ AutoSize = $true; Anchor = 'None'; Font = $FontSmall; Visible = $false; Margin = (New-Pad 0 4 0 0) }
$progress     = New-Control ProgressBar @{ Maximum = 1000; Height = (Px 6); Anchor = 'Left, Right'; Margin = (New-Pad 0 10 0 12) }
$root.Controls.AddRange(@($lblCountdown, $lblStatus, $lblNotice, $progress))

# Les messages longs passent à la ligne au lieu d'élargir la fenêtre
$wrapSize = New-Object System.Drawing.Size($flowPresets.PreferredSize.Width, 0)
foreach ($l in $lblStatus, $lblNotice) { $l.MaximumSize = $wrapSize; $l.TextAlign = 'MiddleCenter' }

$flowButtons = New-Flow
$flowButtons.Anchor = 'None'
$btnStart  = New-Control Button @{ Text = 'Démarrer'; AutoSize = $true; Size = (New-Object System.Drawing.Size((Px 104), (Px 32))); Margin = (New-Pad 0 0 8 0) }
$btnMore   = New-Control Button @{ Text = '+15 min';  AutoSize = $true; Size = (New-Object System.Drawing.Size((Px 80), (Px 32)));  Margin = (New-Pad 0 0 8 0) }
$btnCancel = New-Control Button @{ Text = 'Annuler';  AutoSize = $true; Size = (New-Object System.Drawing.Size((Px 104), (Px 32))); Margin = (New-Pad 0) }
$tip.SetToolTip($btnMore, 'Repousser la minuterie de 15 minutes')
$flowButtons.Controls.AddRange(@($btnStart, $btnMore, $btnCancel))
$root.Controls.Add($flowButtons)

$form.AcceptButton = $btnStart
$form.CancelButton = $btnCancel   # Échap = annuler la minuterie

# --- Icône de notification (visible pendant le compte à rebours)
$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = if ($AppIcon) { $AppIcon } else { [System.Drawing.SystemIcons]::Application }
$tray.Text = $AppTitle
$trayMenu = New-Object System.Windows.Forms.ContextMenuStrip
[void]$trayMenu.Items.Add('Afficher', $null, [EventHandler]{ Show-MainWindow })
[void]$trayMenu.Items.Add('+15 min', $null, [EventHandler]{ Add-Delay 15 })
[void]$trayMenu.Items.Add('Annuler la minuterie', $null, [EventHandler]{ Stop-Countdown; Set-Notice 'Minuterie annulée.' })
[void]$trayMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
[void]$trayMenu.Items.Add('Quitter', $null, [EventHandler]{ Exit-App })
$tray.ContextMenuStrip = $trayMenu
$tray.Add_MouseClick({ param($s, $e) if ($e.Button -eq 'Left') { Show-MainWindow } })

$inputs = @($rbSleep, $rbShut, $rbIn, $rbAt, $nudH, $nudM, $dtpAt) + $presetButtons

# ------------------------------------------------------------------ logique
function Get-SelectedAction {
    if ($rbHib.Checked) { 'hibernate' } elseif ($rbShut.Checked) { 'shutdown' } else { 'sleep' }
}

function Get-PlannedTarget {
    $now = Get-Date
    if ($rbAt.Checked) {
        $t = $now.Date.AddHours($dtpAt.Value.Hour).AddMinutes($dtpAt.Value.Minute)
        if ($t -le $now) { $t = $t.AddDays(1) }
        return $t
    }
    $now.AddHours([int]$nudH.Value).AddMinutes([int]$nudM.Value)
}

function Set-Notice([string]$text, [System.Drawing.Color]$color = $ColorMuted) {
    $lblNotice.Text = $text
    $lblNotice.ForeColor = $color
    $lblNotice.Visible = [bool]$text
}

function Set-Preset([int]$minutes) {
    $rbIn.Checked = $true
    $nudH.Value = [math]::Floor($minutes / 60)
    $nudM.Value = $minutes % 60
}

function Set-Inputs([bool]$on) {
    foreach ($c in $inputs) { $c.Enabled = $on }
    $rbHib.Enabled    = $on -and (Test-Hibernate)
    $chkForce.Enabled = $on -and $rbShut.Checked
    $lnkHib.Enabled   = $on
    $btnStart.Enabled = $on
    $btnMore.Enabled   = -not $on
    $btnCancel.Enabled = -not $on
}

function Update-HibernateUi {
    $ok = Test-Hibernate
    $flowHib.Visible = -not $ok
    $rbHib.Enabled = $ok -and -not $script:Run
    if (-not $ok -and $rbHib.Checked) { $rbSleep.Checked = $true }
}

function Update-Idle {
    $t = Get-PlannedTarget
    $sec = ($t - (Get-Date)).TotalSeconds
    $lblCountdown.Text = Format-Duration $sec
    $lblCountdown.ForeColor = $ColorMuted
    $lblStatus.ForeColor = $ColorMuted
    $lblStatus.Text = if ($sec -lt 1) { 'Réglez un délai supérieur à zéro.' }
                      else { "Si vous démarrez maintenant : $($Actions[(Get-SelectedAction)].Name) $(Format-When $t)" }
    $btnStart.Enabled = $sec -ge 1
    $progress.Value = 0
    $form.Text = $AppTitle
}

function Update-Running([double]$remaining) {
    $r = $script:Run
    $what = ConvertTo-Capitalized $Actions[$r.Action].Name
    $warn = $remaining -le $WarnSeconds
    $lblCountdown.Text = Format-Duration $remaining
    $lblCountdown.ForeColor = if ($warn) { $ColorError } else { $ColorText }
    $lblStatus.ForeColor = if ($warn) { $ColorError } else { $ColorText }
    $lblStatus.Text = if ($warn) { "$what $($Actions[$r.Action].Soon) — Annuler pour l'empêcher" } else { "Programmé : $(Get-RunDescription)" }
    $p = [int][math]::Round(1000 * (1 - $remaining / $r.Total))
    $progress.Value = [math]::Min(1000, [math]::Max(0, $p))
    $form.Text = "$(Format-Duration $remaining) – $what"
    $trayText = "$what dans $(Format-Duration $remaining)"
    $tray.Text = $trayText.Substring(0, [math]::Min(63, $trayText.Length))
}

function Start-Countdown {
    $action = Get-SelectedAction
    if ($action -eq 'hibernate' -and -not (Test-Hibernate)) { Update-HibernateUi; return }
    $target = Get-PlannedTarget
    $total = ($target - (Get-Date)).TotalSeconds
    if ($total -lt 1) { return }

    $script:Run = [pscustomobject]@{
        Action = $action; Force = ($action -eq 'shutdown' -and $chkForce.Checked)
        Target = $target; Total = $total; Warned = ($total -le $WarnSeconds)
    }
    Save-Settings
    Set-Notice ''
    Set-Inputs $false
    [void][MinuterieAlim.Native]::SetThreadExecutionState($ES_KEEP_AWAKE)
    $tray.Visible = $true
    Update-Running $total
}

function Stop-Countdown {
    $script:Run = $null
    [void][MinuterieAlim.Native]::SetThreadExecutionState($ES_CONTINUOUS)
    $tray.Visible = $false
    $form.TopMost = $false
    Set-Inputs $true
    Update-Idle
}

function Add-Delay([int]$minutes) {
    if (-not $script:Run) { return }
    $script:Run.Target = $script:Run.Target.AddMinutes($minutes)
    $script:Run.Total += $minutes * 60
    $script:Run.Warned = $false
    $form.TopMost = $false
    Update-Running ($script:Run.Target - (Get-Date)).TotalSeconds
}

function Get-RunDescription {
    "$($Actions[$script:Run.Action].Name) $(Format-When $script:Run.Target)"
}

function Show-MainWindow([switch]$OnTop) {
    $keepOnTop = $OnTop -or $form.TopMost
    $form.Show()
    if ($form.WindowState -eq 'Minimized') { $form.WindowState = 'Normal' }
    $form.TopMost = $true            # passe devant les autres fenêtres…
    $form.Activate()
    if (-not $keepOnTop) { $form.TopMost = $false }   # …sans y rester (sauf alerte T-60 s)
}

function Hide-ToTray([switch]$Always) {
    # Pendant un compte à rebours, la fenêtre se cache dans la zone de notification ;
    # la minuterie continue et se retrouve via l'icône ou en relançant l'application.
    $form.Hide()
    if ($Always -or -not $script:TrayHintShown) {
        $script:TrayHintShown = $true
        $tray.ShowBalloonTip(4000, $AppTitle,
            "Programmé : $(Get-RunDescription).`nLa minuterie continue en arrière-plan : cliquez sur l'icône pour l'afficher ou l'annuler.", 'Info')
    }
}

function Exit-App {
    if ($script:Run) {
        Show-MainWindow
        $answer = [System.Windows.Forms.MessageBox]::Show($form,
            "Quitter annule la minuterie ($(Get-RunDescription)).`nQuitter quand même ?",
            $AppTitle, 'YesNo', 'Question', 'Button2')
        if ($answer -ne 'Yes') { return }
    }
    $script:Quitting = $true
    $form.Close()
}

function Invoke-PowerAction([string]$action, [bool]$force) {
    $what = $Actions[$action].Name
    $at = Get-Date -Format 'HH:mm'
    $ok = $false
    switch ($action) {
        'sleep'     { $ok = [System.Windows.Forms.Application]::SetSuspendState('Suspend', $false, $false) }
        'hibernate' { $ok = [System.Windows.Forms.Application]::SetSuspendState('Hibernate', $false, $false) }
        'shutdown'  {
            $shutdownArgs = @('/s', '/t', '0')
            if ($force) { $shutdownArgs += '/f' }
            & "$env:SystemRoot\System32\shutdown.exe" @shutdownArgs 2>&1 | Out-Null
            $ok = ($LASTEXITCODE -eq 0)
        }
    }
    if ($ok) { Set-Notice "Dernière action : $what à $at." }
    else     { Set-Notice "Échec : $what impossible." $ColorError }
}

# ------------------------------------------------------------------ événements
$onChange = {
    $chkForce.Enabled = $rbShut.Checked -and -not $script:Run
    if (-not $script:Run) { Update-Idle }
}
foreach ($rb in $rbSleep, $rbHib, $rbShut, $rbIn, $rbAt) { $rb.Add_CheckedChanged($onChange) }
$nudH.Add_ValueChanged($onChange)
$nudM.Add_ValueChanged($onChange)
$dtpAt.Add_ValueChanged($onChange)
# Toucher un champ sélectionne le mode correspondant
$nudH.Add_Enter({ $rbIn.Checked = $true })
$nudM.Add_Enter({ $rbIn.Checked = $true })
$dtpAt.Add_Enter({ $rbAt.Checked = $true })

$btnStart.Add_Click({ Start-Countdown })
$btnMore.Add_Click({ Add-Delay 15 })
$btnCancel.Add_Click({
    if ($script:Run) { Stop-Countdown; Set-Notice 'Minuterie annulée.' }
})

$lnkHib.Add_LinkClicked({
    try {
        $p = Start-Process -FilePath powercfg.exe -ArgumentList '/hibernate', 'on' -Verb RunAs -WindowStyle Hidden -Wait -PassThru
    } catch {
        return   # élévation refusée
    }
    Update-HibernateUi
    if (Test-Hibernate) {
        $rbHib.Checked = $true
        Set-Notice 'Veille prolongée activée.'
    } else {
        Set-Notice "Impossible d'activer la veille prolongée (code $($p.ExitCode))." $ColorError
    }
})

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 250
$timer.Add_Tick({
    # Une seconde instance a été lancée : on s'affiche (avec ce qui est programmé)
    if ($ShowRequest.WaitOne(0)) { Show-MainWindow }

    if (-not $script:Run) { Update-Idle; return }

    $remaining = ($script:Run.Target - (Get-Date)).TotalSeconds

    if ($remaining -lt -30) {
        # L'heure est passée pendant que le PC dormait (fermeture du capot, etc.) :
        # on ne déclenche pas l'action au réveil, ce serait une mauvaise surprise.
        Stop-Countdown
        Set-Notice "L'heure prévue est passée pendant que le PC était en veille : action annulée." $ColorWarn
        return
    }

    if ($remaining -le 0) {
        $r = $script:Run
        Stop-Countdown
        $form.Refresh()
        Invoke-PowerAction $r.Action $r.Force
        return
    }

    if (-not $script:Run.Warned -and $remaining -le $WarnSeconds) {
        $script:Run.Warned = $true
        Show-MainWindow -OnTop
        [System.Media.SystemSounds]::Exclamation.Play()
        $tray.ShowBalloonTip(5000, $AppTitle, "$(ConvertTo-Capitalized $Actions[$script:Run.Action].Name) dans 1 minute.", 'Warning')
    }

    Update-Running $remaining
})

$form.Add_Shown({ $form.Activate() })

$form.Add_Resize({
    if ($form.WindowState -eq 'Minimized' -and $script:Run) { Hide-ToTray }
})

$form.Add_FormClosing({
    param($s, $e)
    # Fermer la fenêtre pendant un compte à rebours ne l'annule pas : elle passe en arrière-plan.
    # Pour quitter vraiment : clic droit sur l'icône > Quitter.
    if ($script:Run -and $e.CloseReason -eq 'UserClosing' -and -not $script:Quitting) {
        $e.Cancel = $true
        Hide-ToTray -Always
        return
    }
    $timer.Stop()
    Save-Settings
    [void][MinuterieAlim.Native]::SetThreadExecutionState($ES_CONTINUOUS)
    $tray.Visible = $false
    $tray.Dispose()
})

# ------------------------------------------------------------------ état initial
$cfg = Read-Settings
switch ($cfg.Action) {
    'hibernate' { $rbHib.Checked = $true }
    'shutdown'  { $rbShut.Checked = $true }
    default     { $rbSleep.Checked = $true }
}
$nudH.Value = [math]::Min(99, [math]::Max(0, [int]$cfg.Hours))
$nudM.Value = [math]::Min(59, [math]::Max(0, [int]$cfg.Minutes))
try { $dtpAt.Value = [datetime]::Today.Add([timespan]::Parse([string]$cfg.At)) } catch { $dtpAt.Value = [datetime]::Today.AddHours(23) }
if ($cfg.Mode -eq 'at') { $rbAt.Checked = $true } else { $rbIn.Checked = $true }
$chkForce.Checked = [bool]$cfg.Force

Set-Inputs $true
Update-HibernateUi
Update-Idle
$timer.Start()

[System.Windows.Forms.Application]::Run($form)

$Mutex.ReleaseMutex()
$Mutex.Dispose()
$ShowRequest.Dispose()
