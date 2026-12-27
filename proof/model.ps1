# Proof only. Puts the voice model where the app looks for it, from the addresses and with the hashes the app has in WindowsVoiceModels.swift.
$ErrorActionPreference = 'Stop'
$to = "$env:LOCALAPPDATA\Versailles\parakeet-tdt-0.6b-v3"; New-Item -ItemType Directory $to -Force | Out-Null
$from = 'https://huggingface.co/csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8/resolve/47ae16ffe8296c615b38407145d645adf5f9e8c0'
$engine = 'sherpa-onnx-v1.12.36-win-x64-shared-MT-Release-no-tts'
function Get-Checked([string]$url, [string]$file, [string]$hash) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    curl.exe -sSfL --retry 3 --connect-timeout 20 --max-time 240 -o $file $url; if ($LASTEXITCODE) { throw "could not download $url" }
    "$(Split-Path $file -Leaf): $((Get-Item $file).Length) bytes in $([int]$clock.Elapsed.TotalSeconds) s"
    if ((Get-FileHash $file).Hash -ne $hash) { throw "$file is not the expected one" }
}
Get-Checked "https://github.com/k2-fsa/sherpa-onnx/releases/download/v1.12.37/$engine.tar.bz2" "$env:RUNNER_TEMP\engine.tar.bz2" '8b0cc5f24d10af06b344a3b75b8c282e9b57521dc37ce3c3b306a9bb929aff20'
# As the app does it (`WindowsVoiceModels.download`), with a limit: this Windows may not open bz2 by itself.
$tar = "$env:SystemRoot\System32\tar.exe"; & $tar --version; "bzip2 here: $((Get-Command bzip2 -ErrorAction SilentlyContinue).Source)"
Copy-Item "$env:RUNNER_TEMP\engine.tar.bz2" "$to\engine.tar.bz2"
$parts = 'sherpa-onnx-c-api.dll', 'onnxruntime.dll'
$inside = ($parts | ForEach-Object { '"{0}/lib/{1}"' -f $engine, $_ }) -join ' '
$run = Start-Process $tar -ArgumentList "-xf engine.tar.bz2 --strip-components 2 $inside" -WorkingDirectory $to -PassThru -NoNewWindow
[void]$run.Handle
if ($run.WaitForExit(60000)) { "PROOF tar of the app: code $($run.ExitCode)" } else { taskkill /T /F /PID $run.Id | Out-Null; 'PROOF tar of the app: still going after 60 s' }
Remove-Item "$to\engine.tar.bz2" -ErrorAction SilentlyContinue
$hashes = @{ 'sherpa-onnx-c-api.dll' = 'd349dfe3b1e05cd8fdafa79b990cb1e7c7c3b6b74bb04e5612a2f2132aa85345'; 'onnxruntime.dll' = '102e19d55820d7609bb6deb67074a0a6cbfabb6be474b9b3013022b1459b71c7' }
function Test-Parts { -not ($parts | Where-Object { -not (Test-Path "$to\$_") -or (Get-FileHash "$to\$_").Hash -ne $hashes[$_] }) }
"PROOF the engine after the tar of the app: $(Test-Parts)"
if (-not (Test-Parts)) {
    python -c "import sys, tarfile, shutil; t = tarfile.open(sys.argv[1]); [shutil.copyfileobj(t.extractfile(sys.argv[3] + '/lib/' + n), open(sys.argv[2] + '/' + n, 'wb')) for n in sys.argv[4:]]" "$env:RUNNER_TEMP\engine.tar.bz2" $to $engine @parts
    if ($LASTEXITCODE -or -not (Test-Parts)) { throw 'the engine did not unpack' }
}
Get-Checked "$from/tokens.txt" "$to\tokens.txt" 'd58544679ea4bc6ac563d1f545eb7d474bd6cfa467f0a6e2c1dc1c7d37e3c35d'
Get-Checked "$from/joiner.int8.onnx" "$to\joiner.int8.onnx" 'cbd02f3696e9944970111fb439d9c3fd365a80374565f13f2b9c7007d253fc98'
Get-Checked "$from/decoder.int8.onnx" "$to\decoder.int8.onnx" '0222a86147299d4dee90edf95b6d13827edb42ad8b7c9cf0b2582f030937c0b5'
Get-Checked "$from/encoder.int8.onnx" "$to\encoder.int8.onnx" '269c3819b33395c9a85b68afa6378d76cb52ccb2f38cb9e657285c23e0a1ebe8'
Get-ChildItem $to | Format-Table Name, Length
