param([string]$Query)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$MpvPath   = 'C:\Program Files\MPV Player\mpv.exe'
$YtdlpPath = 'C:\Users\Usuario\AppData\Local\Microsoft\WinGet\Packages\yt-dlp.yt-dlp_Microsoft.Winget.Source_8wekyb3d8bbwe\yt-dlp.exe'
if (-not (Test-Path $YtdlpPath)) { $c = Get-Command yt-dlp -ErrorAction SilentlyContinue; if ($c) { $YtdlpPath = $c.Source } }
if (-not (Test-Path $MpvPath)) {
    [System.Windows.Forms.MessageBox]::Show('Nao encontrei o mpv. Instale com: winget install shinchiro.mpv', 'beleleutify') | Out-Null
    return
}

$script:MpvPath   = $MpvPath
$script:YtdlpPath = $YtdlpPath
$script:pipe      = "beleleutify-gui-$PID"
$script:mpvProc   = $null
$script:ids       = @()
$script:titles    = @()
$script:durs      = @()
$script:qTitles   = @()
$script:searchProc = $null
$script:searchTmp  = $null
$script:autoplay   = $false
$script:radio      = $false
$script:radioProc  = $null
$script:radioTmp   = $null
$script:radioBase  = ''
$script:startIdx   = -1
$script:nowIdx     = -1
$script:frac       = 0.0

# ---------- cores e fontes ----------
$bg     = [Drawing.Color]::FromArgb(18, 18, 18)
$panel  = [Drawing.Color]::FromArgb(40, 40, 40)
$rowSel = [Drawing.Color]::FromArgb(48, 48, 52)
$bar    = [Drawing.Color]::FromArgb(24, 24, 24)
$fg     = [Drawing.Color]::FromArgb(235, 235, 235)
$muted  = [Drawing.Color]::FromArgb(160, 160, 165)
$green  = [Drawing.Color]::FromArgb(30, 215, 96)
$font   = New-Object Drawing.Font('Segoe UI', 10)
$fRow   = New-Object Drawing.Font('Segoe UI', 10.5)
$fLogo  = New-Object Drawing.Font('Segoe UI', 17, [Drawing.FontStyle]::Bold)
$fNow   = New-Object Drawing.Font('Segoe UI', 12, [Drawing.FontStyle]::Bold)
$fSym   = New-Object Drawing.Font('Segoe UI Symbol', 14)
$brBg    = New-Object Drawing.SolidBrush $bg
$brSel   = New-Object Drawing.SolidBrush $rowSel
$brFg    = New-Object Drawing.SolidBrush $fg
$brMuted = New-Object Drawing.SolidBrush $muted
$brGreen = New-Object Drawing.SolidBrush $green
$brTrack = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(80, 80, 84))
$GLYPH_PREV = [string][char]0x23EE; $GLYPH_NEXT = [string][char]0x23ED
$GLYPH_PLAY = [string][char]0x25B6; $GLYPH_PAUSE = [string][char]0x23F8
$GLYPH_NOTE = [string][char]0x266B

function Fmt-Time($s) { '{0}:{1:00}' -f [int][math]::Floor($s / 60), [int]($s % 60) }

