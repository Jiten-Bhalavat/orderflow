<#
Zero-downtime rolling update of the orders API behind Traefik.

  1. Build the new image version.
  2. Start new containers NEXT TO the old ones (double the replicas).
  3. Wait until Docker reports them healthy. Traefik only routes to healthy containers.
  4. Stop the old containers: SIGTERM, drain in-flight requests, exit.
     Traefik's retry middleware re-sends any request that hits a closing container.
  If the new version never becomes healthy, roll back: remove it and keep the old one.

  Usage:  .\scripts\rolling-update.ps1 -Version v2
#>
param([Parameter(Mandatory)][string]$Version, [string]$Service = 'orders', [int]$TimeoutSeconds = 60)
Set-Location (Split-Path $PSScriptRoot -Parent)

$old = @(docker compose ps -q $Service)
if ($old.Count -eq 0) { throw "no running '$Service' containers" }
Write-Host "==> $($old.Count) old container(s) running" -ForegroundColor Cyan

$env:ORDERS_VERSION = $Version
Write-Host "==> building orderflow/${Service}:$Version" -ForegroundColor Cyan
docker buildx bake $Service
if ($LASTEXITCODE -ne 0) { throw 'build failed' }

Write-Host "==> starting new containers next to the old ones" -ForegroundColor Cyan
docker compose up -d --no-deps --no-recreate --scale "$Service=$($old.Count * 2)" $Service
if ($LASTEXITCODE -ne 0) { throw 'scale-up failed' }
$new = @(docker compose ps -q $Service | Where-Object { $old -notcontains $_ })

Write-Host "==> waiting for $($new.Count) new container(s) to become healthy" -ForegroundColor Cyan
$deadline = (Get-Date).AddSeconds($TimeoutSeconds)
do {
    Start-Sleep -Seconds 1
    $states = @($new | ForEach-Object { docker inspect -f '{{.State.Health.Status}}' $_ })
    Write-Host "    health: $($states -join ', ')"
    if ((Get-Date) -gt $deadline) {
        Write-Host '==> new version never became healthy, ROLLING BACK' -ForegroundColor Red
        docker rm -f $new | Out-Null
        exit 1
    }
} until (-not ($states | Where-Object { $_ -ne 'healthy' }))

Write-Host "==> new version healthy, gracefully stopping old containers" -ForegroundColor Cyan
docker stop $old | Out-Null
docker rm $old | Out-Null

# Remember the version so a later plain `docker compose up -d` doesn't roll back to the old one.
(Get-Content .env) -replace '^ORDERS_VERSION=.*', "ORDERS_VERSION=$Version" | Set-Content .env -Encoding ascii
Write-Host "==> done: $Service is now running $Version" -ForegroundColor Green
