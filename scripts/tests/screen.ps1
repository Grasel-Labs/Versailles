# A picture of the screen every second, until Stop-Watching.
$folder = (New-Item -ItemType Directory "$env:RUNNER_TEMP\pictures" -Force).FullName
$watching = Start-Job -ArgumentList $args[0], $folder {
    param($name, $folder)
    Add-Type -AssemblyName System.Drawing
    for ($n = 0; $n -lt 90; $n++) {
        $image = New-Object System.Drawing.Bitmap 1920, 1080
        $pen = [System.Drawing.Graphics]::FromImage($image)
        try { $pen.CopyFromScreen(0, 0, 0, 0, $image.Size) } catch {}
        $image.Save(("{0}\screen-{1}-{2:00}.jpg" -f $folder, $name, $n), [System.Drawing.Imaging.ImageFormat]::Jpeg)
        $pen.Dispose(); $image.Dispose()
        Start-Sleep -Seconds 1
    }
}
function Stop-Watching { Stop-Job $watching; Receive-Job $watching -ErrorAction SilentlyContinue; Remove-Job $watching -Force }
