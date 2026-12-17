# Independent audio test for Windows with PowerShell 7 (STA).
# WPF MediaPlayer opens no window. Only this test player is muted.
param([string]$Mp3Fixture = (Join-Path $PSScriptRoot '..\LunoTests\Control.mp3'))
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationCore
$player = [System.Windows.Media.MediaPlayer]::new()
try {
    $player.IsMuted = $true
    $player.Volume = 0.0
    if (-not $player.IsMuted -or $player.Volume -gt 0) { throw 'Test player is not muted' }
    $paths = @('Pulse.flac', 'Coast.m4a', 'Lossy.m4a') | ForEach-Object {
        (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..\LunoTests\$_")).Path
    }
    if ($Mp3Fixture) { $paths += (Resolve-Path -LiteralPath $Mp3Fixture).Path }
    foreach ($path in $paths) {
        $name = [IO.Path]::GetFileName($path)
        $player.Open([Uri]::new($path))
        $player.Play()
        $max = 0.0
        $duration = 0.0
        $timer = [System.Diagnostics.Stopwatch]::StartNew()
        while ($timer.Elapsed.TotalSeconds -lt 6) {
            Start-Sleep -Milliseconds 40
            $player.Dispatcher.Invoke([System.Windows.Threading.DispatcherPriority]::Background,[Action]{})
            if ($player.NaturalDuration.HasTimeSpan) { $duration = $player.NaturalDuration.TimeSpan.TotalSeconds }
            $max = [Math]::Max($max, $player.Position.TotalSeconds)
            if ($max -gt 1.95) { break }
        }
        if ($max -lt 1.7 -or [Math]::Abs($duration - 2) -gt .15 -or -not $player.HasAudio) {
            throw "Could not confirm playback of $name (duration=$duration, position=$max)"
        }
        Write-Output ("PASS muted WPF MediaPlayer {0}, reached {1:F3} of {2:F3} s" -f $name,$max,$duration)
        $player.Stop()
        $player.Close()
    }
} finally {
    $player.Close()
}
