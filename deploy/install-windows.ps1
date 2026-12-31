# SevakTV installer for Windows 10/11, with an optional Cloudflare Tunnel.
#
# Run in PowerShell opened "as Administrator":
#   irm https://raw.githubusercontent.com/patheysevak15-oss/Channels/main/deploy/install-windows.ps1 | iex
#
# What it does:
#   - installs Node.js (LTS) with winget, if it isn't there yet
#   - downloads SevakTV to C:\SevakTV\app (your data in C:\SevakTV\app\data is kept on updates)
#   - asks for an access password (recommended) and stores it readable by administrators only
#   - starts SevakTV in the background at every PC start, restarting it if it stops
#   - optionally installs cloudflared and connects your Cloudflare Tunnel (paste its token)
#   - optionally stops the PC from sleeping while plugged in
# Running it again updates SevakTV and keeps your data, password and tunnel.

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # makes downloads much faster

function Say($text) { Write-Host "`n==> $text" -ForegroundColor Yellow }
function Fail($text) { Write-Host "`nError: $text" -ForegroundColor Red; throw $text }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Fail 'Open PowerShell with "Run as administrator", then run the command again.' }

$Root     = 'C:\SevakTV'
$App      = Join-Path $Root 'app'
$PassFile = Join-Path $Root 'password.txt'
$Runner   = Join-Path $Root 'run.ps1'
$Log      = Join-Path $Root 'sevaktv.log'
$ZipUrl   = 'https://github.com/patheysevak15-oss/Channels/archive/refs/heads/main.zip'
New-Item -ItemType Directory -Force -Path $Root | Out-Null

# ---------------------------------------------------------------- Node.js
function Find-Node {
  $c = Get-Command node.exe -ErrorAction SilentlyContinue
  if ($c) { return $c.Source }
  foreach ($p in @("$env:ProgramFiles\nodejs\node.exe", "${env:ProgramFiles(x86)}\nodejs\node.exe")) { if (Test-Path $p) { return $p } }
  return $null
}
$node = Find-Node
if (-not $node) {
  Say 'Installing Node.js'
  if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
    Fail 'winget is missing. Install "App Installer" from the Microsoft Store, or Node.js LTS from nodejs.org, then run this again.'
  }
  winget install --id OpenJS.NodeJS.LTS -e --silent --accept-package-agreements --accept-source-agreements | Out-Null
  $node = Find-Node
  if (-not $node) { Fail 'Node.js did not install. Install Node.js LTS from nodejs.org, then run this again.' }
}
Write-Host "Node.js: $(& $node --version)"

# ------------------------------------------------------------- SevakTV files
Say 'Downloading SevakTV'
$tmp = Join-Path $env:TEMP ("sevaktv-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null
$zip = Join-Path $tmp 'sevaktv.zip'
Invoke-WebRequest -Uri $ZipUrl -OutFile $zip -UseBasicParsing
Expand-Archive -Path $zip -DestinationPath $tmp -Force
$src = Get-ChildItem -Path $tmp -Directory | Where-Object { Test-Path (Join-Path $_.FullName 'server.js') } | Select-Object -First 1
if (-not $src) { Fail 'The download did not contain SevakTV.' }

# Stop a running SevakTV before replacing its files.
Get-ScheduledTask -TaskName 'SevakTV' -ErrorAction SilentlyContinue | Stop-ScheduledTask -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process -Filter "Name='node.exe'" | Where-Object { $_.CommandLine -like "*$App\server.js*" } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Seconds 1

New-Item -ItemType Directory -Force -Path $App | Out-Null
# Mirror the new files in, but never touch the data folder (device MACs, subtitle key).
robocopy $src.FullName $App /MIR /XD data /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { Fail "Copying files failed (robocopy code $LASTEXITCODE)." }
New-Item -ItemType Directory -Force -Path (Join-Path $App 'data') | Out-Null
Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue

# Only administrators and Windows itself may read the folder (password, data).
icacls $Root /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' /T /Q | Out-Null

# ---------------------------------------------------------------- password
if (-not (Test-Path $PassFile)) {
  Say 'Access password'
  Write-Host 'Anyone who knows your address could otherwise use SevakTV.'
  $secure = Read-Host -AsSecureString 'Choose a password (Enter to skip)'
  $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure))
  Set-Content -Path $PassFile -Value $plain -NoNewline -Encoding UTF8
  if ($plain) { Write-Host 'Password set.' } else { Write-Host "No password. To add one later, put it in $PassFile and restart the PC." }
}

