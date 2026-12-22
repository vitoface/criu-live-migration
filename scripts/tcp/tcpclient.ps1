# TCP client for the overnight migration experiment.
# Run in Windows PowerShell (keep the window open all night):
#   powershell -ExecutionPolicy Bypass -File .\tcpclient.ps1
# - Sends one line every 0.1 s; the server replies "<run id> <counter>".
# - Reconnects automatically when the container is restarted for the next run.
# - Every reply is logged to tcp_log.csv; each run's largest gap = what the user felt.
param([string]$Server = "192.168.104.200", [int]$Port = 5000, [int]$IntervalMs = 100, [switch]$ShowAll)
# -ShowAll : print every reply (for recording the demo video)

$log = Join-Path (Get-Location) "tcp_log.csv"
if (-not (Test-Path $log)) { "time_s,run,reply,gap_s,event" | Out-File -FilePath $log -Encoding ascii }
$sw = [Diagnostics.Stopwatch]::StartNew()
function Log($run, $reply, $gap, $evt) {
    "{0:F3},{1},{2},{3:F3},{4}" -f $sw.Elapsed.TotalSeconds, $run, $reply, $gap, $evt |
        Out-File -FilePath $log -Append -Encoding ascii
}

Write-Host "Waiting for the server at ${Server}:${Port} ... (Ctrl+C to stop)"
while ($true) {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $client.NoDelay = $true
        $client.Connect($Server, $Port)
    } catch {
        $client.Close(); Start-Sleep -Milliseconds 200; continue
    }
    $client.ReceiveTimeout = 60000   # 60 s without a reply = treat as broken
    $stream = $client.GetStream()
    $writer = New-Object System.IO.StreamWriter($stream); $writer.AutoFlush = $true
    $reader = New-Object System.IO.StreamReader($stream)
    $last = $sw.Elapsed.TotalSeconds
    $run = "?"; $maxGap = 0.0; $count = 0
    Log "?" "" 0 "connect"

    while ($true) {
        try {
            $writer.WriteLine("ping")
            $line = $reader.ReadLine()
        } catch {
            Log $run "" 0 "broken"
            Write-Host ("[{0}] CONNECTION BROKEN after {1} replies" -f $run, $count) -ForegroundColor Red
            break
        }
        if ($null -eq $line) { Log $run "" 0 "closed"; break }
        $t = $sw.Elapsed.TotalSeconds
        $gap = $t - $last; $last = $t
        $parts = $line.Trim().Split(' ')
        $run = $parts[0]; $n = $parts[-1]; $count++
        if ($gap -gt $maxGap) { $maxGap = $gap }
        Log $run $n $gap ""
        if ($ShowAll -and $gap -le 0.5) {
            Write-Host ("  reply #{0,-5} from server   gap {1:N3} s" -f $n, $gap) -ForegroundColor Gray
        }
        if ($gap -gt 0.5) {
            Write-Host ("  reply #{1,-5} after a gap of {2:N3} s   <== migration, connection still alive" -f $run, $n, $gap) -ForegroundColor Yellow
        }
        Start-Sleep -Milliseconds $IntervalMs
    }
    Write-Host ("[{0}] connection ended: {1} replies, max gap {2:N3} s" -f $run, $count, $maxGap)
    try { $client.Close() } catch {}
    Start-Sleep -Milliseconds 200
}
