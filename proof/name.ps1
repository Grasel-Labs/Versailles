# Proof only. Plays the forty calls of the Linux table to the installed app, as it is today and with the opening sentence of Linux,
# one after the other, so that a slow moment of this machine falls on both alike.
param([string]$App, [int]$Part, [int]$Parts = 5, [int]$Times = 3, [string]$Out)
$ErrorActionPreference = 'Stop'
$sound = Join-Path $PSScriptRoot 'sound'
New-Item -ItemType Directory $Out -Force | Out-Null
$script = Join-Path $Out 'script.json'; [IO.File]::WriteAllText($script, '{"version": 1}')
$env:VERSAILLES_AGENT_TEST = '1'; $env:VERSAILLES_AGENT_TEST_PROVIDER = $script; $env:VERSAILLES_AGENT_TEST_TIMEOUT = '60'
$csv = Join-Path $Out 'runs.csv'
$all = @(Get-ChildItem $sound -Filter *.wav | Sort-Object Name | ForEach-Object BaseName)
$names = @(0..($all.Count - 1) | Where-Object { $_ % $Parts -eq $Part } | ForEach-Object { $all[$_] })
"$($all.Count) recordings, here: $names"
$ways = 'today', 'opening'
foreach ($turn in 1..$Times) { foreach ($name in $names) { foreach ($shift in 0..1) {
    $way = $ways[($shift + $turn) % 2]; $language = $name.Substring(0, 2)
    $env:VERSAILLES_PROOF_NAME = $way; $env:VERSAILLES_PROOF_LANGUAGE = $language; $env:VERSAILLES_PROOF_OPENING = Join-Path $sound "opening-$language.s16"
    $report = Join-Path $Out "$name-$way-$turn"
    $run = Start-Process $App -ArgumentList "--agent-test-audio `"$sound\$name.wav`" --agent-test-audio-mode wake --agent-test-voice parakeet --agent-test-report `"$report`"" -PassThru
    [void]$run.Handle
    if (-not $run.WaitForExit(120000)) { $run.Kill(); $code = 'hung' } else { $code = $run.ExitCode }
    $said = @(); $lines = @()
    if (Test-Path "$report\result.json") { $said = @((Get-Content "$report\result.json" -Raw -Encoding utf8 | ConvertFrom-Json).audio.utterances) }
    foreach ($log in "$report\log.txt", "$report\.log.raw") { if (Test-Path $log) { $lines = Get-Content $log -Encoding utf8; break } }
    $opened = [bool]($said | Where-Object openedPill); $action = ($said | Where-Object action | ForEach-Object action) -join ' / '
    $heard = ($said | ForEach-Object { "[$($_.heard)]" }) -join ' '; $reason = ($said | Where-Object reason | ForEach-Object reason) -join ' / '
    [pscustomobject]@{ name = $name; way = $way; turn = $turn; code = $code; opened = $opened; heard = $heard; action = $action; reason = $reason
        actionMs = ($said | Where-Object { $null -ne $_.firstActionMs } | Select-Object -First 1).firstActionMs } | Export-Csv $csv -Append -Encoding utf8
    "$name $way $turn code=$code opened=$opened heard=$heard action='$action' reason='$reason'"
    if ($turn -eq 1 -and $shift -eq 1 -and $name -eq $names[0] -and -not (Get-ChildItem $Out -Recurse -Filter result.json)) { throw 'the app wrote no report' }
    Get-ChildItem $report -Filter *.png -ErrorAction SilentlyContinue | Remove-Item
    # What the request opened goes, so the next one finds the same desktop.
    Get-Process CalculatorApp, win32calc, calc -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    (New-Object -ComObject Shell.Application).Windows() | ForEach-Object { $_.Quit() }
} } }
