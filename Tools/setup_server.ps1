# Own music server for Luno on Windows: Navidrome + a private Tailscale connection.
#   Check only, changes nothing:   powershell -ExecutionPolicy Bypass -File Tools\setup_server.ps1 -Check
#   Set up (run as administrator): powershell -ExecutionPolicy Bypass -File Tools\setup_server.ps1 -Music "D:\Music"
#   Only the server, no private address for the iPhone yet: add -NoTailscale
# The server listens on 127.0.0.1 only. No firewall rule, no router port and no Tailscale Funnel is ever opened.
# The script never asks for a password: accounts are made by you in the Navidrome and Tailscale windows.
param(
    [string]$Music,
    [switch]$Check,
    [switch]$NoTailscale
)
$ErrorActionPreference = 'Stop'
$port = 4533
$local = "http://127.0.0.1:$port"
$config = Join-Path $env:ProgramFiles 'Navidrome\navidrome.ini'
$sound = '.flac', '.mp3', '.m4a', '.aac', '.ogg', '.opus', '.wav', '.aif', '.aiff', '.alac', '.wma'

function Get-Tailscale {
    $known = Get-Command tailscale.exe -ErrorAction SilentlyContinue
    if ($known) { return $known.Source }
    $path = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
    if (Test-Path -LiteralPath $path) { return $path }
    return $null
}

function Test-Navidrome {
    try { return (Invoke-WebRequest -Uri "$local/ping" -UseBasicParsing -TimeoutSec 4).StatusCode -eq 200 } catch { return $false }
}

# Addresses other than this computer itself on which the port is open. There must be none.
function Get-OpenAddress {
    @(Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue |
        Select-Object -ExpandProperty LocalAddress -Unique | Where-Object { $_ -notin '127.0.0.1', '::1' })
}

function Show-State {
    $service = Get-Service -Name 'Navidrome' -ErrorAction SilentlyContinue
    if ($service) { "Navidrome: служба $($service.Status)" } else { 'Navidrome: не встановлено' }
    if (Test-Navidrome) { "Navidrome: відповідає на $local" } else { "Navidrome: не відповідає на $local" }
    $open = Get-OpenAddress
    if ($open.Count) { "УВАГА: порт $port видно в мережі ($($open -join ', ')). Запусти скрипт без -Check, щоб закрити його." }
    $tail = Get-Tailscale
    if (-not $tail) { 'Tailscale: не встановлено'; return }
    'Tailscale: встановлено. Адреса сервера для Luno:'
    & $tail serve status
}

if ($Check) { Show-State; return }

$me = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Відкрий PowerShell від імені адміністратора й запусти скрипт ще раз: налаштування служби інакше не змінити.'
}
if (-not $Music) { $Music = Join-Path $env:USERPROFILE 'Music' }
if (-not (Test-Path -LiteralPath $Music -PathType Container)) { throw "Папки $Music немає. Вкажи свою: -Music `"D:\Music`"" }
$Music = (Resolve-Path -LiteralPath $Music).ProviderPath
$songs = @(Get-ChildItem -LiteralPath $Music -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $sound -contains $_.Extension.ToLowerInvariant() }).Count
"Папка з музикою: $Music (аудіофайлів: $songs)"

if (-not (Get-Service -Name 'Navidrome' -ErrorAction SilentlyContinue)) {
    if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
        throw 'Немає winget. Постав Navidrome з https://www.navidrome.org/docs/installation/windows/ і запусти скрипт ще раз.'
    }
    'Ставлю Navidrome з каталогу winget...'
    winget install --id Navidrome.Navidrome --exact --source winget
    if ($LASTEXITCODE -ne 0) { throw "winget не поставив Navidrome (код $LASTEXITCODE)." }
}
if (-not $NoTailscale -and -not (Get-Tailscale)) {
    'Ставлю Tailscale з каталогу winget...'
    winget install --id Tailscale.Tailscale --exact --source winget
    if ($LASTEXITCODE -ne 0) { throw "winget не поставив Tailscale (код $LASTEXITCODE)." }
}

if (-not (Test-Path -LiteralPath $config)) { throw "Не знайшов $config. Перевір, куди встановлено Navidrome." }
$text = [IO.File]::ReadAllText($config)
$copy = "$config.before-luno"
if (-not (Test-Path -LiteralPath $copy)) { [IO.File]::WriteAllText($copy, $text) }
foreach ($pair in @(@('MusicFolder', $Music), @('Address', '127.0.0.1'), @('Port', "$port"))) {
    $line = "$($pair[0]) = $($pair[1])"
    $rule = New-Object Text.RegularExpressions.Regex("(?im)^[ \t]*$($pair[0])[ \t]*=[^\r\n]*")
    if ($rule.IsMatch($text)) { $text = $rule.Replace($text, $line.Replace('$', '$$'), 1) }
    else { $text = $text.TrimEnd() + "`r`n$line`r`n" }
}
[IO.File]::WriteAllText($config, $text, (New-Object Text.UTF8Encoding $false))
Restart-Service -Name 'Navidrome'
for ($i = 0; $i -lt 30 -and -not (Test-Navidrome); $i++) { Start-Sleep -Seconds 1 }
if (-not (Test-Navidrome)) { throw "Navidrome не відповідає. Попередні налаштування лежать у $copy." }
$open = Get-OpenAddress
if ($open.Count) { throw "Порт $port видно в мережі ($($open -join ', ')). Перевір рядок Address у $config." }
"Navidrome працює лише на цьому комп'ютері: $local"
'Зараз відкриється його сторінка: створи там ім''я та пароль, з ними входитимеш у Luno.'
if ($NoTailscale) { 'Без Tailscale iPhone поки не побачить сервер. Запусти скрипт ще раз без -NoTailscale.'; return }
Start-Process $local

$tail = Get-Tailscale
'Далі Tailscale. Якщо відкриється вікно входу, увійди сам.'
& $tail up
if ($LASTEXITCODE -ne 0) { throw 'Tailscale ще не під''єднано. Увійди в нього й запусти скрипт ще раз.' }
# Serve is visible only to your own devices in Tailscale. Funnel, the public variant, is not used.
& $tail serve --bg $port
if ($LASTEXITCODE -ne 0) { throw 'Tailscale не увімкнув приватну адресу. Відкрий посилання, яке він показав, дозволь HTTPS і запусти скрипт ще раз.' }
''
Show-State
''
'У Luno: Профіль > Музичні джерела > Мій сервер. Адреса починається з https:// і закінчується на .ts.net'
