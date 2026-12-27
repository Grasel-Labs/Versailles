param([string]$Do, [string]$Name = "tela", [string]$Folder)
$ErrorActionPreference = "Stop"
$App = "$env:LOCALAPPDATA\Programs\Versailles"; $Exe = "$App\Versailles.exe"
$Data = "$env:LOCALAPPDATA\Versailles"; $Plist = "$env:LOCALAPPDATA\Versailles.exe.plist"
$RunKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
$Mine = "$Folder\r\candidata-minha"
Add-Type -AssemblyName System.Drawing, System.Windows.Forms
Add-Type @"
using System; using System.Runtime.InteropServices;
public static class Win {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindowW(string kind, string title);
    // Here and not in the script: PowerShell turns "no title" into "an empty title".
    public static IntPtr Find(string kind) { return FindWindowW(kind, null); }
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
}
"@
[void][Win]::SetProcessDPIAware()
$script:wrong = 0
function Check([string]$what, $isTrue) { if ($isTrue) { "certo:  $what" } else { $script:wrong++; "ERRADO: $what" } }
function Wait-For([scriptblock]$what, [double]$seconds = 15) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do { if (& $what) { return $true }; Start-Sleep -Milliseconds 100 } while ($clock.Elapsed.TotalSeconds -lt $seconds)
    return $false
}
function Test-Shown([string]$kind) { $window = [Win]::Find($kind); $window -ne [IntPtr]::Zero -and [Win]::IsWindowVisible($window) }
function Test-IsOpen { [Win]::Find("VersaillesTray") -ne [IntPtr]::Zero }
function Get-Start { (Get-ItemProperty $RunKey -ErrorAction SilentlyContinue).Versailles }
function Take-Picture([string]$name) {
    New-Item -ItemType Directory "$Folder\r\folhas" -Force | Out-Null
    $area = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $picture = New-Object Drawing.Bitmap $area.Width, $area.Height
    $drawing = [Drawing.Graphics]::FromImage($picture)
    $drawing.CopyFromScreen($area.Location, [Drawing.Point]::Empty, $area.Size)
    $picture.Save("$Folder\r\folhas\candidata-$name.png")
    $drawing.Dispose(); $picture.Dispose()
    "foto candidata-$name.png"
}
switch ($Do) {
    "abre" {
        if ((Test-Path $App) -or (Get-Start) -or (Test-IsOpen) -or (Test-Path "$Data.antes") -or (Test-Path "$Plist.antes")) { "PAREI: ja ha um Versailles instalado aqui. Nada foi tocado."; exit 2 }
        New-Item -ItemType File $Mine -Force | Out-Null
        # What older tests left waits aside, and `fecha` puts it back.
        foreach ($one in $Data, $Plist) { if (Test-Path $one) { Move-Item $one "$one.antes"; "guardado: $one" } }
        $setup = Start-Process "$Folder\inst\Versailles-Setup-0.3.0.exe" "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LANG=brazilianportuguese /TASKS=desktopicon" -PassThru
        [void]$setup.Handle
        if (-not $setup.WaitForExit(60000)) { "ERRADO: o instalador nao terminou em 60 s"; exit 1 }
        Check "instalou (codigo $($setup.ExitCode))" ($setup.ExitCode -eq 0 -and (Test-Path $Exe))
        Start-Process $Exe
        Check "aberto pela pessoa, a primeira tela vem na frente" (Wait-For { (Test-Shown "VersaillesSettingsWindow") -and [Win]::GetForegroundWindow() -eq [Win]::Find("VersaillesSettingsWindow") })
        Start-Sleep -Milliseconds 600
        Take-Picture "1-primeira-tela"
    }
    "foto" { Check "o app continua aberto" (Test-IsOpen); Take-Picture $Name }
    "fecha" {
        if (-not (Test-Path $Mine)) { "PAREI: nao fui eu que instalei. Nada foi tocado."; exit 2 }
        Start-Process "$App\unins000.exe" "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART"
        Check "saiu o programa" (Wait-For { -not (Test-Path $App) -and -not (Test-IsOpen) } 40)
        # Without /erase=1: it would also delete keys that are not of this session.
        if (-not $script:wrong) {
            foreach ($one in $Data, $Plist) {
                if (Test-Path $one) { Remove-Item $one -Recurse -Force }
                if (Test-Path "$one.antes") { Move-Item "$one.antes" $one }
            }
        }
        if (-not $script:wrong) { Remove-Item $Mine }
    }
    default { "use abre, foto ou fecha"; exit 1 }
}
exit $script:wrong