# ------------------------------------------------------- background service
Say 'Starting SevakTV in the background'
@"
# Started by the SevakTV scheduled task. Keeps SevakTV running.
`$env:HOST = '127.0.0.1'
`$env:PORT = '8080'
`$env:SEVAK_PASSWORD = (Get-Content -Raw -ErrorAction SilentlyContinue '$PassFile')
if (`$null -eq `$env:SEVAK_PASSWORD) { `$env:SEVAK_PASSWORD = '' }
`$env:SEVAK_PASSWORD = `$env:SEVAK_PASSWORD.Trim()
while (`$true) {
  # Keep the log small: start a new one when it passes 5 MB.
  if ((Test-Path '$Log') -and (Get-Item '$Log').Length -gt 5MB) { Move-Item -Force '$Log' '$Log.old' }
  "`$(Get-Date -Format s) starting SevakTV" | Add-Content '$Log'
  & '$node' '$App\server.js' *>> '$Log'
  Start-Sleep -Seconds 3
}
"@ | Set-Content -Path $Runner -Encoding UTF8

$action    = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$Runner`""
$trigger   = New-ScheduledTaskTrigger -AtStartup
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName 'SevakTV' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'SevakTV web IPTV player' -Force | Out-Null
Start-ScheduledTask -TaskName 'SevakTV'

$ok = $false
for ($i = 0; $i -lt 15 -and -not $ok; $i++) {
  Start-Sleep -Seconds 1
  try { $ok = (Invoke-RestMethod -Uri 'http://127.0.0.1:8080/api/status' -TimeoutSec 2).proxy } catch {}
}
if ($ok) { Write-Host 'SevakTV is running at http://localhost:8080' -ForegroundColor Green }
else { Write-Host "SevakTV didn't answer yet. Look at the log: $Log" -ForegroundColor Red }

# ------------------------------------------------------------ Cloudflare Tunnel
function Find-Cloudflared {
  $c = Get-Command cloudflared.exe -ErrorAction SilentlyContinue
  if ($c) { return $c.Source }
  foreach ($p in @("${env:ProgramFiles(x86)}\cloudflared\cloudflared.exe", "$env:ProgramFiles\cloudflared\cloudflared.exe")) { if (Test-Path $p) { return $p } }
  return $null
}
$haveTunnel = [bool](Get-Service -Name 'Cloudflared' -ErrorAction SilentlyContinue)
if ($haveTunnel) {
  Say 'Cloudflare Tunnel'
  Write-Host 'The tunnel service is already installed; leaving it as it is.'
} else {
  Say 'Cloudflare Tunnel'
  Write-Host 'Paste your tunnel token from the Cloudflare dashboard (the long text after "service install"),'
  Write-Host 'or press Enter to skip and set up the tunnel later.'
  $token = (Read-Host 'Tunnel token').Trim()
  if ($token -match '^cloudflared(\.exe)?\s+service\s+install\s+(\S+)$') { $token = $Matches[2] }  # whole command pasted
  if ($token) {
    $cf = Find-Cloudflared
    if (-not $cf) {
      winget install --id Cloudflare.cloudflared -e --silent --accept-package-agreements --accept-source-agreements | Out-Null
      $cf = Find-Cloudflared
      if (-not $cf) { Fail 'cloudflared did not install. Download it from github.com/cloudflare/cloudflared/releases and run: cloudflared.exe service install YOUR_TOKEN' }
    }
    & $cf service install $token
    Write-Host 'Tunnel connected. It starts with Windows by itself.' -ForegroundColor Green
  } else {
    Write-Host 'Skipped. Run this installer again when you have the token.'
  }
}

# -------------------------------------------------------------------- sleep
Say 'Sleep'
$answer = Read-Host 'Stop this PC from going to sleep while plugged in, so SevakTV stays reachable? (Y/n)'
if ($answer -notmatch '^[nN]') {
  powercfg /change standby-timeout-ac 0
  powercfg /change hibernate-timeout-ac 0
  Write-Host 'Done: the PC no longer sleeps while plugged in (the screen can still turn off).'
}

Say 'All set'
@"
On this PC:     http://localhost:8080
Your data:      $App\data   (back it up: device MACs and subtitle key)
Password file:  $PassFile   (restart the PC after changing it)
Log:            $Log
Update:         run the same install command again
"@ | Write-Host
