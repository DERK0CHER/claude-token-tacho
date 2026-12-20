# Installiert das Claude Token Tacho und startet es.
#   irm https://raw.githubusercontent.com/DERK0CHER/claude-token-tacho/main/install.ps1 | iex
$ErrorActionPreference = 'Stop'
$base = 'https://raw.githubusercontent.com/DERK0CHER/claude-token-tacho/main'
$dir = Join-Path $env:LOCALAPPDATA 'ClaudeTokenTacho'

if (-not (Get-Command pwsh -ErrorAction SilentlyContinue)) {
    Write-Host 'PowerShell 7 fehlt. Installiere es mit:  winget install Microsoft.PowerShell' -ForegroundColor Yellow
    return
}

New-Item -ItemType Directory -Force $dir | Out-Null
foreach ($f in 'tacho.ps1', 'face.png') {
    Invoke-WebRequest "$base/$f" -OutFile (Join-Path $dir $f) -UseBasicParsing
}

# Startmenue-Eintrag
$pwsh = (Get-Command pwsh).Source
$lnk = Join-Path ([Environment]::GetFolderPath('Programs')) 'Claude Token Tacho.lnk'
$sc = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
$sc.TargetPath = $pwsh
$sc.Arguments = "-NoProfile -WindowStyle Hidden -File `"$dir\tacho.ps1`""
$sc.WorkingDirectory = $dir
$sc.WindowStyle = 7
$sc.Save()

Start-Process $pwsh -ArgumentList '-NoProfile', '-WindowStyle', 'Hidden', '-File', "`"$dir\tacho.ps1`""
Write-Host "Installiert in $dir - das Tacho laeuft. Neustart ueber das Startmenue: 'Claude Token Tacho'."