function Set-RoundRegion($ctl, $radius) {
    $w = $ctl.Width; $h = $ctl.Height; $d = $radius * 2
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    $p.AddArc(0, 0, $d, $d, 180, 90); $p.AddArc($w - $d, 0, $d, $d, 270, 90)
    $p.AddArc($w - $d, $h - $d, $d, $d, 0, 90); $p.AddArc(0, $h - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    $ctl.Region = New-Object Drawing.Region $p
}

function Set-DoubleBuffered($ctl) {
    $f = [Reflection.BindingFlags]::NonPublic -bor [Reflection.BindingFlags]::Instance
    $pi = $ctl.GetType().GetProperty('DoubleBuffered', $f)
    if ($pi) { $pi.SetValue($ctl, $true, $null) }
}

# ---------- helpers do mpv ----------
function Ensure-Mpv {
    if ($script:mpvProc -and -not $script:mpvProc.HasExited) { return }
    $a = @(
        '--no-config', '--idle=yes', '--no-video', '--force-window=no', '--no-terminal',
        '--ytdl-format=bestaudio/best', "--script-opts=ytdl_hook-ytdl_path=$script:YtdlpPath",
        '--ytdl-raw-options=js-runtimes=node', "--input-ipc-server=\\.\pipe\$script:pipe",
        "--volume=$($vol.Value)"
    )
    $script:mpvProc = Start-Process $script:MpvPath -ArgumentList $a -PassThru -WindowStyle Hidden
}

function Send-Mpv($json) {
    if (-not $script:mpvProc -or $script:mpvProc.HasExited) { return }
    if (-not $json.EndsWith("`n")) { $json += "`n" }
    try {
        $p = New-Object IO.Pipes.NamedPipeClientStream('.', $script:pipe, 'InOut')
        $p.Connect(600)
        $w = New-Object IO.StreamWriter($p); $w.AutoFlush = $true
        $w.Write($json)
        $p.Dispose()
    } catch {}
}

function Query-Mpv {
    if (-not $script:mpvProc -or $script:mpvProc.HasExited) { return $null }
    try {
        $p = New-Object IO.Pipes.NamedPipeClientStream('.', $script:pipe, 'InOut')
        $p.Connect(400)
        $w = New-Object IO.StreamWriter($p); $w.AutoFlush = $true
        $r = New-Object IO.StreamReader($p)
        $w.Write('{"command":["get_property","playlist-pos"],"request_id":1}' + "`n")
        $w.Write('{"command":["get_property","time-pos"],"request_id":2}' + "`n")
        $w.Write('{"command":["get_property","duration"],"request_id":3}' + "`n")
        $w.Write('{"command":["get_property","pause"],"request_id":4}' + "`n")
        $res = @{}
        for ($i = 0; $i -lt 20; $i++) {
            $line = $r.ReadLine()
            if ($null -eq $line) { break }
            if ($line -match '"request_id":(\d)') {
                $id = [int]$Matches[1]
                if ($line -match '"data":([^,}]+)') { $res[$id] = $Matches[1] }
                if ($id -eq 4) { break }
            }
        }
        $p.Dispose()
        return $res
    } catch { return $null }
}

function Play-Index($i) {
    if ($i -lt 0 -or $i -ge $script:ids.Count) { return }
    Ensure-Mpv
    $script:startIdx = $i
    if ($script:radio) {
        $script:qTitles = @($script:titles[$i])
        Send-Mpv ('{"command":["loadfile","https://www.youtube.com/watch?v=' + $script:ids[$i] + '","replace"]}' + "`n" + '{"command":["set_property","pause",false]}' + "`n")
        $status.Text = 'Montando radio (buscando parecidas)...'
        Start-Radio $script:ids[$i]
        return
    }
    $qi = @($script:ids[$i..($script:ids.Count - 1)])
    $script:qTitles = @($script:titles[$i..($script:titles.Count - 1)])
    $sb = New-Object Text.StringBuilder
    for ($k = 0; $k -lt $qi.Count; $k++) {
        $mode = if ($k -eq 0) { 'replace' } else { 'append' }
        [void]$sb.Append('{"command":["loadfile","https://www.youtube.com/watch?v=' + $qi[$k] + '","' + $mode + '"]}' + "`n")
    }
    [void]$sb.Append('{"command":["set_property","pause",false]}' + "`n")
    Send-Mpv $sb.ToString()
    $status.Text = 'Carregando...'
}

function Start-Radio($id) {
    if ($script:radioProc) { try { $script:radioProc.Kill() } catch {}; if ($script:radioTmp) { Remove-Item $script:radioTmp -ErrorAction SilentlyContinue } }
    $script:radioBase = $id
    $script:radioTmp = [IO.Path]::GetTempFileName()
    $a = @(
        '--ignore-config', '--flat-playlist', '--playlist-end', '40', '--no-warnings',
        '--js-runtimes', 'node', '--print', '%(id)s|||%(duration_string|)s|||%(title)s',
        '--', "https://www.youtube.com/watch?v=$id&list=RD$id"
    )
    $script:radioProc = Start-Process $script:YtdlpPath -ArgumentList $a -PassThru -WindowStyle Hidden -RedirectStandardOutput $script:radioTmp
}

function Finish-Radio {
    $txt = ''
    try { $txt = [IO.File]::ReadAllText($script:radioTmp, [Text.Encoding]::UTF8) } catch {}
    Remove-Item $script:radioTmp -ErrorAction SilentlyContinue
    $script:radioProc = $null
    $sb = New-Object Text.StringBuilder
    $added = 0
    foreach ($line in ($txt -split "`r?`n")) {
        if (-not $line) { continue }
        $parts = $line -split '\|\|\|', 3
        if ($parts.Count -lt 3) { continue }
        $rid = $parts[0]
        if ($rid.Length -ne 11 -or $rid -notmatch '^[A-Za-z0-9_-]{11}$') { continue }
        if ($rid -eq $script:radioBase) { continue }
        [void]$sb.Append('{"command":["loadfile","https://www.youtube.com/watch?v=' + $rid + '","append"]}' + "`n")
        $script:qTitles += $parts[2]
        $added++
    }
    if ($added) { Send-Mpv $sb.ToString() }
}

# ---------- janela ----------
$form = New-Object Windows.Forms.Form
$form.Text = 'beleleutify'
$form.ClientSize = New-Object Drawing.Size(640, 620)
$form.MinimumSize = New-Object Drawing.Size(560, 460)
$form.BackColor = $bg; $form.ForeColor = $fg; $form.Font = $font
$form.StartPosition = 'CenterScreen'
try { $form.Icon = [Drawing.Icon]::ExtractAssociatedIcon($script:MpvPath) } catch {}

# --- topo: logo + busca ---
$top = New-Object Windows.Forms.Panel
$top.Dock = 'Top'; $top.Height = 72
Set-DoubleBuffered $top
$top.Add_Paint({
    $g = $_.Graphics
    $rc = New-Object Drawing.Rectangle(0, 0, $top.Width, $top.Height)
    $gb = New-Object Drawing.Drawing2D.LinearGradientBrush($rc, [Drawing.Color]::FromArgb(22, 92, 52), $bg, 90.0)
    $g.FillRectangle($gb, $rc); $gb.Dispose()
})
$logo = New-Object Windows.Forms.Label
$logo.Text = $GLYPH_NOTE + ' beleleutify'
$logo.Font = $fLogo; $logo.ForeColor = $green; $logo.BackColor = [Drawing.Color]::Transparent
$logo.AutoSize = $true; $logo.Location = New-Object Drawing.Point(14, 16)
$top.Controls.Add($logo)

$wrap = New-Object Windows.Forms.Panel
$wrap.BackColor = $panel; $wrap.Height = 38; $wrap.Anchor = 'Top,Left,Right'
$wrap.Location = New-Object Drawing.Point(200, 17)
$box = New-Object Windows.Forms.TextBox
$box.BorderStyle = 'None'; $box.BackColor = $panel; $box.ForeColor = $fg
$box.Font = New-Object Drawing.Font('Segoe UI', 11)
$box.Location = New-Object Drawing.Point(14, 8)
$wrap.Controls.Add($box)
$top.Controls.Add($wrap)

$btnBuscar = New-Object Windows.Forms.Button
$btnBuscar.Text = 'Buscar'
$btnBuscar.Size = New-Object Drawing.Size(84, 38)
$btnBuscar.FlatStyle = 'Flat'; $btnBuscar.FlatAppearance.BorderSize = 0
$btnBuscar.BackColor = $green; $btnBuscar.ForeColor = [Drawing.Color]::Black
$btnBuscar.Font = New-Object Drawing.Font('Segoe UI', 10, [Drawing.FontStyle]::Bold)
$btnBuscar.Anchor = 'Top,Right'; $btnBuscar.Cursor = 'Hand'
$top.Controls.Add($btnBuscar)

$layoutTop = {
    $w = $top.ClientSize.Width
    $btnBuscar.Location = New-Object Drawing.Point(($w - 98), 17)
    $wrap.Width = [Math]::Max(120, $w - 200 - 108)
    $box.Width = $wrap.Width - 28
    Set-RoundRegion $wrap 19
    Set-RoundRegion $btnBuscar 19
}
$top.Add_Resize($layoutTop)

# --- rodape: player ---
$bp = New-Object Windows.Forms.Panel
$bp.Dock = 'Bottom'; $bp.Height = 128; $bp.BackColor = $bar

$status = New-Object Windows.Forms.Label
$status.Text = 'Busque uma musica ou cole um link do YouTube.'
$status.Font = $fNow; $status.ForeColor = $fg; $status.BackColor = $bar
$status.AutoEllipsis = $true; $status.Location = New-Object Drawing.Point(16, 10)
$status.Size = New-Object Drawing.Size(600, 26)
$bp.Controls.Add($status)

$prog = New-Object Windows.Forms.Panel
$prog.Height = 14; $prog.Location = New-Object Drawing.Point(16, 42); $prog.BackColor = $bar
$prog.Cursor = 'Hand'
Set-DoubleBuffered $prog
$prog.Add_Paint({
    $g = $_.Graphics
    $g.SmoothingMode = 'AntiAlias'
    $g.FillRectangle($brTrack, 0, 5, $prog.Width, 4)
    $fw = [int]($prog.Width * $script:frac)
    if ($fw -gt 0) { $g.FillRectangle($brGreen, 0, 5, $fw, 4); $g.FillEllipse($brFg, [Math]::Max(0, $fw - 6), 1, 12, 12) }
})
$prog.Add_MouseDown({
    if ($script:qTitles.Count) {
        $pct = [int](100 * [Math]::Min(1.0, [Math]::Max(0.0, $_.X / [double]$prog.Width)))
        Send-Mpv ('{"command":["seek",' + $pct + ',"absolute-percent"]}')
    }
})
$bp.Controls.Add($prog)

$tl = New-Object Windows.Forms.Label
$tl.Text = '0:00'; $tl.ForeColor = $muted; $tl.BackColor = $bar; $tl.Size = New-Object Drawing.Size(60, 18)
$tl.Font = New-Object Drawing.Font('Segoe UI', 8.5); $tl.Location = New-Object Drawing.Point(16, 58)
$bp.Controls.Add($tl)
$tr = New-Object Windows.Forms.Label
$tr.Text = '0:00'; $tr.ForeColor = $muted; $tr.BackColor = $bar; $tr.Size = New-Object Drawing.Size(60, 18)
$tr.Font = New-Object Drawing.Font('Segoe UI', 8.5); $tr.TextAlign = 'TopRight'
$bp.Controls.Add($tr)

function New-RoundBtn($text, $size, $back, $fore) {
    $b = New-Object Windows.Forms.Button
    $b.Text = $text; $b.Font = $fSym
    $b.Size = New-Object Drawing.Size($size, $size)
    $b.FlatStyle = 'Flat'; $b.FlatAppearance.BorderSize = 0
    $b.BackColor = $back; $b.ForeColor = $fore; $b.Cursor = 'Hand'
    $b.UseCompatibleTextRendering = $false
    Set-RoundRegion $b ($size / 2)
    $bp.Controls.Add($b)
    return $b
}
$btnPrev  = New-RoundBtn $GLYPH_PREV 38 $bar $fg
$btnPause = New-RoundBtn $GLYPH_PLAY 46 $fg ([Drawing.Color]::Black)
$btnNext  = New-RoundBtn $GLYPH_NEXT 38 $bar $fg
$btnPrev.FlatAppearance.MouseOverBackColor = $panel
$btnNext.FlatAppearance.MouseOverBackColor = $panel

$chkRadio = New-Object Windows.Forms.CheckBox
$chkRadio.Text = 'Radio'; $chkRadio.Appearance = 'Button'; $chkRadio.TextAlign = 'MiddleCenter'
$chkRadio.FlatStyle = 'Flat'; $chkRadio.FlatAppearance.BorderSize = 0
$chkRadio.FlatAppearance.CheckedBackColor = $green
$chkRadio.BackColor = $panel; $chkRadio.ForeColor = $fg; $chkRadio.Cursor = 'Hand'
$chkRadio.Font = New-Object Drawing.Font('Segoe UI', 9.5, [Drawing.FontStyle]::Bold)
$chkRadio.Size = New-Object Drawing.Size(80, 30)
$chkRadio.Add_CheckedChanged({
    $script:radio = $chkRadio.Checked
    $chkRadio.ForeColor = if ($chkRadio.Checked) { [Drawing.Color]::Black } else { $fg }
})
$bp.Controls.Add($chkRadio)

$volLbl = New-Object Windows.Forms.Label
$volLbl.Text = 'Vol'; $volLbl.ForeColor = $muted; $volLbl.BackColor = $bar; $volLbl.AutoSize = $true
$bp.Controls.Add($volLbl)
$vol = New-Object Windows.Forms.TrackBar
$vol.Minimum = 0; $vol.Maximum = 100; $vol.Value = 70; $vol.TickStyle = 'None'
$vol.BackColor = $bar; $vol.Size = New-Object Drawing.Size(130, 30)
$bp.Controls.Add($vol)

$layoutBottom = {
    $w = $bp.ClientSize.Width
    $status.Width = $w - 32
    $prog.Width = $w - 32
    $tr.Location = New-Object Drawing.Point(($w - 76), 58)
    $cx = [int]($w / 2)
    $btnPause.Location = New-Object Drawing.Point(($cx - 23), 76)
    $btnPrev.Location  = New-Object Drawing.Point(($cx - 23 - 16 - 38), 80)
    $btnNext.Location  = New-Object Drawing.Point(($cx + 23 + 16), 80)
    $chkRadio.Location = New-Object Drawing.Point(16, 84)
    $vol.Location = New-Object Drawing.Point(($w - 146), 82)
    $volLbl.Location = New-Object Drawing.Point(($w - 176), 88)
    Set-RoundRegion $chkRadio 15
}
$bp.Add_Resize($layoutBottom)

# --- lista de resultados ---
$wrapList = New-Object Windows.Forms.Panel
$wrapList.Dock = 'Fill'; $wrapList.Padding = New-Object Windows.Forms.Padding(12, 6, 12, 8)
$list = New-Object Windows.Forms.ListBox
$list.Dock = 'Fill'; $list.BackColor = $bg; $list.ForeColor = $fg; $list.BorderStyle = 'None'
$list.DrawMode = 'OwnerDrawFixed'; $list.ItemHeight = 44; $list.IntegralHeight = $false
Set-DoubleBuffered $list
$wrapList.Controls.Add($list)

$hint = New-Object Windows.Forms.Label
$hint.Text = ($GLYPH_NOTE + "`r`n`r`nDigite o nome de uma musica`r`nou cole um link / playlist do YouTube")
$hint.TextAlign = 'MiddleCenter'; $hint.ForeColor = $muted; $hint.BackColor = $bg
$hint.Font = New-Object Drawing.Font('Segoe UI', 12)
$hint.Dock = 'Fill'
$wrapList.Controls.Add($hint)
$hint.BringToFront()

$sfTitle = New-Object Drawing.StringFormat
$sfTitle.Trimming = 'EllipsisCharacter'; $sfTitle.FormatFlags = 'NoWrap'; $sfTitle.LineAlignment = 'Center'
$sfDur = New-Object Drawing.StringFormat
$sfDur.Alignment = 'Far'; $sfDur.LineAlignment = 'Center'
$sfNum = New-Object Drawing.StringFormat
$sfNum.Alignment = 'Center'; $sfNum.LineAlignment = 'Center'

$list.Add_DrawItem({
    $e = $_
    if ($e.Index -lt 0 -or $e.Index -ge $script:titles.Count) { return }
    $g = $e.Graphics; $r = $e.Bounds
    $g.TextRenderingHint = [Drawing.Text.TextRenderingHint]::ClearTypeGridFit
    $sel = ($e.State -band [Windows.Forms.DrawItemState]::Selected) -ne 0
    $playing = ($e.Index -eq $script:nowIdx)
    $g.FillRectangle($(if ($sel) { $brSel } else { $brBg }), $r)
    if ($playing) { $g.FillRectangle($brGreen, $r.X, $r.Y + 6, 3, $r.Height - 12) }
    $tb = if ($playing) { $brGreen } else { $brFg }
    $nb = if ($playing) { $brGreen } else { $brMuted }
    $num = if ($playing) { $GLYPH_NOTE } else { [string]($e.Index + 1) }
    $rx = [single]($r.X + 8);  $ry = [single]$r.Y;  $rh = [single]$r.Height
    $g.DrawString($num, $fRow, $nb, (New-Object Drawing.RectangleF($rx, $ry, 34, $rh)), $sfNum)
    $tx = [single]($r.X + 48); $tw = [single]($r.Width - 132)
    $g.DrawString([string]$script:titles[$e.Index], $fRow, $tb, (New-Object Drawing.RectangleF($tx, $ry, $tw, $rh)), $sfTitle)
    $d = if ($e.Index -lt $script:durs.Count) { [string]$script:durs[$e.Index] } else { '' }
    $dx = [single]($r.Right - 78)
    $g.DrawString($d, $fRow, $brMuted, (New-Object Drawing.RectangleF($dx, $ry, 70, $rh)), $sfDur)
})

$form.Controls.Add($wrapList)
$form.Controls.Add($bp)
$form.Controls.Add($top)
$wrapList.BringToFront()
& $layoutTop; & $layoutBottom

# ---------- busca ----------
$doSearch = {
    if ($script:searchProc) { return }
    $q = ($box.Text).Trim() -replace '["\\]', ''
    if (-not $q) { return }
    $list.Items.Clear()
    $link = $q -match '^https?://'
    $script:lastQuery = $q; $script:lastLink = $link
    $target = if ($link) { $q } else { 'ytsearch30:' + $q }
    $end = if ($link) { 100 } else { 30 }
    $script:searchTmp = [IO.Path]::GetTempFileName()
    $args = @(
        '--ignore-config', '--flat-playlist', '--playlist-end', "$end", '--encoding', 'utf-8',
        '--no-warnings', '--js-runtimes', 'node', '--print', '%(id)s|||%(duration_string|)s|||%(title)s',
        '--', $target
    )
    $script:searchProc = Start-Process $script:YtdlpPath -ArgumentList $args -PassThru -WindowStyle Hidden -RedirectStandardOutput $script:searchTmp
    $btnBuscar.Enabled = $false
    $hint.Text = 'Buscando...'; $hint.Visible = $true
    $status.Text = 'Buscando...'
}

function Finish-Search {
    $txt = ''
    try { $txt = [IO.File]::ReadAllText($script:searchTmp, [Text.Encoding]::UTF8) } catch {}
    Remove-Item $script:searchTmp -ErrorAction SilentlyContinue
    $script:searchProc = $null
    $ids = @(); $titles = @(); $durs = @()
    $rows = @(); $n = 0
    function Norm($s) { (($s.ToLower().Normalize([Text.NormalizationForm]::FormD)) -replace '\p{Mn}', '') }
    $qw = @(((Norm $script:lastQuery) -split '\W+') | Where-Object { $_ })
    foreach ($line in ($txt -split "`r?`n")) {
        if (-not $line) { continue }
        $parts = $line -split '\|\|\|', 3
        if ($parts.Count -lt 3) { continue }
        $id = $parts[0]
        if ($id.Length -ne 11 -or $id -notmatch '^[A-Za-z0-9_-]{11}$') { continue }
        $n++
        $score = -$n * 0.1                      # mantem a ordem do YouTube como desempate
        if (-not $script:lastLink) {
            $t = Norm $parts[2]
            foreach ($w in $qw) { if ($t.Contains($w)) { $score += 3 } }
            if ($t -match 'official audio|audio oficial|official video|clipe oficial|- topic') { $score += 2 }
            foreach ($bad in 'ao vivo','live','cover','reaction','react','karaoke','podcast','tutorial','remix','instrumental','tiny desk','entrevista','como tocar','aula') {
                if ($t.Contains($bad) -and -not ($qw -contains $bad)) { $score -= 4 }
            }
            $p = @($parts[1] -split ':')       # duracao: >=10 min ou >=1h perde pontos; <1 min tambem
            if ($p.Count -ge 3) { $score -= 5 }
            elseif ($p.Count -eq 2 -and [int]$p[0] -ge 10) { $score -= 5 }
            elseif ($p.Count -eq 1 -and $parts[1]) { $score -= 3 }
        }
        $rows += [pscustomobject]@{ Id = $id; Title = $parts[2]; Dur = $parts[1]; Score = $score }
    }
    if (-not $script:lastLink) { $rows = @($rows | Sort-Object Score -Descending) }
    foreach ($r in $rows) {
        $ids += $r.Id
        $titles += $r.Title
        $durs += $r.Dur
        [void]$list.Items.Add($r.Title)
    }
    $script:ids = $ids; $script:titles = $titles; $script:durs = $durs
    $script:nowIdx = -1; $script:startIdx = -1
    $btnBuscar.Enabled = $true
    if ($ids.Count) {
        $hint.Visible = $false
        $list.SelectedIndex = 0
        $status.Text = 'De dois cliques numa musica para tocar.'
        if ($script:autoplay) { $script:autoplay = $false; Play-Index 0 }
    } else {
        $hint.Text = "Nada encontrado.`r`nConfira a internet ou tente outra busca."; $hint.Visible = $true
        $status.Text = 'Nada encontrado.'
    }
}

# ---------- eventos ----------
$btnBuscar.Add_Click($doSearch)
$box.Add_KeyDown({ if ($_.KeyCode -eq 'Enter') { $_.SuppressKeyPress = $true; & $doSearch } })
$list.Add_DoubleClick({ Play-Index $list.SelectedIndex })
$list.Add_KeyDown({ if ($_.KeyCode -eq 'Enter') { $_.SuppressKeyPress = $true; Play-Index $list.SelectedIndex } })
$btnPrev.Add_Click({ Send-Mpv '{"command":["playlist-prev"]}' })
$btnPause.Add_Click({ Send-Mpv '{"command":["cycle","pause"]}' })
$btnNext.Add_Click({ Send-Mpv '{"command":["playlist-next"]}' })
$vol.Add_Scroll({ Send-Mpv ('{"command":["set_property","volume",' + $vol.Value + ']}') })

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 500
$timer.Add_Tick({
    if ($script:searchProc -and $script:searchProc.HasExited) { Finish-Search; return }
    if ($script:searchProc) { return }
    if ($script:radioProc -and $script:radioProc.HasExited) { Finish-Radio }
    $st = Query-Mpv
    if ($null -eq $st) { return }
    $pos = if ($st.ContainsKey(1) -and $st[1] -match '^\d') { [int]$st[1] } else { -1 }
    if ($pos -ge 0 -and $pos -lt $script:qTitles.Count) {
        $t = if ($st.ContainsKey(2) -and $st[2] -ne 'null') { [int][double]$st[2] } else { -1 }
        $d = if ($st.ContainsKey(3) -and $st[3] -ne 'null') { [int][double]$st[3] } else { 0 }
        $paused = $st.ContainsKey(4) -and $st[4] -match 'true'
        $new = if ($script:radio -or $script:qTitles.Count -eq 1) { if ($pos -eq 0) { $script:startIdx } else { -1 } } else { $script:startIdx + $pos }
        if ($new -ne $script:nowIdx) { $script:nowIdx = $new; $list.Invalidate() }
        $btnPause.Text = if ($paused) { $GLYPH_PLAY } else { $GLYPH_PAUSE }
        if ($t -lt 0) {
            $status.Text = 'Carregando: ' + $script:qTitles[$pos]
            $script:frac = 0.0; $tl.Text = '0:00'; $tr.Text = '0:00'
        } else {
            $status.Text = [string]$script:qTitles[$pos]
            $tl.Text = Fmt-Time $t; $tr.Text = Fmt-Time $d
            $script:frac = if ($d -gt 0) { [Math]::Min(1.0, $t / [double]$d) } else { 0.0 }
        }
        $prog.Invalidate()
    } elseif ($script:qTitles.Count -and $pos -lt 0) {
        $status.Text = 'Fim da lista.'
        $script:qTitles = @(); $script:frac = 0.0; $script:nowIdx = -1
        $btnPause.Text = $GLYPH_PLAY; $tl.Text = '0:00'; $tr.Text = '0:00'
        $prog.Invalidate(); $list.Invalidate()
    }
})

$form.Add_Shown({
    $box.Focus()
    $timer.Start()
    if ($Query) { $box.Text = $Query; $script:autoplay = $true; & $doSearch }
})
$form.Add_FormClosing({
    $timer.Stop()
    if ($script:mpvProc -and -not $script:mpvProc.HasExited) { try { $script:mpvProc.Kill() } catch {} }
    if ($script:searchProc) { try { $script:searchProc.Kill() } catch {} }
    if ($script:searchTmp) { Remove-Item $script:searchTmp -ErrorAction SilentlyContinue }
    if ($script:radioProc) { try { $script:radioProc.Kill() } catch {} }
    if ($script:radioTmp) { Remove-Item $script:radioTmp -ErrorAction SilentlyContinue }
})

[void]$form.ShowDialog()
