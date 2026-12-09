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
$script:qTitles   = @()
$script:searchProc = $null
$script:searchTmp  = $null
$script:autoplay   = $false
$script:radio      = $false
$script:radioProc  = $null
$script:radioTmp   = $null
$script:radioBase  = ''

# ---------- cores ----------
$bg     = [Drawing.Color]::FromArgb(24, 24, 27)
$panel  = [Drawing.Color]::FromArgb(39, 39, 42)
$fg     = [Drawing.Color]::FromArgb(228, 228, 231)
$accent = [Drawing.Color]::FromArgb(220, 38, 38)
$font   = New-Object Drawing.Font('Segoe UI', 10)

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
    if ($added) { Send-Mpv $sb.ToString(); $status.Text = "Radio: +$added parecidas na fila." }
}

# ---------- janela ----------
$form = New-Object Windows.Forms.Form
$form.Text = 'beleleutify'
$form.ClientSize = New-Object Drawing.Size(560, 480)
$form.MinimumSize = New-Object Drawing.Size(460, 380)
$form.BackColor = $bg; $form.ForeColor = $fg; $form.Font = $font
$form.StartPosition = 'CenterScreen'
$cw = $form.ClientSize.Width; $ch = $form.ClientSize.Height

$box = New-Object Windows.Forms.TextBox
$box.Location = New-Object Drawing.Point(12, 12)
$box.Size = New-Object Drawing.Size(($cw - 104), 26)
$box.BackColor = $panel; $box.ForeColor = $fg; $box.BorderStyle = 'FixedSingle'
$box.Anchor = 'Top,Left,Right'
$form.Controls.Add($box)

$btnBuscar = New-Object Windows.Forms.Button
$btnBuscar.Text = 'Buscar'
$btnBuscar.Location = New-Object Drawing.Point(($cw - 84), 11)
$btnBuscar.Size = New-Object Drawing.Size(72, 28)
$btnBuscar.FlatStyle = 'Flat'; $btnBuscar.FlatAppearance.BorderSize = 0
$btnBuscar.BackColor = $accent; $btnBuscar.ForeColor = [Drawing.Color]::White
$btnBuscar.Anchor = 'Top,Right'
$form.Controls.Add($btnBuscar)

$list = New-Object Windows.Forms.ListBox
$list.Location = New-Object Drawing.Point(12, 48)
$list.Size = New-Object Drawing.Size(($cw - 24), ($ch - 144))
$list.BackColor = $panel; $list.ForeColor = $fg; $list.BorderStyle = 'None'
$list.IntegralHeight = $false; $list.ItemHeight = 24
$list.Anchor = 'Top,Bottom,Left,Right'
$form.Controls.Add($list)

$status = New-Object Windows.Forms.Label
$status.Text = 'Digite uma musica ou cole um link do YouTube.'
$status.Location = New-Object Drawing.Point(12, ($ch - 90))
$status.Size = New-Object Drawing.Size(($cw - 24), 20)
$status.AutoEllipsis = $true
$status.Anchor = 'Bottom,Left,Right'
$form.Controls.Add($status)

function New-Btn($text, $x) {
    $b = New-Object Windows.Forms.Button
    $b.Text = $text
    $b.Location = New-Object Drawing.Point($x, ($ch - 62))
    $b.Size = New-Object Drawing.Size(72, 28)
    $b.FlatStyle = 'Flat'; $b.FlatAppearance.BorderSize = 0
    $b.BackColor = $panel; $b.ForeColor = $fg
    $b.Anchor = 'Bottom,Left'
    $form.Controls.Add($b)
    return $b
}
$btnPrev  = New-Btn 'Anterior' 12
$btnPause = New-Btn 'Pausar' 90
$btnNext  = New-Btn 'Proxima' 168

$chkRadio = New-Object Windows.Forms.CheckBox
$chkRadio.Text = 'Radio'
$chkRadio.Location = New-Object Drawing.Point(248, ($ch - 60))
$chkRadio.Size = New-Object Drawing.Size(64, 24)
$chkRadio.ForeColor = $fg; $chkRadio.BackColor = $bg; $chkRadio.FlatStyle = 'Flat'
$chkRadio.Anchor = 'Bottom,Left'
$chkRadio.Add_CheckedChanged({ $script:radio = $chkRadio.Checked })
$form.Controls.Add($chkRadio)

$vol = New-Object Windows.Forms.TrackBar
$vol.Minimum = 0; $vol.Maximum = 100; $vol.Value = 70; $vol.TickStyle = 'None'
$vol.Location = New-Object Drawing.Point(318, ($ch - 64))
$vol.Size = New-Object Drawing.Size(($cw - 330), 30)
$vol.Anchor = 'Bottom,Left,Right'
$form.Controls.Add($vol)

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
    $status.Text = 'Buscando...'
}

function Finish-Search {
    $txt = ''
    try { $txt = [IO.File]::ReadAllText($script:searchTmp, [Text.Encoding]::UTF8) } catch {}
    Remove-Item $script:searchTmp -ErrorAction SilentlyContinue
    $script:searchProc = $null
    $ids = @(); $titles = @()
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
        $disp = if ($r.Dur) { "$($r.Title)  ($($r.Dur))" } else { $r.Title }
        [void]$list.Items.Add($disp)
    }
    $script:ids = $ids; $script:titles = $titles
    $btnBuscar.Enabled = $true
    if ($ids.Count) {
        $list.SelectedIndex = 0
        $status.Text = 'De dois cliques numa musica para tocar.'
        if ($script:autoplay) { $script:autoplay = $false; Play-Index 0 }
    } else {
        $status.Text = 'Nada encontrado. Confira a internet ou tente outra busca.'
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
        if ($t -lt 0) {
            $status.Text = 'Carregando: ' + $script:qTitles[$pos]
        } else {
            $state = if ($paused) { '[pausado]' } else { 'Tocando' }
            $status.Text = ('{0} {1}:{2:00} / {3}:{4:00}  {5}' -f $state, [int]($t / 60), ($t % 60), [int]($d / 60), ($d % 60), $script:qTitles[$pos])
        }
    } elseif ($script:qTitles.Count -and $pos -lt 0) {
        $status.Text = 'Fim da lista.'
        $script:qTitles = @()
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
