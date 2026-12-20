# Token-Tacho fuer Claude Code und Codex (ChatGPT): immer sichtbares Overlay.
# Start:  pwsh -WindowStyle Hidden -File tacho.ps1
# Ziehen = verschieben, Mausrad = Groesse, Rechtsklick = Menue.
param(
    [string]$Root = $(if ($env:CLAUDE_CONFIG_DIR) { Join-Path $env:CLAUDE_CONFIG_DIR 'projects' } else { Join-Path $env:USERPROFILE '.claude\projects' }),
    [string]$CodexRoot = $(if ($env:CODEX_HOME) { Join-Path $env:CODEX_HOME 'sessions' } else { Join-Path $env:USERPROFILE '.codex\sessions' }),
    [string]$Snapshot,      # nur testen: PNG rendern und beenden
    [switch]$SelfTest       # nur testen: Zaehler ausgeben und beenden
)

Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

// Quellen: 0 = Claude Code, 1 = Codex (ChatGPT)
public static class TokenMeter
{
    const int N = 2;
    static readonly object L = new object();
    static readonly Dictionary<string, long[]> seen = new Dictionary<string, long[]>();
    static readonly Dictionary<string, long> offsets = new Dictionary<string, long>();
    static readonly Dictionary<string, long> lastTotal = new Dictionary<string, long>();
    static readonly Queue<long[]> ev = new Queue<long[]>();   // { Ticks, Tokens, Quelle }
    static readonly long[] todayWork = new long[N], todayRead = new long[N], todayOut = new long[N], odo = new long[N];
    static readonly string[] roots = new string[N];
    static DateTime since = DateTime.MinValue;
    static DateTime day = DateTime.Today;
    static volatile bool ready;

    static readonly Regex rId = new Regex("\"id\":\"(msg_[^\"]+)\"", RegexOptions.Compiled);
    static readonly Regex rTs = new Regex("\"timestamp\":\"([^\"]+)\"", RegexOptions.Compiled);
    static readonly Regex rIn = new Regex("\"input_tokens\":(\\d+)", RegexOptions.Compiled);
    static readonly Regex rOut = new Regex("\"output_tokens\":(\\d+)", RegexOptions.Compiled);
    static readonly Regex rCw = new Regex("\"cache_creation_input_tokens\":(\\d+)", RegexOptions.Compiled);
    static readonly Regex rCr = new Regex("\"cache_read_input_tokens\":(\\d+)", RegexOptions.Compiled);
    static readonly Regex rCached = new Regex("\"cached_input_tokens\":(\\d+)", RegexOptions.Compiled);
    static readonly Regex rTotal = new Regex("\"total_tokens\":(\\d+)", RegexOptions.Compiled);

    public static bool Ready { get { return ready; } }

    // odoBase: bisherige Kilometerstaende je Quelle, sinceUtc: bis wann sie schon gezaehlt sind
    public static void Start(string claudeRoot, string codexRoot, long odoClaude, long odoCodex, DateTime sinceUtc)
    {
        roots[0] = claudeRoot; roots[1] = codexRoot;
        odo[0] = odoClaude; odo[1] = odoCodex; since = sinceUtc;
        var t = new Thread(Loop);
        t.IsBackground = true;
        t.Start();
    }

    static void Loop()
    {
        while (true)
        {
            try { Scan(); } catch { }
            ready = true;
            Thread.Sleep(1000);
        }
    }

    public static bool Has(int src) { return Directory.Exists(roots[src]); }
    public static long Odo(int src) { lock (L) { return odo[src]; } }

    // mask: Bit 0 = Claude Code, Bit 1 = Codex
    // [0] Tokens/min (letzte 60 s, ohne Cache-Lesen)  [1] heute ohne Cache-Lesen  [2] heute Cache-Lesen  [3] heute Output  [4] Kilometerstand
    public static long[] Read(int mask)
    {
        lock (L)
        {
            long cut = DateTime.UtcNow.AddSeconds(-60).Ticks;
            while (ev.Count > 0 && ev.Peek()[0] < cut) ev.Dequeue();
            var r = new long[5];
            foreach (var e in ev) if ((mask & (1 << (int)e[2])) != 0) r[0] += e[1];
            for (int i = 0; i < N; i++)
            {
                if ((mask & (1 << i)) == 0) continue;
                r[1] += todayWork[i]; r[2] += todayRead[i]; r[3] += todayOut[i]; r[4] += odo[i];
            }
            return r;
        }
    }

