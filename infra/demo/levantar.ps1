<#
.SYNOPSIS
  Demo EFT en local: levanta TODA la solucion con Docker Compose en este PC.
  RabbitMQ (2 nodos) + Zookeeper x3 + Kafka x3 + Kafka UI + Postgres +
  9 microservicios + API Manager (gateway) + frontend.

.EXAMPLE
  .\levantar.ps1            # construye y levanta
  .\levantar.ps1 -Bajar     # detiene todo (conserva datos)
#>
param([switch]$Bajar)
$ErrorActionPreference = 'Stop'
$infra = Split-Path $PSScriptRoot -Parent
$docker = (Get-Command docker -ErrorAction SilentlyContinue).Source
if (-not $docker) { $docker = "$env:LOCALAPPDATA\Programs\DockerDesktop\resources\bin\docker.exe" }
if (-not (Test-Path $docker)) { $docker = "$env:ProgramFiles\Docker\Docker\resources\bin\docker.exe" }

$envFile = Join-Path $PSScriptRoot '.env.demo'
if (-not (Test-Path $envFile)) { Copy-Item (Join-Path $PSScriptRoot '.env.demo.example') $envFile }
if (-not ((Get-Content $envFile) -match '^GATEWAY_SECRETO=.+')) {
  $b = New-Object byte[] 32; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
  $s = [Convert]::ToBase64String($b).TrimEnd('=').Replace('+','-').Replace('/','_')
  (Get-Content $envFile) -replace '^GATEWAY_SECRETO=.*', "GATEWAY_SECRETO=$s" | Set-Content $envFile -Encoding ASCII
}

$args0 = @('compose','-p','agrotrack','--env-file',$envFile,
  '-f',"$infra\mq\compose.yml",'-f',"$infra\kafka\compose.yml",
  '-f',"$infra\apps\compose.yml",'-f',"$infra\demo\compose.yml")

# docker escribe el progreso en stderr: en PowerShell 5.1 eso no debe detener el script
$ErrorActionPreference = 'Continue'
Push-Location $infra
try {
  if ($Bajar) { & $docker @args0 down; return }
  # El perfil de desarrollo (infra/local) usa los mismos nombres de contenedor
  & $docker compose --env-file "$infra\.env.example" -f "$infra\local\compose.yml" down 2>&1 | Out-Null
  & $docker @args0 up -d --build
  Write-Host "`nEsperando a que el gateway este sano..." -ForegroundColor Cyan
  for ($i = 0; $i -lt 60; $i++) {
    $st = & $docker inspect -f '{{.State.Health.Status}}' at-gateway 2>$null
    if ($st -eq 'healthy') { break }; Start-Sleep 5
  }
  & $docker ps --format 'table {{.Names}}\t{{.Status}}'
  Write-Host @"

  Frontend      http://localhost:4200   (login con Azure)
  API Manager   http://localhost:8000   (gateway: JWT + rutas)
  RabbitMQ UI   http://localhost:15672  (nodo 1)  /  :15673 (nodo 2)
  Kafka UI      http://localhost:8080
  Postgres      docker exec -it at-postgres psql -U agro_deliveries -d agro_deliveries
"@ -ForegroundColor Green
} finally { Pop-Location }
