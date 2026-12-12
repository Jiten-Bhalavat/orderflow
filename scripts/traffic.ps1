# Sends ~10 requests/second to the API and counts which version answered and how many failed.
# Run it in a second terminal during a rolling update to prove there was no downtime.
param([int]$Seconds = 60, [string]$Url = 'http://localhost:8080/api/orders/version')

$versions = @{}
$failed = 0
$total = 0
$end = (Get-Date).AddSeconds($Seconds)
while ((Get-Date) -lt $end) {
    $total++
    try {
        $r = Invoke-RestMethod -Uri $Url -TimeoutSec 2
        $versions[$r.version]++
    } catch {
        $failed++
        Write-Host "request $total FAILED: $($_.Exception.Message)" -ForegroundColor Red
    }
    if ($total % 20 -eq 0) {
        $summary = ($versions.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join '  '
        Write-Host ("{0,5} requests   {1}   failed={2}" -f $total, $summary, $failed)
    }
    Start-Sleep -Milliseconds 100
}
$color = if ($failed -eq 0) { 'Green' } else { 'Red' }
Write-Host "`nRESULT: $total requests, $failed failed" -ForegroundColor $color
