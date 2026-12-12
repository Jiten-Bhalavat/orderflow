# One-time setup before the first recording. Needs only Docker Desktop:
# the Go and Node toolchains run in throwaway containers, nothing is installed locally.
# No $ErrorActionPreference='Stop': docker writes progress to stderr, which PowerShell 5.1
# would treat as an error. Exit codes are checked explicitly instead.
$root = Split-Path $PSScriptRoot -Parent
Set-Location $root

function Invoke-Checked {
    param([string]$Label, [scriptblock]$Block)
    Write-Host "==> $Label" -ForegroundColor Cyan
    & $Block
    if ($LASTEXITCODE -ne 0) { throw "$Label failed (exit $LASTEXITCODE)" }
}

if (-not (Test-Path .env)) {
    Copy-Item .env.example .env
    Write-Host 'created .env from .env.example'
}

New-Item -ItemType Directory -Force secrets | Out-Null
if (-not (Test-Path secrets\db_password.txt)) {
    $chars = [char[]]'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789'
    $pw = -join (1..32 | ForEach-Object { $chars | Get-Random })
    [IO.File]::WriteAllText((Join-Path $root 'secrets\db_password.txt'), $pw)   # no BOM, no newline
    Write-Host 'generated secrets\db_password.txt'
}

Invoke-Checked 'generate go.sum (go mod tidy in a container)' {
    docker run --rm -v "${root}\services\orders:/src" -w /src golang:1.23-alpine go mod tidy
}
Invoke-Checked 'generate package-lock.json (npm in a container)' {
    docker run --rm -v "${root}\services\payment:/app" -w /app node:22-alpine `
        npm install --package-lock-only --ignore-scripts --no-audit --no-fund
}

$images = @(
    'golang:1.23-alpine', 'golang:1.23', 'gcr.io/distroless/static-debian12:nonroot',
    'python:3.12-slim', 'node:22-alpine', 'nginxinc/nginx-unprivileged:1.27-alpine',
    'postgres:16-alpine', 'redis:7.4-alpine', 'rabbitmq:3.13-management-alpine',
    'jaegertracing/all-in-one:1.62.0', 'traefik:v3.6', 'tecnativa/docker-socket-proxy:latest',
    'prom/prometheus:v2.54.1', 'grafana/grafana:11.2.0'
)
foreach ($image in $images) {
    Invoke-Checked "pull $image" { docker pull -q $image }
}

Write-Host "`nBootstrap complete. Next: .\bugs\toggle.ps1 -Bug all -State broken" -ForegroundColor Green
