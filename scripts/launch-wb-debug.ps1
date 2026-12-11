# Launch WorkBuddy in debug mode, fully detached from the caller console.
# Using Start-Process (ShellExecuteEx) so the child does NOT inherit the
# parent console -- otherwise closing the .bat window can take WB down with it
# and WB's NetLog would flood the console.
$ErrorActionPreference = 'Stop'

$exe = 'C:\Users\anguscui\AppData\Local\Programs\WorkBuddy\WorkBuddy.exe'

if (-not (Test-Path $exe)) {
    Write-Output ('ERROR: not found -> ' + $exe)
    exit 4
}

$already = @(Get-Process -Name WorkBuddy -ErrorAction SilentlyContinue)
if ($already.Count -gt 0) {
    Write-Output ('SKIP: WorkBuddy already running, PID=' + ($already[0].Id))
    exit 0
}

try {
    $p = Start-Process -FilePath $exe `
        -ArgumentList '--remote-debugging-address=127.0.0.1', '--remote-debugging-port=9222' `
        -PassThru -WindowStyle Normal
    Write-Output ('LAUNCHED: PID=' + $p.Id)
    exit 0
}
catch {
    Write-Output ('ERROR: ' + $_.Exception.Message)
    exit 5
}
