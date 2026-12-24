$ErrorActionPreference = "Stop"

$Tern = Join-Path $env:LOCALAPPDATA "Programs\Tern\tern.exe"
$DefaultPipe = "tern-$env:USERNAME"
$SelectionVars = "TERN_PANE", "TERN_PANE_SOCKET", "TERN_WINDOW_KEY", "TERN_WINDOW_SOCKET"
$SubprocessTimeoutMs = 30000

class ForkError : Exception {
    ForkError([string] $message) : base($message) {}
}

function Get-PipeName {
    $configured = $env:TERN_DAEMON_SOCKET
    if (!$configured) { return $DefaultPipe }
    return $configured -replace '^\\\\\.\\pipe\\', ''
}

function Get-WindowKey($snapshot) {
    $windows = @($snapshot.clients | Where-Object { $_.kind -eq "window" } | ForEach-Object { $_.window } | Sort-Object -Unique)
    if ($windows.Count -ne 1) { throw [ForkError]::new("expected exactly one Tern window, found $($windows.Count)") }
    if ($windows[0] -isnot [string] -or $windows[0] -notmatch '^[A-Za-z0-9_-]*$') {
        throw [ForkError]::new("Tern reported an unusable window key: $($windows[0])")
    }
    return $windows[0]
}

function Get-FocusedPane($snapshot) {
    $focused = @(
        foreach ($session in @($snapshot.sessions)) {
            if ($session.shown -ne $true) { continue }
            foreach ($tab in @($session.tabs)) {
                if ($tab.shown -ne $true) { continue }
                @($tab.blocks) | Where-Object { $_.focused -eq $true }
            }
        }
    )
    if ($focused.Count -ne 1) {
        throw [ForkError]::new("expected exactly one focused block in the shown tab of a shown session, found $($focused.Count)")
    }
    $paneId = $focused[0].id
    if ($paneId -isnot [int] -and $paneId -isnot [long]) {
        throw [ForkError]::new("focused block has no pane id: $($focused[0] | ConvertTo-Json -Compress)")
    }
    return $paneId
}

function Invoke-Tern([string] $pipeName, [string] $arguments) {
    $start = [Diagnostics.ProcessStartInfo]::new($Tern, $arguments)
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = [Text.Encoding]::UTF8
    foreach ($name in $SelectionVars) { $start.EnvironmentVariables.Remove($name) }
    $start.EnvironmentVariables["TERN_DAEMON_SOCKET"] = "\\.\pipe\$pipeName"
    try {
        $process = [Diagnostics.Process]::Start($start)
    } catch {
        throw [ForkError]::new("could not run ${Tern}: $($_.Exception.Message)")
    }
    $stdout = $process.StandardOutput.ReadToEndAsync()
    $stderr = $process.StandardError.ReadToEndAsync()
    if (!$process.WaitForExit($SubprocessTimeoutMs)) {
        $process.Kill()
        throw [ForkError]::new("``tern $arguments`` timed out after $($SubprocessTimeoutMs / 1000)s")
    }
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) {
        $detail = $stderr.Result.Trim()
        if (!$detail) { $detail = $stdout.Result.Trim() }
        if (!$detail) { $detail = "no output" }
        throw [ForkError]::new("``tern $arguments`` failed ($($process.ExitCode)): $detail")
    }
    try {
        $answer = $stdout.Result | ConvertFrom-Json
    } catch {
        throw [ForkError]::new("``tern $arguments`` printed invalid JSON: $($_.Exception.Message)")
    }
    if ($answer -isnot [pscustomobject]) {
        throw [ForkError]::new("``tern $arguments`` printed a JSON value that is not an object")
    }
    return $answer
}

function Invoke-Fork {
    $pipeName = Get-PipeName
    $windowKey = Get-WindowKey (Invoke-Tern $pipeName "inspect --json")
    $window = "--window `"$windowKey`""
    $paneId = Get-FocusedPane (Invoke-Tern $pipeName "inspect --json $window")
    $opened = Invoke-Tern $pipeName "new tab --json $window -- tern-omp-fork $paneId"
    if ($opened.block -isnot [int] -and $opened.block -isnot [long]) {
        throw [ForkError]::new("``tern new tab`` returned no block id: $($opened | ConvertTo-Json -Compress)")
    }
    $null = Invoke-Tern $pipeName "focus $($opened.block) --json $window"
    return "Forked the omp session in pane $paneId into a new tab."
}

try {
    $message = Invoke-Fork
} catch [ForkError] {
    Write-Output "omp-fork: $($_.Exception.Message)"
    exit 1
}
Write-Output $message
exit 0
