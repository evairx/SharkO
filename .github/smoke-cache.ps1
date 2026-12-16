# Cache-first smoke test. v1\ is main built as 0.0.1 (engine contract 1, writes launcher.log),
# v2\ this branch built as 0.0.2. Both talk to .github/smoke-cache/server.py on 127.0.0.1:8765.
$ErrorActionPreference = 'Continue'
Add-Type @"
using System; using System.Text; using System.Runtime.InteropServices; using System.Collections.Generic;
public static class Wins {
  delegate bool EnumProc(IntPtr h, IntPtr p);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr p);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  public static int Count(uint pid) {
    int n = 0;
    EnumWindows((h, p) => { uint q; GetWindowThreadProcessId(h, out q);
      if (q == pid && IsWindowVisible(h)) { var c = new StringBuilder(256); GetClassName(h, c, 256);
        if (c.ToString() != "ConsoleWindowClass") n++; }
      return true; }, IntPtr.Zero);
    return n;
  }
}
"@
Add-Type -AssemblyName System.Windows.Forms,System.Drawing
function Shot($label) {
  $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
  $g = [System.Drawing.Graphics]::FromImage($bmp); $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
  $ms = New-Object System.IO.MemoryStream
  $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
  Write-Host "B64START $label"; Write-Host ([Convert]::ToBase64String($ms.ToArray())); Write-Host "B64END"
}

$work = Join-Path $PWD 'smoke'
New-Item -ItemType Directory -Force $work | Out-Null
$sets = Join-Path $work 'sets'
$state = Join-Path $work 'state.json'
$reqlog = Join-Path $work 'requests.log'
$realLocal = $env:LOCALAPPDATA
$script:fails = 0
$name = 'app-html-dev'
$contracts = @{
  '0.0.1' = @{ exe_contract = 2; min_exe = 1; engine_contract = 1; min_engine = 1 }
  '0.0.2' = @{ exe_contract = 2; min_exe = 1; engine_contract = 2; min_engine = 1 }
}
$i = 0
foreach ($v in '0.0.1', '0.0.2') {
  $i++
  $d = Join-Path $sets $v; New-Item -ItemType Directory -Force $d | Out-Null
  Copy-Item "v$i\$name.exe" "$d\app.exe"; Copy-Item "v$i\$name.dll" "$d\core.dll"
  Copy-Item "v$i\$name.pak" "$d\assets.pak"; Copy-Item "v$i\$name.engine.dll" "$d\engine.dll"
  Get-ChildItem $d | % { Write-Host ("{0} {1}: {2} bytes" -f $v, $_.Name, $_.Length) }
}
function Sha($p) { if (Test-Path $p) { (Get-FileHash $p).Hash } else { '' } }
function SetState($ver) { [IO.File]::WriteAllText($state, (@{ current = $ver; contracts = $contracts[$ver]; cut = @() } | ConvertTo-Json -Compress)) }
function ClearReqs { Set-Content $reqlog '' }
function Reqs { if (Test-Path $reqlog) { @(Get-Content $reqlog | ? { $_ }) } else { @() } }
function Root($local) { Join-Path $local $name }
function Manifest($local, $folder) {
  $f = Join-Path (Root $local) "$folder\manifest"
  if (Test-Path $f) { (Get-Content $f | ? { $_ -like 'version=*' }) -replace 'version=', '' } else { '' }
}
function Logs($local) { @(Get-ChildItem (Root $local) -Recurse -Force -Include *.log, *.txt -ErrorAction SilentlyContinue | % { $_.FullName.Substring((Root $local).Length + 1) }) }
function Check($label, [bool]$ok, $detail) {
  if (-not $ok) { $script:fails++ }
  Write-Host ("RESULT {0}: {1} => {2}" -f $label, $detail, $(if ($ok) { 'OK' } else { 'FAIL' }))
}
function NewDir($n, $exeFrom) { $d = Join-Path $work $n; New-Item -ItemType Directory -Force $d | Out-Null; Copy-Item $exeFrom "$d\$name.exe"; return $d }
function Kill($p) { if ($p -and -not $p.HasExited) { Stop-Process -Id $p.Id -Force }; Get-Process $name -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep -Seconds 2 }