    static void Scan()
    {
        if (DateTime.Today != day)
        {
            lock (L)
            {
                day = DateTime.Today; seen.Clear();
                Array.Clear(todayWork, 0, N); Array.Clear(todayRead, 0, N); Array.Clear(todayOut, 0, N);
            }
        }
        for (int src = 0; src < N; src++)
        {
            if (!Directory.Exists(roots[src])) continue;
            foreach (var f in Directory.EnumerateFiles(roots[src], "*.jsonl", SearchOption.AllDirectories))
            {
                try
                {
                    var fi = new FileInfo(f);
                    long off;
                    if (!offsets.TryGetValue(f, out off))
                    {
                        // Dateien ueberspringen, die weder heute noch seit dem letzten Kilometerstand angefasst wurden
                        var cutoff = day.ToUniversalTime() < since ? day.ToUniversalTime() : since;
                        off = fi.LastWriteTimeUtc < cutoff ? fi.Length : 0;
                        offsets[f] = off;
                    }
                    if (fi.Length < off) { off = 0; offsets[f] = 0; }
                    if (fi.Length > off) offsets[f] = ReadFrom(f, off, src);
                }
                catch { }
            }
        }
    }

    static long ReadFrom(string path, long off, int src)
    {
        using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
        {
            fs.Seek(off, SeekOrigin.Begin);
            var buf = new byte[4 * 1024 * 1024];
            var carry = new MemoryStream();
            int n;
            while ((n = fs.Read(buf, 0, buf.Length)) > 0)
            {
                int last = Array.LastIndexOf(buf, (byte)'\n', n - 1, n);
                if (last < 0) { carry.Write(buf, 0, n); continue; }
                carry.Write(buf, 0, last + 1);
                off += carry.Length;
                var text = Encoding.UTF8.GetString(carry.GetBuffer(), 0, (int)carry.Length);
                carry.SetLength(0);
                carry.Write(buf, last + 1, n - last - 1);
                foreach (var line in text.Split('\n'))
                {
                    if (src == 0) ClaudeLine(line); else CodexLine(line, path);
                }
            }
        }
        return off;
    }

    static long Num(Regex r, string s, int from)
    {
        var m = r.Match(s, from);
        return m.Success ? long.Parse(m.Groups[1].Value) : 0;
    }

    static bool Stamp(string s, out bool isToday, out bool isNew)
    {
        isToday = isNew = false;
        var mt = rTs.Match(s);
        DateTime ts;
        if (!mt.Success || !DateTime.TryParse(mt.Groups[1].Value, null, System.Globalization.DateTimeStyles.RoundtripKind, out ts)) return false;
        isToday = ts.ToLocalTime() >= day; isNew = ts.ToUniversalTime() > since;
        return true;
    }

    // muss unter lock (L) laufen
    static void Add(int src, long dW, long dR, long dO, bool isToday, bool isNew)
    {
        if (isToday) { todayWork[src] += dW; todayRead[src] += dR; todayOut[src] += dO; }
        if (isNew) odo[src] += dW;
        if (ready && dW > 0) ev.Enqueue(new long[] { DateTime.UtcNow.Ticks, dW, src });
    }

    // Claude Code: ~/.claude/projects/**/*.jsonl, Zeilen vom Typ "assistant" mit message.usage
    static void ClaudeLine(string s)
    {
        int u = s.IndexOf("\"usage\":{", StringComparison.Ordinal);
        if (u < 0 || s.IndexOf("\"type\":\"assistant\"", StringComparison.Ordinal) < 0) return;
        var mi = rId.Match(s);
        if (!mi.Success) return;
        bool isToday, isNew;
        if (!Stamp(s, out isToday, out isNew)) return;

        long o = Num(rOut, s, u), cr = Num(rCr, s, u);
        long work = Num(rIn, s, u) + Num(rCw, s, u) + o;
        lock (L)
        {
            long[] old;
            if (!seen.TryGetValue(mi.Groups[1].Value, out old)) old = new long[3];
            // Ein Request steht mehrfach im Protokoll: nur den Zuwachs zaehlen
            long dW = Math.Max(0, work - old[0]), dR = Math.Max(0, cr - old[1]), dO = Math.Max(0, o - old[2]);
            seen[mi.Groups[1].Value] = new long[] { old[0] + dW, old[1] + dR, old[2] + dO };
            Add(0, dW, dR, dO, isToday, isNew);
        }
    }

