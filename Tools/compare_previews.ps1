# Compares the public 30-second Spotify clip of each playlist song with the public
# Apple clip of the catalogue match, by sound. Clips live in a temp folder and are deleted.
# The two services may cut different parts of a song: such pairs are "no overlap", not "different".
param([int]$Count = 50, [string]$Country = 'ES', [string]$Out = '', [string]$Work = '', [double]$Limit = 0.40)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = 'Tls12'
$root = Split-Path $PSScriptRoot -Parent
if (-not $Out) { $Out = Join-Path $root 'dist\v28\audio-50.csv' }
if (-not $Work) { $Work = Join-Path ([IO.Path]::GetTempPath()) ('luno-clips-' + [guid]::NewGuid().ToString('N')) }
New-Item -ItemType Directory -Force $Work | Out-Null

Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Collections.Generic;
public static class Clip {
  const int N = 4096, Hop = 256, Bands = 33;
  public static double Seconds(string path) { return Read(path).Length / 11025.0; }
  static float[] Read(string path) {
    byte[] b = File.ReadAllBytes(path);
    int p = 12;
    while (p + 8 <= b.Length) {
      string id = System.Text.Encoding.ASCII.GetString(b, p, 4);
      long size = BitConverter.ToUInt32(b, p + 4);
      if (id == "data") {
        int n = (int)Math.Min(size, b.Length - p - 8) / 2;
        float[] r = new float[n];
        for (int i = 0; i < n; i++) r[i] = BitConverter.ToInt16(b, p + 8 + 2 * i) / 32768f;
        return r;
      }
      p += 8 + (int)size + (int)(size & 1);
    }
    throw new Exception("no PCM");
  }
  static void FFT(double[] re, double[] im) {
    int n = re.Length;
    for (int i = 1, j = 0; i < n; i++) {
      int bit = n >> 1;
      for (; (j & bit) != 0; bit >>= 1) j ^= bit;
      j ^= bit;
      if (i < j) { double t = re[i]; re[i] = re[j]; re[j] = t; t = im[i]; im[i] = im[j]; im[j] = t; }
    }
    for (int len = 2; len <= n; len <<= 1) {
      double a = -2 * Math.PI / len; int h = len / 2;
      for (int k = 0; k < h; k++) {
        double wr = Math.Cos(a * k), wi = Math.Sin(a * k);
        for (int i = k; i < n; i += len) {
          int q = i + h;
          double xr = re[q] * wr - im[q] * wi, xi = re[q] * wi + im[q] * wr;
          re[q] = re[i] - xr; im[q] = im[i] - xi; re[i] += xr; im[i] += xi;
        }
      }
    }
  }
  // Sign of energy change across neighbouring bands and frames. Independent of volume and codec.
  public static uint[] Print(string path) {
    float[] x = Read(path);
    int frames = (x.Length - N) / Hop;
    double[] prev = null; var bits = new List<uint>();
    int[] edge = new int[Bands + 1];
    for (int i = 0; i <= Bands; i++) edge[i] = (int)Math.Round(150 * Math.Pow(4000.0 / 150, i / (double)Bands) * N / 11025);
    double[] win = new double[N];
    for (int i = 0; i < N; i++) win[i] = 0.5 - 0.5 * Math.Cos(2 * Math.PI * i / N);
    for (int f = 0; f < frames; f++) {
      double[] re = new double[N], im = new double[N];
      for (int i = 0; i < N; i++) re[i] = x[f * Hop + i] * win[i];
      FFT(re, im);
      double[] e = new double[Bands];
      for (int b = 0; b < Bands; b++) for (int k = edge[b]; k < Math.Max(edge[b] + 1, edge[b + 1]); k++) e[b] += re[k] * re[k] + im[k] * im[k];
      if (prev != null) {
        uint v = 0;
        for (int b = 0; b < 32; b++) if ((e[b] - e[b + 1]) - (prev[b] - prev[b + 1]) > 0) v |= 1u << b;
        bits.Add(v);
      }
      prev = e;
    }
    return bits.ToArray();
  }
  static int Pop(uint v) { v -= (v >> 1) & 0x55555555; v = (v & 0x33333333) + ((v >> 2) & 0x33333333); return (int)((((v + (v >> 4)) & 0x0F0F0F0F) * 0x01010101) >> 24); }
  // Lowest bit error rate over all shifts sharing at least six seconds: rate, shift s, shared s.
  public static double[] Best(uint[] a, uint[] b) {
    int need = (int)(6 * 11025.0 / Hop);
    double best = 1; int at = 0, shared = 0;
    for (int lag = -(b.Length - need); lag <= a.Length - need; lag++) {
      int s = Math.Max(0, lag), t = Math.Min(a.Length, b.Length + lag), n = t - s;
      if (n < need) continue;
      long err = 0;
      for (int i = s; i < t; i++) err += Pop(a[i] ^ b[i - lag]);
      double r = err / (32.0 * n);
      if (r < best) { best = r; at = lag; shared = n; }
    }
    return new double[] { best, at * Hop / 11025.0, shared * Hop / 11025.0 };
  }
}
'@

Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
$null = [Windows.Media.Transcoding.MediaTranscoder, Windows.Media, ContentType = WindowsRuntime]
$null = [Windows.Media.MediaProperties.MediaEncodingProfile, Windows.Media, ContentType = WindowsRuntime]
$ext = [WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 }
$opTask = $ext | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
$actTask = $ext | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncActionWithProgress`1' } | Select-Object -First 1
function Wait-Result($op, [type]$type) { $t = $opTask.MakeGenericMethod($type).Invoke($null, @($op)); $t.Wait(); $t.Result }
function ConvertTo-Wave([string]$source) {
    $wave = [IO.Path]::ChangeExtension($source, '.wav')
    [IO.File]::WriteAllBytes($wave, [byte[]]@())
    $in = Wait-Result ([Windows.Storage.StorageFile]::GetFileFromPathAsync($source)) ([Windows.Storage.StorageFile])
    $outFile = Wait-Result ([Windows.Storage.StorageFile]::GetFileFromPathAsync($wave)) ([Windows.Storage.StorageFile])
    $profile = [Windows.Media.MediaProperties.MediaEncodingProfile]::CreateWav([Windows.Media.MediaProperties.AudioEncodingQuality]::Low)
    $profile.Audio = [Windows.Media.MediaProperties.AudioEncodingProperties]::CreatePcm(11025, 1, 16)
    $ready = Wait-Result ([Windows.Media.Transcoding.MediaTranscoder]::new().PrepareFileTranscodeAsync($in, $outFile, $profile)) ([Windows.Media.Transcoding.PrepareTranscodeResult])
    if (-not $ready.CanTranscode) { throw "decode: $($ready.FailureReason)" }
    $actTask.MakeGenericMethod([double]).Invoke($null, @($ready.TranscodeAsync())).Wait()
    $wave
}
function Get-Key([string]$s) { (($s.ToLowerInvariant() -replace "[’']", '') -replace '[^\p{L}\p{Nd}]+', ' ').Trim() }
function Get-Clip([string]$url, [string]$name) {
    if ($url -notmatch '^https://(p\.scdn\.co|[a-z0-9.-]+\.itunes\.apple\.com|[a-z0-9.-]+\.mzstatic\.com)/') { throw 'unexpected clip host' }
    $file = Join-Path $Work $name
    for ($try = 1; ; $try++) { try { Invoke-WebRequest -UseBasicParsing $url -OutFile $file -TimeoutSec 20; break } catch { if ($try -ge 3) { throw }; Start-Sleep 2 } }
    ,[Clip]::Print((ConvertTo-Wave $file))
}

$songs = (Get-Content (Join-Path $root 'Luno\Playlists.json') -Raw -Encoding UTF8 | ConvertFrom-Json).lists[0].tracks | Select-Object -First $Count
$known = Get-Content (Join-Path $root "dist\v28\strict\apple-$Country.json") -Raw -Encoding UTF8 | ConvertFrom-Json
$prints = @{}; $rows = @(); $n = 0
try {
    foreach ($song in $songs) {
        $n++
        $row = [ordered]@{ N = $n; Title = $song.title; Artist = $song.artist; Apple = ''; Error = ''; Shift = ''; Shared = ''; Result = '' }
        try {
            $id = $song.link.Split('/')[-1]
            $page = (Invoke-WebRequest -UseBasicParsing "https://open.spotify.com/embed/track/$id" -TimeoutSec 20).Content
            $hit = [regex]::Match($page, '"audioPreview":\{"url":"([^"]+)"')
            if (-not $hit.Success) { throw 'Spotify gives no clip' }
            $a = Get-Clip $hit.Groups[1].Value "s$n.mp3"
            $prints["s$n"] = $a
            $ids = @($known.($song.link).match)
            if ($ids.Count -gt 0) {
                $found = @((Invoke-RestMethod "https://itunes.apple.com/lookup?id=$($ids -join ',')&country=$Country" -TimeoutSec 20).results)
            } else {
                $term = [uri]::EscapeDataString(($song.artist -split ', ')[0] + ' ' + $song.title)
                $found = @((Invoke-RestMethod "https://itunes.apple.com/search?term=$term&country=$Country&media=music&entity=song&limit=10" -TimeoutSec 20).results |
                    Where-Object { [Math]::Abs($_.trackTimeMillis - $song.durationMS) -le 4000 -and (Get-Key $_.artistName).Contains((Get-Key ($song.artist -split ', ')[0])) })
            }
            Start-Sleep -Milliseconds 3100
            $found = @($found | Where-Object previewUrl | Select-Object -First 3)
            if ($found.Count -eq 0) { $row.Result = 'no Apple candidate' }
            else {
                $best = $null
                foreach ($f in $found) {
                    $b = Get-Clip $f.previewUrl "a$n-$($f.trackId).m4a"
                    $prints["a$n"] = $b
                    $score = [Clip]::Best($a, $b)
                    if ($null -eq $best -or $score[0] -lt $best[0]) { $best = $score; $row.Apple = "$($f.trackId) $($f.trackName)" }
                }
                $row.Error = [Math]::Round($best[0], 3); $row.Shift = [Math]::Round($best[1], 2); $row.Shared = [Math]::Round($best[2], 1)
                $row.Result = if ($best[0] -lt $Limit) { 'same sound' } else { 'no overlap or different' }
            }
        } catch { $row.Result = 'error: ' + $_.Exception.GetBaseException().Message }
        $rows += [pscustomobject]$row
        "$n/$Count  $($row.Result)  $($row.Error)  shift=$($row.Shift)  $($song.title)"
    }
    # Controls: every Spotify clip against every other song's Apple clip, slowed versions included.
    $wrong = 0; $low = 1.0; $checks = 0; $pair = ''; $versions = @()
    for ($i = 1; $i -le $songs.Count; $i++) { for ($j = 1; $j -le $songs.Count; $j++) {
        if ($i -eq $j -or -not $prints.ContainsKey("s$i") -or -not $prints.ContainsKey("a$j")) { continue }
        $r = [Clip]::Best($prints["s$i"], $prints["a$j"])[0]; $checks++
        $name = "$($songs[$i-1].title) / $($songs[$j-1].title)"
        if ($r -lt $low) { $low = $r; $pair = $name }
        if ($r -lt $Limit) { $wrong++; "FALSE MATCH $([Math]::Round($r,3)) $name" }
        $x = (Get-Key $songs[$i-1].title) -replace ' (super |ultra )?slowed$', ''; $y = (Get-Key $songs[$j-1].title) -replace ' (super |ultra )?slowed$', ''
        if ($x -eq $y) { $versions += "$([Math]::Round($r,3)) $name" }
    } }
    $versions | ForEach-Object { "VERSION PAIR $_" }
    $rows | Group-Object Result | ForEach-Object { "TOTAL $($_.Name): $($_.Count)" }
    "CONTROL different recordings: $checks pairs, false matches $wrong, lowest error $([Math]::Round($low,3)) ($pair), limit $Limit"
    New-Item -ItemType Directory -Force (Split-Path $Out) | Out-Null
    $rows | Export-Csv $Out -NoTypeInformation -Encoding UTF8 -Delimiter ';'
} finally { Remove-Item -Recurse -Force $Work -ErrorAction SilentlyContinue }
