# Proof only. Plays each recording to the installed app, called by name, in the three ways, one after another, so that a slow moment
# of this machine falls on the three alike.
param([string]$App, [string[]]$Names, [int]$Times = 8, [string]$Out)
$ErrorActionPreference = 'Stop'
$sound = Join-Path $PSScriptRoot 'sound'
New-Item -ItemType Directory $Out -Force | Out-Null
$script = Join-Path $Out 'script.json'; [IO.File]::WriteAllText($script, '{"version": 1}')
$env:VERSAILLES_AGENT_TEST = '1'; $env:VERSAILLES_AGENT_TEST_PROVIDER = $script; $env:VERSAILLES_AGENT_TEST_TIMEOUT = '60'
$env:VERSAILLES_PROOF_OPENING = Join-Path $sound 'opening.s16'
$csv = Join-Path $Out 'runs.csv'
'name,way,turn,code,opened,heard,finalMs,routeMs,actionMs,action,reason,recognitions,reads' | Set-Content $csv -Encoding utf8
$ways = 'today', 'pause', 'opening'
foreach ($turn in 1..$Times) { foreach ($name in $Names) { foreach ($shift in 0..2) {
    $way = $ways[($shift + $turn) % 3]
    $env:VERSAILLES_PROOF_NAME = $way
    $report = Join-Path $Out "$name-$way-$turn"
    $run = Start-Process $App -ArgumentList "--agent-test-audio `"$sound\$name.wav`" --agent-test-audio-mode wake --agent-test-voice parakeet --agent-test-report `"$report`"" -PassThru
    [void]$run.Handle
    if (-not $run.WaitForExit(120000)) { $run.Kill(); $code = 'hung' } else { $code = $run.ExitCode }
    $said = $null; $lines = @()
    if (Test-Path "$report\result.json") { $said = (Get-Content "$report\result.json" -Raw -Encoding utf8 | ConvertFrom-Json).audio.utterances | Select-Object -First 1 }
    foreach ($log in "$report\log.txt", "$report\.log.raw") { if (Test-Path $log) { $lines = Get-Content $log -Encoding utf8; break } }
    $ends = @($lines | Select-String 'wake recognition (end=\S+).*(partials=\d+).*(finishMs=\S+)' | ForEach-Object { $_.Matches[0].Groups[1, 2, 3].Value -join ' ' })
    $reads = @($lines | Select-String 'proof: read (\d+) ms in (\d+) ms' | ForEach-Object { $_.Matches[0].Groups[1].Value + ':' + $_.Matches[0].Groups[2].Value })
    [pscustomobject]@{ name = $name; way = $way; turn = $turn; code = $code; opened = $said.openedPill; heard = $said.heard; finalMs = $said.finalMs; routeMs = $said.routeMs
        actionMs = $said.firstActionMs; action = $said.action; reason = $said.reason; recognitions = $ends -join ' | '; reads = $reads -join ' ' } | Export-Csv $csv -Append -Encoding utf8
    "$name $way $turn code=$code opened=$($said.openedPill) heard='$($said.heard)' final=$($said.finalMs) route=$($said.routeMs) action=$($said.firstActionMs) $($ends -join ' | ') reads=$($reads -join ' ') $($said.reason)"
    if (-not $said.openedPill) { $lines | Select-Object -Last 14 | ForEach-Object { "      $_" } }
    if ($turn -eq 1 -and $shift -eq 2 -and $name -eq $Names[0] -and -not (Get-ChildItem $Out -Recurse -Filter result.json)) { throw 'the app wrote no report' }
    Get-ChildItem $report -Filter *.png -ErrorAction SilentlyContinue | Remove-Item
    # What the request opened goes, so the next one finds the same desktop.
    Get-Process CalculatorApp, win32calc, calc -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    (New-Object -ComObject Shell.Application).Windows() | ForEach-Object { $_.Quit() }
} } }