# Starts the exe and times, from the start: its window on screen, core.dll loaded, d3d11.dll loaded.
# Takes a picture right after the window shows.
function Run($dir, $local, $label, $sec) {
  New-Item -ItemType Directory -Force $local | Out-Null
  $env:LOCALAPPDATA = $local
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $p = Start-Process -FilePath "$dir\$name.exe" -WorkingDirectory $dir -PassThru
  $env:LOCALAPPDATA = $realLocal
  $t = @{ window = -1; core = -1; d3d11 = -1 }
  $shot = $false
  while ($sw.Elapsed.TotalSeconds -lt $sec -and -not $p.HasExited -and $t.d3d11 -lt 0) {
    if ($t.window -lt 0 -and [Wins]::Count($p.Id) -gt 0) { $t.window = $sw.ElapsedMilliseconds }
    if ($t.window -ge 0 -and -not $shot -and $sw.ElapsedMilliseconds -ge $t.window + 150) { Shot "$label-first-frame"; $shot = $true }
    $p.Refresh()
    $mods = try { @($p.Modules | % { $_.ModuleName }) } catch { @() }
    if ($t.core -lt 0 -and $mods -contains 'core.dll') { $t.core = $sw.ElapsedMilliseconds }
    if ($t.d3d11 -lt 0 -and $mods -contains 'd3d11.dll') { $t.d3d11 = $sw.ElapsedMilliseconds }
    Start-Sleep -Milliseconds 20
  }
  Write-Host ("TIMES {0}: ventana {1} ms, core.dll {2} ms, d3d11 {3} ms" -f $label, $t.window, $t.core, $t.d3d11)
  return @{ p = $p; t = $t }
}

$server = Start-Process python -ArgumentList @("$PWD\.github\smoke-cache\server.py", $state) -PassThru -WindowStyle Hidden
SetState '0.0.1'; Start-Sleep -Seconds 2

# --- A. An install of the old version (main as 0.0.1): first run, then a cache hit (the "before").
$L = Join-Path $work 'L'
$D1 = NewDir 'D1' 'v1\app-html-dev.exe'
ClearReqs
$r = Run $D1 $L 'A_old_first' 90
Check 'A_old_install' ($r.t.d3d11 -ge 0 -and (Manifest $L 'latest') -eq '0.0.1') ("latest={0}" -f (Manifest $L 'latest'))
Kill $r.p
ClearReqs
$r = Run $D1 $L 'A_old_cache_hit' 90
Check 'A_old_cache_hit' ($r.t.d3d11 -ge 0 -and ((Reqs) -match 'v=latest').Count -eq 0) ("requests={0}" -f (Reqs).Count)
Kill $r.p
Write-Host ("Logs after the old exe: {0}" -f ((Logs $L) -join ', '))

# --- B. Release 0.0.2 is out; the user runs the new exe with the old engine in latest\ and a fresh
# cache naming 0.0.1. The exe writes its own engine over the old one, the cache is stale (older than
# the exe), core and pak come down, the old log files go.
SetState '0.0.2'
Set-Content (Join-Path (Root $L) 'golayout.log') 'x'
$D2 = NewDir 'D2' 'v2\app-html-dev.exe'
ClearReqs
$r = Run $D2 $L 'B_new_exe_old_cache' 90
$q = Reqs
$lat = Join-Path (Root $L) 'latest'
$okB = $r.t.d3d11 -ge 0 -and ($q -match 'v=latest').Count -ge 1 -and ($q -match 'f=core.dll').Count -eq 1 -and ($q -match 'f=assets.pak').Count -eq 1 -and
  ($q -match 'f=engine.dll').Count -eq 0 -and (Manifest $L 'latest') -eq '0.0.2' -and (Sha "$lat\engine.dll") -eq (Sha "$sets\0.0.2\engine.dll") -and (Logs $L).Count -eq 0
Check 'B_new_exe_old_cache' $okB ("latest={0} engine_v2={1} requests=[{2}] logs=[{3}]" -f (Manifest $L 'latest'), ((Sha "$lat\engine.dll") -eq (Sha "$sets\0.0.2\engine.dll")), ($q -join '; '), ((Logs $L) -join ', '))
Kill $r.p

# --- C. Cache hit with the new exe (the "after"): no request, core at once, spinner only.
ClearReqs
$r = Run $D2 $L 'C_new_cache_hit' 90
Check 'C_new_cache_hit' ($r.t.d3d11 -ge 0 -and (Reqs).Count -eq 0 -and (Logs $L).Count -eq 0) ("requests={0} logs=[{1}]" -f (Reqs).Count, ((Logs $L) -join ', '))
Kill $r.p

# --- D. The Worker names a version older than the exe (versions reset): no downgrade.
SetState '0.0.1'
Remove-Item (Join-Path (Root $L) 'data\cache.db*') -Force
ClearReqs
$r = Run $D2 $L 'D_worker_older' 90
$q = Reqs
Check 'D_no_downgrade' ($r.t.d3d11 -ge 0 -and ($q -match 'f=').Count -eq 0 -and (Manifest $L 'latest') -eq '0.0.2') ("latest={0} requests=[{1}]" -f (Manifest $L 'latest'), ($q -join '; '))
Kill $r.p

Stop-Process -Id $server.Id -Force
Get-ChildItem (Root $L) -Recurse -Force | % { Write-Host ("  {0}" -f $_.FullName.Substring((Root $L).Length + 1)) }
Write-Host "FAILS $($script:fails)"
if ($script:fails -gt 0) { exit 1 }
