# Place N random orders through the public entry point (Traefik on :8080).
param([int]$Count = 20, [string]$BaseUrl = 'http://localhost:8080')

$skus = 'KB-101', 'MS-202', 'MN-303'
foreach ($i in 1..$Count) {
    $body = @{
        sku      = $skus | Get-Random
        quantity = Get-Random -Minimum 1 -Maximum 3
        email    = "customer$i@example.com"
    } | ConvertTo-Json
    try {
        $o = Invoke-RestMethod -Method Post -Uri "$BaseUrl/api/orders" -ContentType 'application/json' -Body $body
        Write-Host ("order {0}  {1} x{2}  {3}" -f $o.id.Substring(0, 8), $o.sku, $o.quantity, $o.status)
    } catch {
        Write-Host "order $i FAILED: $($_.Exception.Message)" -ForegroundColor Red
    }
}