    // Codex: ~/.codex/sessions/**/rollout-*.jsonl, event_msg mit payload.type "token_count".
    // last_token_usage ist der Verbrauch der letzten Anfrage; input_tokens enthaelt die gecachten Tokens.
    static void CodexLine(string s, string path)
    {
        if (s.IndexOf("\"token_count\"", StringComparison.Ordinal) < 0) return;
        int u = s.IndexOf("\"last_token_usage\":{", StringComparison.Ordinal);
        if (u < 0) return;
        bool isToday, isNew;
        if (!Stamp(s, out isToday, out isNew)) return;

        // Codex schreibt dasselbe Ereignis manchmal doppelt: gleicher Gesamtstand = schon gezaehlt
        int t = s.IndexOf("\"total_token_usage\":{", StringComparison.Ordinal);
        if (t >= 0)
        {
            long total = Num(rTotal, s, t), prev;
            if (lastTotal.TryGetValue(path, out prev) && prev == total) return;
            lastTotal[path] = total;
        }
        long cached = Num(rCached, s, u), o = Num(rOut, s, u);
        long work = Math.Max(0, Num(rIn, s, u) - cached) + o;
        lock (L) { Add(1, work, cached, o, isToday, isNew); }
    }
}
'@

# Kilometerstand und Rekord ueberdauern Neustarts (die Protokolle selbst werden irgendwann geloescht)
$stateFile = Join-Path $PSScriptRoot 'tacho.state.json'
$state = @{ Target = -120.0; Record = 0L; Exp = 6; Src = 3 }   # Src: 1 = Claude Code, 2 = Codex, 3 = alle
$odoClaude = 0L; $odoCodex = 0L; $since = [datetime]::MinValue
if (Test-Path $stateFile) {
    try {
        $st = Get-Content $stateFile -Raw | ConvertFrom-Json
        $odoClaude = [long]$(if ($null -ne $st.OdoClaude) { $st.OdoClaude } else { $st.Odo }); $odoCodex = [long]$st.OdoCodex
        $state.Record = [long]$st.Record
        $since = ([datetime]$st.Since).ToUniversalTime()
    } catch { }
}
[TokenMeter]::Start($Root, $CodexRoot, $odoClaude, $odoCodex, $since)
function Save-State {
    if (-not [TokenMeter]::Ready) { return }
    @{ OdoClaude = [TokenMeter]::Odo(0); OdoCodex = [TokenMeter]::Odo(1); Record = $state.Record; Since = [datetime]::UtcNow.ToString('o') } | ConvertTo-Json | Set-Content $stateFile
}

