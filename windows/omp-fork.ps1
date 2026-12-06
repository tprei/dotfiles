$ErrorActionPreference = "Stop"

$Tern = Join-Path $env:LOCALAPPDATA "Programs\Tern\tern.exe"
$DefaultPipe = "tern-$env:USERNAME"
$SelectionVars = "TERN_PANE", "TERN_PANE_SOCKET", "TERN_WINDOW_KEY", "TERN_WINDOW_SOCKET"
$ConnectTimeoutMs = 10000
$IoTimeoutMs = 30000
$SubprocessTimeoutMs = 30000
$MaxFrameBytes = 256 -shl 20
$ForkRequestId = 1

class ForkError : Exception {
    ForkError([string] $message) : base($message) {}
}

function Get-PipeName {
    $configured = $env:TERN_DAEMON_SOCKET
    if (!$configured) { return $DefaultPipe }
    return $configured -replace '^\\\\\.\\pipe\\', ''
}

function Read-Exact($stream, [int] $count) {
    $buffer = New-Object byte[] $count
    $offset = 0
    while ($offset -lt $count) {
        $task = $stream.ReadAsync($buffer, $offset, $count - $offset)
        if (!$task.Wait($IoTimeoutMs)) { throw [ForkError]::new("Tern did not answer within $($IoTimeoutMs / 1000)s") }
        if ($task.Result -eq 0) { throw [ForkError]::new("Tern closed the connection mid-frame ($offset of $count bytes read)") }
        $offset += $task.Result
    }
    return ,$buffer
}

function Receive-Frame($stream) {
    $length = [BitConverter]::ToUInt32((Read-Exact $stream 4), 0)
    if ($length -gt $MaxFrameBytes) { throw [ForkError]::new("Tern sent a $length-byte frame (limit $MaxFrameBytes)") }
    $payload = Read-Exact $stream ([int] $length)
    try {
        $message = [Text.UTF8Encoding]::new($false, $true).GetString($payload) | ConvertFrom-Json
    } catch {
        throw [ForkError]::new("Tern sent a frame that is not valid UTF-8 JSON: $($_.Exception.Message)")
    }
    if ($message -isnot [pscustomobject]) { throw [ForkError]::new("Tern sent a frame that is not a JSON object") }
    return $message
}

function Send-Frame($stream, $message) {
    $payload = [Text.Encoding]::UTF8.GetBytes(($message | ConvertTo-Json -Compress -Depth 5))
    $frame = [BitConverter]::GetBytes([uint32] $payload.Length) + $payload
    $task = $stream.WriteAsync($frame, 0, $frame.Length)
    if (!$task.Wait($IoTimeoutMs)) { throw [ForkError]::new("Tern did not accept a request within $($IoTimeoutMs / 1000)s") }
    $stream.Flush()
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
    [void](Get-WindowKey $snapshot)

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

    $entries = @($snapshot.panes | Where-Object { $_.pane -eq $paneId })
    if ($entries.Count -eq 0) { throw [ForkError]::new("focused pane $paneId is missing from the daemon's pane list") }
    $sessionFile = $entries[0].omp_session_file
    if ($sessionFile -isnot [string] -or !$sessionFile) {
        throw [ForkError]::new("focused pane $paneId has no omp_session_file (not an omp session)")
    }
    return $paneId
}

function Get-Snapshot([string] $pipeName, $windowKey) {
    $arguments = "inspect --json"
    if ($null -ne $windowKey) { $arguments += " --window `"$windowKey`"" }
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
        throw [ForkError]::new("``tern inspect --json`` timed out after $($SubprocessTimeoutMs / 1000)s")
    }
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) {
        $detail = $stderr.Result.Trim()
        if (!$detail) { $detail = $stdout.Result.Trim() }
        if (!$detail) { $detail = "no output" }
        throw [ForkError]::new("``tern inspect --json`` failed ($($process.ExitCode)): $detail")
    }
    try {
        $snapshot = $stdout.Result | ConvertFrom-Json
    } catch {
        throw [ForkError]::new("``tern inspect --json`` printed invalid JSON: $($_.Exception.Message)")
    }
    if ($snapshot -isnot [pscustomobject]) {
        throw [ForkError]::new("``tern inspect --json`` printed a JSON value that is not an object")
    }
    return $snapshot
}

function Invoke-Fork {
    $pipeName = Get-PipeName
    $windowKey = Get-WindowKey (Get-Snapshot $pipeName $null)
    $paneId = Get-FocusedPane (Get-Snapshot $pipeName $windowKey)

    $pipe = [IO.Pipes.NamedPipeClientStream]::new(".", $pipeName, [IO.Pipes.PipeDirection]::InOut, [IO.Pipes.PipeOptions]::Asynchronous)
    try {
        try {
            $pipe.Connect($ConnectTimeoutMs)
        } catch {
            throw [ForkError]::new("could not connect to the Tern daemon pipe \\.\pipe\${pipeName}: $($_.Exception.Message)")
        }

        Send-Frame $pipe @{ hello = @{} }
        $welcome = (Receive-Frame $pipe).welcome
        if ($welcome -isnot [pscustomobject]) { throw [ForkError]::new("Tern did not send a welcome") }
        if (@($welcome.ops) -notcontains "fork") { throw [ForkError]::new("this Tern daemon does not answer fork requests") }

        Send-Frame $pipe @{ id = $ForkRequestId; fork = @{ block = $paneId; dir = "right" } }
        $reply = Receive-Frame $pipe
        if ($null -eq $reply.PSObject.Properties["fork"] -or $reply.id -ne $ForkRequestId) {
            $text = $reply | ConvertTo-Json -Compress -Depth 5
            throw [ForkError]::new("Tern answered a frame this script cannot correlate: $($text.Substring(0, [Math]::Min(200, $text.Length)))")
        }
        $answer = $reply.fork
        if ($answer -is [pscustomobject] -and $answer.PSObject.Properties["error"]) {
            $failure = $answer.error
            if ($failure -is [pscustomobject]) {
                throw [ForkError]::new("Tern refused the fork ($($failure.kind)): $($failure.message)")
            }
            throw [ForkError]::new("Tern refused the fork (failed): $failure")
        }
        if ($answer -isnot [pscustomobject] -or $answer.ok -isnot [pscustomobject]) {
            throw [ForkError]::new("Tern sent a malformed fork answer: $($answer | ConvertTo-Json -Compress -Depth 5)")
        }
    } catch {
        if ($_.Exception -is [ForkError]) { throw }
        throw [ForkError]::new("Tern daemon connection failed: $($_.Exception.GetBaseException().Message)")
    } finally {
        $pipe.Dispose()
    }

    $newBlock = $answer.ok.block
    if ($newBlock -isnot [int] -and $newBlock -isnot [long]) {
        throw [ForkError]::new("Tern's fork result has no block: $($answer.ok | ConvertTo-Json -Compress)")
    }
    return $newBlock
}

try {
    $newBlock = Invoke-Fork
} catch [ForkError] {
    Write-Output "omp-fork: $($_.Exception.Message)"
    exit 1
}
Write-Output "Forked the focused omp session into pane $newBlock."
exit 0