if ($SelfTest) {
    while (-not [TokenMeter]::Ready) { Start-Sleep -Milliseconds 200 }
    foreach ($m in 1, 2) {
        $r = [TokenMeter]::Read($m)
        "$(if ($m -eq 1) { 'claude' } else { 'codex ' }) vorhanden=$([TokenMeter]::Has($m - 1)) rate/min=$($r[0]) heute=$($r[1]) cacheRead=$($r[2]) output=$($r[3]) gesamt=$($r[4])"
    }
    return
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$inv = [cultureinfo]::InvariantCulture
$S = 280.0; $C = $S / 2
$R = 0.76 * $C   # Radius der freien Flaeche im Zifferblatt
# Skala: gleich breite Abschnitte, dazwischen linear
$Scale = 0, 10000, 50000, 100000, 500000, 1000000, 2000000, 5000000, 10000000

function Get-Fraction([double]$v) {
    $n = $Scale.Count - 1
    if ($v -ge $Scale[$n]) { return 1.0 }
    for ($i = 0; $i -lt $n; $i++) {
        if ($v -lt $Scale[$i + 1]) { return ($i + ($v - $Scale[$i]) / ($Scale[$i + 1] - $Scale[$i])) / $n }
    }
    1.0
}
function Get-Angle([double]$f) { -120 + 240 * $f }
function Get-Point([double]$deg, [double]$r) {
    $a = $deg * [math]::PI / 180
    [System.Windows.Point]::new($C + $r * [math]::Sin($a), $C - $r * [math]::Cos($a))
}
function Format-Tokens([double]$v) {
    if ($v -ge 1e9) { return ($v / 1e9).ToString('0.00', $inv) + ' Mrd' }
    if ($v -ge 1e6) { return ($v / 1e6).ToString('0.0', $inv) + ' M' }
    if ($v -ge 1e3) { return ($v / 1e3).ToString('0.0', $inv) + ' k' }
    [string][int]$v
}
function New-Brush([string]$hex) { [System.Windows.Media.BrushConverter]::new().ConvertFromString($hex) }
function Add-Arc($canvas, [double]$f1, [double]$f2, [double]$r, [string]$color, [double]$thick) {
    $p1 = Get-Point (Get-Angle $f1) $r; $p2 = Get-Point (Get-Angle $f2) $r
    $large = if ((240 * ($f2 - $f1)) -gt 180) { 1 } else { 0 }
    $d = [string]::Format($inv, 'M {0:0.###},{1:0.###} A {2:0.###},{2:0.###} 0 {3} 1 {4:0.###},{5:0.###}', $p1.X, $p1.Y, $r, $large, $p2.X, $p2.Y)
    $path = [System.Windows.Shapes.Path]::new()
    $path.Data = [System.Windows.Media.Geometry]::Parse($d)
    $path.Stroke = New-Brush $color; $path.StrokeThickness = $thick
    [void]$canvas.Children.Add($path)
}
function Add-Text($canvas, [string]$text, [double]$x, [double]$y, [double]$size, [string]$color, [string]$weight = 'Normal') {
    $tb = [System.Windows.Controls.TextBlock]::new()
    $tb.Text = $text; $tb.FontSize = $size; $tb.Foreground = New-Brush $color
    $tb.FontFamily = 'Segoe UI'; $tb.FontWeight = $weight
    $tb.Width = 140; $tb.TextAlignment = 'Center'
    [System.Windows.Controls.Canvas]::SetLeft($tb, $x - 70)
    [System.Windows.Controls.Canvas]::SetTop($tb, $y)
    [void]$canvas.Children.Add($tb)
    $tb
}

$win = [System.Windows.Window]::new()
$win.WindowStyle = 'None'; $win.AllowsTransparency = $true; $win.Background = 'Transparent'
$win.Topmost = $true; $win.ShowInTaskbar = $false; $win.ResizeMode = 'NoResize'
$win.SizeToContent = 'WidthAndHeight'; $win.Title = 'Claude Token Tacho'

$canvas = [System.Windows.Controls.Canvas]::new()
$canvas.Width = $S; $canvas.Height = $S
$zoom = [System.Windows.Media.ScaleTransform]::new(1, 1)
$canvas.LayoutTransform = $zoom
$win.Content = $canvas

$faceFile = Join-Path $PSScriptRoot 'face.png'
if (Test-Path $faceFile) {
    $bi = [System.Windows.Media.Imaging.BitmapImage]::new()
    $bi.BeginInit(); $bi.CacheOption = 'OnLoad'; $bi.UriSource = [Uri]$faceFile; $bi.EndInit()
    $face = [System.Windows.Controls.Image]::new()
    $face.Source = $bi
    [System.Windows.Media.RenderOptions]::SetBitmapScalingMode($face, 'HighQuality')
} else {
    $face = [System.Windows.Shapes.Ellipse]::new()
    $face.Fill = New-Brush '#E6101418'; $face.Stroke = New-Brush '#FF3A424C'; $face.StrokeThickness = 3
}
$face.Width = $S; $face.Height = $S
[void]$canvas.Children.Add($face)

Add-Arc $canvas 0 0.5 $R '#FF3FB950' 3
Add-Arc $canvas 0.5 0.75 $R '#FFD29922' 3
Add-Arc $canvas 0.75 1 $R '#FFF85149' 3

$tickLabels = @()
$n = $Scale.Count - 1
for ($i = 0; $i -le $n * 2; $i++) {
    $major = $i % 2 -eq 0
    $deg = Get-Angle ($i / ($n * 2.0))
    $a = Get-Point $deg ($R - 5); $b = Get-Point $deg ($R - $(if ($major) { 16 } else { 10 }))
    $ln = [System.Windows.Shapes.Line]::new()
    $ln.X1 = $a.X; $ln.Y1 = $a.Y; $ln.X2 = $b.X; $ln.Y2 = $b.Y
    $ln.Stroke = New-Brush '#FFC9D1D9'; $ln.StrokeThickness = $(if ($major) { 2 } else { 1 })
    [void]$canvas.Children.Add($ln)
    if ($major) {
        $p = Get-Point $deg ($R - 31)
        $tickLabels += Add-Text $canvas '' $p.X ($p.Y - 8) 11 '#FFC9D1D9'
    }
}

$txtCaption = Add-Text $canvas '' $C ($C - 48) 9 '#FF8B949E'
# Skala in Tausend (x10^3) oder Millionen (x10^6) Tokens pro Minute
function Set-Unit([int]$e) {
    if ($e -ne 3) { $e = 6 }
    $state.Exp = $e
    for ($k = 0; $k -lt $tickLabels.Count; $k++) {
        $tickLabels[$k].Text = ($Scale[$k] / [math]::Pow(10, $e)).ToString('0.###', $inv)
    }
    Update-Caption
}
function Update-Caption {
    $name = switch ($state.Src) { 1 { 'CLAUDE CODE' } 2 { 'CODEX' } default { 'ALLE' } }
    $txtCaption.Text = $name + ' · TOK/MIN ×10' + $(if ($state.Exp -eq 6) { '⁶' } else { '³' })
}
function Set-Source([int]$m) {
    if ($m -lt 1 -or $m -gt 3) { $m = 3 }
    $state.Src = $m
    Update-Caption
}
Set-Unit 6
$txtRate = Add-Text $canvas '...' $C ($C + 26) 24 '#FFFFFFFF' 'Bold'
$txtToday = Add-Text $canvas '' $C ($C + 58) 11 '#FFC9D1D9'
$txtRecord = Add-Text $canvas '' $C ($C + 74) 10 '#FFFF6B35'

# Kilometerzaehler
$odoBox = [System.Windows.Controls.Border]::new()
$odoBox.Background = New-Brush '#FF05070A'; $odoBox.BorderBrush = New-Brush '#FF3A424C'; $odoBox.BorderThickness = 1
$odoBox.CornerRadius = 3; $odoBox.Width = 112; $odoBox.Height = 18
[System.Windows.Controls.Canvas]::SetLeft($odoBox, $C - 56); [System.Windows.Controls.Canvas]::SetTop($odoBox, $C - 34)
$txtOdo = [System.Windows.Controls.TextBlock]::new()
$txtOdo.FontFamily = 'Consolas'; $txtOdo.FontSize = 12; $txtOdo.Foreground = New-Brush '#FFE6EDF3'
$txtOdo.HorizontalAlignment = 'Center'; $txtOdo.VerticalAlignment = 'Center'
$odoBox.Child = $txtOdo
[void]$canvas.Children.Add($odoBox)

# Rekordmarke am Skalenrand
$mark = [System.Windows.Shapes.Line]::new()
$mark.X1 = $C; $mark.X2 = $C; $mark.Y1 = $C - $R - 3; $mark.Y2 = $C - $R + 9
$mark.Stroke = New-Brush '#FFFF6B35'; $mark.StrokeThickness = 3
$markRot = [System.Windows.Media.RotateTransform]::new(-120, $C, $C)
$mark.RenderTransform = $markRot; $mark.Visibility = 'Hidden'
[void]$canvas.Children.Add($mark)

$needle = [System.Windows.Shapes.Polygon]::new()
foreach ($pt in @(@(($C - 4), $C), @($C, ($C - $R + 20)), @(($C + 4), $C), @($C, ($C + 16)))) {
    $needle.Points.Add([System.Windows.Point]::new($pt[0], $pt[1]))
}
$needle.Fill = New-Brush '#FFFF6B35'
$rot = [System.Windows.Media.RotateTransform]::new(-120, $C, $C)
$needle.RenderTransform = $rot
[void]$canvas.Children.Add($needle)
$hub = [System.Windows.Shapes.Ellipse]::new()
$hub.Width = 16; $hub.Height = 16; $hub.Fill = New-Brush '#FFC9D1D9'
[System.Windows.Controls.Canvas]::SetLeft($hub, $C - 8); [System.Windows.Controls.Canvas]::SetTop($hub, $C - 8)
[void]$canvas.Children.Add($hub)

function Update-Values {
    if (-not [TokenMeter]::Ready) { $txtToday.Text = 'lese Protokolle ...'; return }
    $r = [TokenMeter]::Read($state.Src)
    $state.Target = Get-Angle (Get-Fraction $r[0])
    $txtRate.Text = ($r[0] / [math]::Pow(10, $state.Exp)).ToString($(if ($state.Exp -eq 6) { '0.000' } else { '0.0' }), $inv)
    $txtToday.Text = 'heute ' + (Format-Tokens $r[1]) + '  ·  out ' + (Format-Tokens $r[3])
    if ($r[0] -gt $state.Record) { $state.Record = $r[0] }
    if ($state.Record -gt 0) {
        $txtRecord.Text = 'Rekord ' + (Format-Tokens $state.Record) + '/min'
        $markRot.Angle = Get-Angle (Get-Fraction $state.Record); $mark.Visibility = 'Visible'
    }
    $txtOdo.Text = $r[4].ToString('N0', $inv).Replace(',', ' ')
    $face.ToolTip = 'Cache-Lesen heute: ' + (Format-Tokens $r[2])
}

if ($Snapshot) {
    while (-not [TokenMeter]::Ready) { Start-Sleep -Milliseconds 200 }
    Update-Values; $rot.Angle = $state.Target
    $size = [System.Windows.Size]::new($S, $S)
    $canvas.Measure($size); $canvas.Arrange([System.Windows.Rect]::new($size))
    $bmp = [System.Windows.Media.Imaging.RenderTargetBitmap]::new($S, $S, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($canvas)
    $enc = [System.Windows.Media.Imaging.PngBitmapEncoder]::new()
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
    $fs = [System.IO.File]::Create($Snapshot); $enc.Save($fs); $fs.Close()
    return
}

# Position und Groesse merken
$cfgFile = Join-Path $PSScriptRoot 'tacho.config.json'
$wa = [System.Windows.SystemParameters]::WorkArea
$win.Left = $wa.Right - $S - 24; $win.Top = $wa.Top + 24
if (Test-Path $cfgFile) {
    try {
        $cfg = Get-Content $cfgFile -Raw | ConvertFrom-Json
        $win.Left = $cfg.Left; $win.Top = $cfg.Top
        $zoom.ScaleX = $cfg.Zoom; $zoom.ScaleY = $cfg.Zoom
        $win.Opacity = $cfg.Opacity
        if ($cfg.Exp) { Set-Unit $cfg.Exp }
        if ($cfg.Src) { Set-Source $cfg.Src }
    } catch { }
}

$win.Add_MouseLeftButtonDown({ $win.DragMove() })
$win.Add_MouseWheel({
    param($s, $e)
    $z = [math]::Min(2.5, [math]::Max(0.5, $zoom.ScaleX + $(if ($e.Delta -gt 0) { 0.1 } else { -0.1 })))
    $zoom.ScaleX = $z; $zoom.ScaleY = $z
})
$menu = [System.Windows.Controls.ContextMenu]::new()
foreach ($o in 100, 75, 50) {
    $mi = [System.Windows.Controls.MenuItem]::new(); $mi.Header = "Deckkraft $o %"; $mi.Tag = $o / 100.0
    $mi.Add_Click({ param($s, $e) $win.Opacity = $s.Tag })
    [void]$menu.Items.Add($mi)
}
foreach ($e in 6, 3) {
    $mi = [System.Windows.Controls.MenuItem]::new(); $mi.Header = 'Skala ×10' + $(if ($e -eq 6) { '⁶' } else { '³' }); $mi.Tag = $e
    $mi.Add_Click({ param($s, $e) Set-Unit $s.Tag })
    [void]$menu.Items.Add($mi)
}
foreach ($m in @(3, 'Quelle: alle'), @(1, 'Quelle: Claude Code'), @(2, 'Quelle: Codex (ChatGPT)')) {
    $mi = [System.Windows.Controls.MenuItem]::new(); $mi.Header = $m[1]; $mi.Tag = $m[0]
    $mi.Add_Click({ param($s, $e) Set-Source $s.Tag })
    [void]$menu.Items.Add($mi)
}
$quit = [System.Windows.Controls.MenuItem]::new(); $quit.Header = 'Beenden'
$quit.Add_Click({ $win.Close() })
[void]$menu.Items.Add($quit)
$win.ContextMenu = $menu
$win.Add_Closing({
    Save-State
    @{ Left = $win.Left; Top = $win.Top; Zoom = $zoom.ScaleX; Opacity = $win.Opacity; Exp = $state.Exp; Src = $state.Src } | ConvertTo-Json | Set-Content $cfgFile
})

$poll = [System.Windows.Threading.DispatcherTimer]::new()
$poll.Interval = [timespan]::FromMilliseconds(500)
$poll.Add_Tick({ Update-Values })
$poll.Start()
$saver = [System.Windows.Threading.DispatcherTimer]::new()
$saver.Interval = [timespan]::FromSeconds(30)
$saver.Add_Tick({ Save-State })
$saver.Start()
$anim = [System.Windows.Threading.DispatcherTimer]::new()
$anim.Interval = [timespan]::FromMilliseconds(33)
$anim.Add_Tick({ $rot.Angle += ($state.Target - $rot.Angle) * 0.12 })
$anim.Start()

[void]$win.ShowDialog()
