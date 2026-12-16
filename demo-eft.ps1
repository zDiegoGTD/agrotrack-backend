<#
.SYNOPSIS
  AgroTrack - Examen Final Transversal (DSY1107). Script unico para cualquier PC
  con Windows y Docker Desktop.

  Modos (los usan los .bat de la carpeta EFT-AgroTrack):
    (sin opciones)  verifica el PC, prepara, levanta, comprueba y hace la demo guiada
    -Actualizar     antes de levantar baja la ultima version de GitHub (si hay internet;
                    si no, usa la copia local). Conserva la configuracion local.
    -SinDemo        prepara, levanta y comprueba; no entra a la demo
    -SoloDemo       no descarga ni compila: comprueba (y repara) y hace la demo
    -Verificar      solo la lista de chequeo (y repara si algo falla)
    -Reparar        recrea lo que este caido y vuelve a comprobar
    -Bajar          detiene todo (los datos se conservan)
    -SinPausas      demo de corrido, para ensayar
    -Token <jwt>    token de Azure; si falta, se pide durante la demo
#>
param(
  [string]$Carpeta = (Join-Path ([Environment]::GetFolderPath('Desktop')) 'agrotrack-eft'),
  [switch]$Actualizar,
  [switch]$SinDemo,
  [switch]$SoloDemo,
  [switch]$Verificar,
  [switch]$Reparar,
  [switch]$Bajar,
  [switch]$SinPausas,
  [string]$Token
)
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'   # Invoke-WebRequest es 10x mas lento con la barra en PS 5.1
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$REPO_BACK  = 'https://github.com/zDiegoGTD/agrotrack-backend/archive/refs/heads/main.zip'
$REPO_FRONT = 'https://github.com/zDiegoGTD/frontend-agrotrack/archive/refs/heads/main.zip'
# Identidad (Entra ID, tenant MiTest777)
$TENANT  = 'e69caae6-a22e-4fe8-a4f9-b2193f71d249'
$API_ID  = '0854db31-d5a2-4c91-b41c-1da9e7393c52'
$WEB_ID  = '50194be6-68b9-4337-87a2-1c8cc3c23b18'
$TOTAL   = 21
$PUERTOS = 4200, 8000, 8080, 15672, 15673, 5672, 5673, 9092, 9093, 9094, 8082, 8083, 8085, 8086, 8087, 8088, 8089

$back  = Join-Path $Carpeta 'agrotrack-backend'
$front = Join-Path $back 'frontend-agrotrack'
$demo  = Join-Path $back 'infra\demo'

# ------------------------------------------------------------------ utilidades
function Titulo([string]$t) { Write-Host ''; Write-Host ('=' * 78) -ForegroundColor DarkCyan; Write-Host "  $t" -ForegroundColor Cyan; Write-Host ('=' * 78) -ForegroundColor DarkCyan }
function Paso([string]$t)   { Write-Host "`n>> $t" -ForegroundColor Yellow }
function Info([string]$t)   { Write-Host "   $t" -ForegroundColor Gray }
function Bien([string]$t)   { Write-Host "   OK  $t" -ForegroundColor Green }
function Mal([string]$t)    { Write-Host "   !!  $t" -ForegroundColor Red }
function Aviso([string]$t)  { Write-Host "   ..  $t" -ForegroundColor DarkYellow }
function Decir([string]$t)  { Write-Host "   DECIR: $t" -ForegroundColor Magenta }
function Pausa([string]$t = 'Enter para continuar') { if (-not $SinPausas) { Read-Host "`n   [$t]" | Out-Null } }
function Abrir([string]$url) { try { Start-Process $url } catch { Info "Abre a mano: $url" } }
function Salir([int]$c) { exit $c }

function Buscar-Docker {
  $c = (Get-Command docker -ErrorAction SilentlyContinue).Source
  foreach ($p in @($c, "$env:ProgramFiles\Docker\Docker\resources\bin\docker.exe",
                   "$env:LOCALAPPDATA\Programs\DockerDesktop\resources\bin\docker.exe")) {
    if ($p -and (Test-Path $p)) { return $p }
  }
  return $null
}
$docker = Buscar-Docker
if ($docker) { $env:Path = (Split-Path $docker) + ';' + $env:Path }   # docker-credential-* y compose junto a docker.exe
function Docker-Responde([int]$seg = 20) {
  $j = Start-Job -ScriptBlock { param($d) & $d info --format '{{.ServerVersion}}' 2>$null } -ArgumentList $script:docker
  $ok = (Wait-Job $j -Timeout $seg) -and (Receive-Job $j)
  Remove-Job $j -Force -ErrorAction SilentlyContinue
  return [bool]$ok
}
function D { & $docker @args 2>&1 | ForEach-Object { "$_" } }
function Dx([string]$cont, [string]$cmd) { & $docker exec $cont sh -c $cmd 2>&1 | ForEach-Object { "$_" } }
function Compose-Args {
  @('compose', '-p', 'agrotrack', '--env-file', (Join-Path $demo '.env.demo'),
    '-f', (Join-Path $back 'infra\mq\compose.yml'), '-f', (Join-Path $back 'infra\kafka\compose.yml'),
    '-f', (Join-Path $back 'infra\apps\compose.yml'), '-f', (Join-Path $demo 'compose.yml'))
}
function Compose { Push-Location (Join-Path $back 'infra'); try { & $docker @(Compose-Args) @args 2>&1 | ForEach-Object { "$_" } } finally { Pop-Location } }
function Http([string]$url, [hashtable]$h = @{}) {
  try { return [int](Invoke-WebRequest $url -Headers $h -UseBasicParsing -TimeoutSec 10).StatusCode }
  catch { if ($_.Exception.Response) { return [int]$_.Exception.Response.StatusCode } else { return 0 } }
}
function Hay-Internet { (Http 'https://github.com') -in 200, 301, 302 }

# ------------------------------------------------------------------ 1. el PC
function Revisar-PC {
  Paso 'Revisando el PC'
  if (-not $script:docker) {
    Mal 'Docker no esta instalado. Instala Docker Desktop: https://www.docker.com/products/docker-desktop/'
    Info 'O en PowerShell como administrador:  winget install -e --id Docker.DockerDesktop   (luego reinicia el PC)'
    Salir 1
  }
  if (-not (Docker-Responde 20)) {
    if (Get-Process 'com.docker.backend' -ErrorAction SilentlyContinue) {
      Aviso 'Docker Desktop esta abierto pero no responde (colgado): lo reinicio junto con WSL...'
      Get-Process 'Docker Desktop', 'com.docker.backend' -ErrorAction SilentlyContinue | Stop-Process -Force -Confirm:$false -ErrorAction SilentlyContinue
      & wsl.exe --shutdown 2>$null | Out-Null
      Start-Sleep 5
    } else { Aviso 'Docker Desktop no esta corriendo: lo abro...' }
    foreach ($exe in "$env:ProgramFiles\Docker\Docker\Docker Desktop.exe", "$env:LOCALAPPDATA\Programs\DockerDesktop\Docker Desktop.exe") {
      if (Test-Path $exe) { Start-Process $exe; break }
    }
    Info 'esperando a Docker (hasta 5 min)...'
    $limite = (Get-Date).AddMinutes(5)
    do { Start-Sleep 5 } until ((Docker-Responde 15) -or (Get-Date) -gt $limite)
    if (-not (Docker-Responde 15)) { Mal 'Docker no respondio. Abre Docker Desktop, espera "Engine running" y vuelve a ejecutar.'; Salir 1 }
  }
  Bien "Docker $((& $docker version --format '{{.Server.Version}}') 2>$null) corriendo"
  $os = (& $docker info --format '{{.OSType}}') 2>$null
  if ($os -ne 'linux') { Mal "Docker esta en modo '$os'. Clic derecho en el icono de Docker -> 'Switch to Linux containers'."; Salir 1 }
  $memDocker = [math]::Round(([double]((& $docker info --format '{{.MemTotal}}') 2>$null)) / 1GB, 1)
  if ($memDocker -lt 7) { Mal "Docker tiene $memDocker GB de memoria; necesita ~8 GB. Cierra programas o sube el limite de WSL (%UserProfile%\.wslconfig: memory=10GB)." }
  else { Bien "memoria para Docker: $memDocker GB" }
  $libre = [math]::Round((Get-PSDrive C).Free / 1GB)
  if ($libre -lt 15) { Mal "Quedan $libre GB libres en C:; las imagenes ocupan ~8 GB. Libera espacio." } else { Bien "disco libre: $libre GB" }

  $script:internet = Hay-Internet
  if ($script:internet) {
    Bien 'internet disponible'
    try {
      $fecha = [DateTime]::Parse((Invoke-WebRequest 'https://login.microsoftonline.com' -Method Head -UseBasicParsing -TimeoutSec 10).Headers.Date).ToUniversalTime()
      $desfase = [math]::Abs(((Get-Date).ToUniversalTime() - $fecha).TotalMinutes)
      if ($desfase -gt 3) { Mal "El reloj del PC esta desfasado $([math]::Round($desfase)) min: los tokens se rechazan. Configuracion -> Hora -> 'Sincronizar ahora'." }
      else { Bien 'reloj sincronizado (los tokens no se rechazan por hora)' }
    } catch { Aviso 'no pude comprobar la hora contra Microsoft' }
  } else { Aviso 'sin internet: se usa la copia local. El login de Azure y la primera compilacion SI necesitan internet.' }

  # Puertos: solo molestan si los usa otro programa (no nuestros contenedores)
  $nuestros = @(& $docker ps --filter 'name=at-' -q 2>$null).Count
  if ($nuestros -lt $TOTAL) {
    $ocupados = foreach ($p in $PUERTOS) {
      Get-NetTCPConnection -LocalPort $p -State Listen -ErrorAction SilentlyContinue | ForEach-Object {
        $proc = (Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue).ProcessName
        if ($proc -notmatch 'docker|wslrelay|vpnkit|com\.docker') { "$p ($proc, pid $($_.OwningProcess))" }
      }
    }
    if ($ocupados) { Mal "Puertos ocupados por otros programas: $($ocupados -join ', '). Cierra esos programas o reinicia el PC."; Salir 1 }
    Bien 'puertos libres'
  }
}

# ------------------------------------------------------------------ 2. codigo fuente
function Descargar-Zip([string]$url, [string]$destino) {
  $zip = Join-Path $env:TEMP ("agrotrack-" + [guid]::NewGuid().ToString('N') + '.zip')
  $tmp = Join-Path $env:TEMP ("agrotrack-x-" + [guid]::NewGuid().ToString('N'))
  try {
    Invoke-WebRequest $url -OutFile $zip -UseBasicParsing -TimeoutSec 180
    Expand-Archive $zip $tmp -Force
    $raiz = (Get-ChildItem $tmp | Select-Object -First 1).FullName
    New-Item -ItemType Directory -Force $destino | Out-Null
    # /MIR deja la carpeta igual a GitHub; se conservan la configuracion local y el frontend anidado
    robocopy $raiz $destino /MIR /XD frontend-agrotrack node_modules target logs /XF .env.demo /NFL /NDL /NJH /NJS /NP | Out-Null
    return ($LASTEXITCODE -lt 8)
  } catch { return $false }
  finally { Remove-Item $zip, $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

function Preparar-Codigo {
  Paso 'Codigo fuente'
  $hayCopia = Test-Path (Join-Path $demo 'compose.yml')
  $hayFront = Test-Path (Join-Path $front 'package.json')
  if (($Actualizar -or -not $hayCopia -or -not $hayFront) -and $script:internet) {
    if (Descargar-Zip $REPO_BACK $back)   { Bien 'backend al dia con GitHub' } else { Aviso 'no pude bajar el backend; uso la copia local' }
    if (Descargar-Zip $REPO_FRONT $front) { Bien 'frontend al dia con GitHub' } else { Aviso 'no pude bajar el frontend; uso la copia local' }
  } elseif ($hayCopia -and $hayFront) { Bien "uso la copia local ($back)" }
  if (-not (Test-Path (Join-Path $demo 'compose.yml')) -or -not (Test-Path (Join-Path $front 'package.json'))) {
    Mal 'No hay codigo fuente y no se pudo descargar. Conecta internet y vuelve a ejecutar.'; Salir 1
  }

  # Configuracion de la demo local (idempotente)
  $envAzure = @"
// Demo local: login real de Azure (MSAL) -> gateway local :8000 -> BFF.
export const environment = {
  production: false,
  // API Manager local (ms-agrotrack-gateway): valida el JWT y deriva al BFF
  apiUrl: 'http://localhost:8000',
  auth: {
    mode: 'msal' as 'dev' | 'msal',
    msal: {
      // App "AgroTrack Web" (SPA): solo inicia sesion. El scope y los roles son de la API.
      clientId: '$WEB_ID',
      tenantId: '$TENANT',
      redirectUri: 'http://localhost:4200',
      apiScope: 'api://$API_ID/access_as_user',
    },
  },
};
"@
  [IO.File]::WriteAllText((Join-Path $front 'src\environments\environment.azure.ts'), $envAzure, (New-Object Text.UTF8Encoding $false))
  $df = Join-Path $front 'Dockerfile'
  $txt = [IO.File]::ReadAllText($df)
  if ($txt -notmatch 'ARG CONFIG') {
    $txt = $txt -replace 'RUN npm run build', "ARG CONFIG=production`nRUN npx ng build --configuration `$CONFIG"
    [IO.File]::WriteAllText($df, $txt, (New-Object Text.UTF8Encoding $false))
  }
  $envFile = Join-Path $demo '.env.demo'
  if (-not (Test-Path $envFile)) { Copy-Item (Join-Path $demo '.env.demo.example') $envFile }
  $lineas = Get-Content $envFile
  foreach ($par in @("AZURE_TENANT_ID=$TENANT", "AZURE_API_CLIENT_ID=$API_ID", "AZURE_ISSUER_URI=https://login.microsoftonline.com/$TENANT/v2.0", 'CORS_ORIGENES=http://localhost:4200')) {
    $k = $par.Split('=')[0]; $lineas = @($lineas | Where-Object { $_ -notmatch "^$k=" }) + $par
  }
  if (-not ($lineas -match '^GATEWAY_SECRETO=.+')) {
    $b = New-Object byte[] 32; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
    $lineas = @($lineas | Where-Object { $_ -notmatch '^GATEWAY_SECRETO=' }) + ('GATEWAY_SECRETO=' + [Convert]::ToBase64String($b).TrimEnd('=').Replace('+', '-').Replace('/', '_'))
  }
  $lineas | Set-Content $envFile -Encoding ASCII
  Bien 'frontend, Azure y secretos configurados'
}

# ------------------------------------------------------------------ 3. levantar, esperar, reparar
function Estado {
  @(& $docker ps -a --filter 'name=at-' --format '{{.Names}}|{{.Status}}' 2>$null) | ForEach-Object {
    $n, $st = $_.Split('|', 2)
    [pscustomobject]@{ Nombre = $n; Estado = $st; Ok = ($st -match '^Up' -and $st -notmatch 'starting|unhealthy') }
  }
}

function Levantar([switch]$Compilar) {
  # El perfil de desarrollo (infra/local) usa los mismos nombres de contenedor
  Push-Location (Join-Path $back 'infra')
  & $docker compose --env-file (Join-Path $back 'infra\.env.example') -f (Join-Path $back 'infra\local\compose.yml') down 2>&1 | Out-Null
  Pop-Location
  # Por etapas: arrancar 21 contenedores a la vez puede saturar (y colgar) Docker en PCs con poca memoria
  $infra = 'postgres', 'rabbit-1', 'rabbit-2', 'zk-1', 'zk-2', 'zk-3', 'kafka-1', 'kafka-2', 'kafka-3', 'kafka-ui'
  for ($i = 1; $i -le 3; $i++) {
    $ok = $true
    if ($Compilar) {
      Info "compilando las imagenes (intento $i/3; la 1a vez tarda 10-20 min)..."
      $out = Compose build; if ($LASTEXITCODE -ne 0) { $ok = $false }
    }
    if ($ok) {
      Info 'etapa 1: base de datos, RabbitMQ y Kafka...'
      $out = Compose up -d @infra; if ($LASTEXITCODE -ne 0) { $ok = $false }
    }
    if ($ok) {
      $limite = (Get-Date).AddMinutes(4)
      do { Start-Sleep 10; $listos = @(Estado | Where-Object { $_.Ok -and ($infra -contains ($_.Nombre -replace '^at-', '')) }).Count }
      until ($listos -ge $infra.Count -or (Get-Date) -gt $limite)
      Info "etapa 2: microservicios, gateway y frontend ($listos/$($infra.Count) de infraestructura listos)..."
      $out = Compose up -d; if ($LASTEXITCODE -ne 0) { $ok = $false }
    }
    if ($ok) { return $true }
    $out | Select-String -Pattern 'error|failed' | Select-Object -Last 4 | ForEach-Object { Aviso $_ }
    if (-not (Docker-Responde 20)) { Aviso 'Docker dejo de responder'; Revisar-PC }
    Start-Sleep 20
  }
  return $false
}

function Esperar-Sanos([int]$minutos = 12) {
  Paso "Esperando a que los $TOTAL contenedores esten sanos"
  $limite = (Get-Date).AddMinutes($minutos); $ultimoEmpuje = Get-Date
  while ((Get-Date) -lt $limite) {
    $e = @(Estado); $ok = @($e | Where-Object Ok).Count
    if ($e.Count -ge $TOTAL -and $ok -eq $e.Count) { Bien "$ok/$TOTAL contenedores sanos"; return $true }
    Info "$ok/$TOTAL sanos..."
    # Si algo quedo detenido (p. ej. arranco antes que RabbitMQ/Kafka), se vuelve a empujar cada 2 min
    if (((Get-Date) - $ultimoEmpuje).TotalMinutes -ge 2 -and ($e | Where-Object { $_.Estado -match '^Exited|^Created|unhealthy' })) {
      Aviso 'reintentando los servicios detenidos...'; Compose up -d | Out-Null; $ultimoEmpuje = Get-Date
    }
    Start-Sleep 10
  }
  Estado | Where-Object { -not $_.Ok } | ForEach-Object { Mal "$($_.Nombre): $($_.Estado)" }
  return $false
}

function Reparar-Todo([switch]$Forzar) {
  Titulo 'Reparacion automatica'
  $malos = @(Estado | Where-Object { -not $_.Ok } | ForEach-Object { $_.Nombre -replace '^at-', '' })
  if (@(Estado).Count -lt $TOTAL) { Aviso 'faltan contenedores: los creo'; Levantar | Out-Null }
  elseif ($malos) {
    Aviso "recreo: $($malos -join ', ')"
    Compose up -d --force-recreate @malos | Out-Null
  } elseif (-not $Forzar) {
    Bien 'todos los contenedores estan sanos: no hace falta recrear nada'; return
  } else {
    Aviso 'todo esta arriba pero algo no responde: reinicio los servicios de aplicacion'
    Compose restart mq-admin kafka-admin catalog deliveries notify audit report users bff gateway | Out-Null
  }
  Esperar-Sanos 10 | Out-Null
}

# ------------------------------------------------------------------ 4. lista de chequeo
function Chequeo {
  Titulo 'Lista de chequeo'
  $fallos = 0
  function C([bool]$ok, [string]$m) { if ($ok) { Bien $m } else { Mal $m; $script:fallosChequeo++ } }
  $script:fallosChequeo = 0
  $e = @(Estado); $ok = @($e | Where-Object Ok).Count
  C ($ok -ge $TOTAL) "contenedores sanos: $ok/$TOTAL"
  C ((Http 'http://localhost:4200') -eq 200) 'frontend responde en http://localhost:4200'
  C ((Http 'http://localhost:8000/actuator/health') -eq 200) 'API Manager (gateway) arriba en :8000'
  C ((Http 'http://localhost:8000/api/me') -eq 401) 'gateway rechaza llamadas sin token (401)'
  $oidc = Dx at-gateway "wget -qO- https://login.microsoftonline.com/$TENANT/v2.0/.well-known/openid-configuration 2>/dev/null | head -c 400"
  C (($oidc -join '') -match $TENANT) 'el gateway llega a Azure (JWKS) para validar firmas'
  C ((Dx at-postgres 'pg_isready -q && echo listo') -match 'listo') 'PostgreSQL acepta conexiones'
  try {
    $envD = Get-Content (Join-Path $demo '.env.demo') | Where-Object { $_ -match '=' -and $_ -notmatch '^#' } | ConvertFrom-StringData
    $h = @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("$($envD.RABBITMQ_USER):$($envD.RABBITMQ_PASSWORD)")) }
    $nodos = @((Invoke-RestMethod 'http://localhost:15672/api/nodes' -Headers $h -TimeoutSec 10) | Where-Object running).Count
    $colas = @((Invoke-RestMethod 'http://localhost:15672/api/queues' -Headers $h -TimeoutSec 10) | Where-Object { $_.name -like 'q.cmd.*' }).Count
  } catch { $nodos = 0; $colas = 0 }
  C ($nodos -eq 2) "RabbitMQ: $nodos/2 nodos en el cluster"
  C ($colas -ge 6) "RabbitMQ: $colas/6 colas (3 de trabajo + 3 DLQ)"
  $ids = (Dx at-zk-1 'zookeeper-shell localhost:2181 ls /brokers/ids 2>/dev/null | tail -1') -join ''
  C ($ids -match '1, 2, 3') "Kafka: brokers registrados en Zookeeper $ids"
  $top = (Dx at-kafka-1 'kafka-topics --bootstrap-server kafka-1:29092 --list 2>/dev/null') -join ' '
  C ($top -match 'deliveries\.events' -and $top -match 'audit\.timeline') 'Kafka: topicos deliveries.events y audit.timeline'
  foreach ($g in 'audit-consumer', 'report-consumer') {
    $st = (Dx at-kafka-1 "kafka-consumer-groups --bootstrap-server kafka-1:29092 --describe --group $g --state 2>/dev/null | tail -1") -join ''
    C ($st -match 'Stable') "Kafka: grupo $g estable"
  }
  C ((Http 'http://localhost:8080') -eq 200) 'Kafka UI responde en http://localhost:8080'
  return $script:fallosChequeo
}

# ================================================================== flujo principal
Titulo 'AgroTrack - EFT DSY1107 - demo local completa'
Revisar-PC

if ($Bajar) {
  if (Test-Path (Join-Path $demo 'compose.yml')) { Compose stop | Out-Null }
  Bien 'Contenedores detenidos (los datos se conservan).'; Salir 0
}

if (-not ($SoloDemo -or $Verificar -or $Reparar)) {
  Titulo 'Preparacion'
  Preparar-Codigo
  Paso 'Levantando la solucion completa'
  if (-not (Levantar -Compilar)) { Mal 'Docker Compose fallo 3 veces. Revisa internet (descarga de imagenes) y vuelve a ejecutar.'; Salir 1 }
  Esperar-Sanos | Out-Null
} elseif (-not (Test-Path (Join-Path $demo 'compose.yml'))) {
  Mal "No encuentro el proyecto en $back. Ejecuta primero 1-INSTALAR-Y-LEVANTAR.bat."; Salir 1
} else {
  # SoloDemo / Verificar / Reparar: si esta apagado, se levanta sin compilar
  if (@(Estado | Where-Object Ok).Count -lt $TOTAL) { Paso 'Levantando lo que este apagado'; Levantar | Out-Null; Esperar-Sanos | Out-Null }
}
if ($Reparar) { Reparar-Todo }

$f = Chequeo
if ($f -gt 0) {
  Aviso "$f chequeos fallaron: intento repararlo automaticamente"
  Reparar-Todo -Forzar
  $f = Chequeo
}
if ($f -gt 0) {
  Mal "Quedan $f chequeos fallando. Revisa los mensajes de arriba (internet, Docker, reloj) y ejecuta 5-REPARAR.bat."
  if ($Verificar -or $SinDemo -or $Reparar) { Salir 1 }
} else { Titulo 'TODO LISTO: la solucion esta sana y lista para la demo' }
if ($Verificar -or $SinDemo -or $Reparar) {
  Info 'Frontend http://localhost:4200  |  Kafka UI http://localhost:8080  |  RabbitMQ http://localhost:15672'
  Salir 0
}

$envDemo = Get-Content (Join-Path $demo '.env.demo') | Where-Object { $_ -match '=' -and $_ -notmatch '^#' } | ConvertFrom-StringData
$rabbitAuth = @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("$($envDemo.RABBITMQ_USER):$($envDemo.RABBITMQ_PASSWORD)")) }

# ================================================================== 4. DEMO
Titulo 'DEMO - Arquitectura: toda la solucion en Docker Compose'
Decir 'Angular + MSAL -> Azure AD (Entra ID) -> API Manager -> BFF -> microservicios Spring Boot -> PostgreSQL, RabbitMQ y Kafka. Todo en Docker Compose.'
Decir 'AWS Academy cerro: son los MISMOS compose de las 3 EC2 (apps, mq, kafka), combinados en un solo proyecto. El API Gateway de AWS lo reemplaza ms-agrotrack-gateway con el mismo contrato.'
D ps --filter 'name=at-' --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
Info 'Abriendo Frontend, Kafka UI y RabbitMQ en el navegador...'
Abrir 'http://localhost:4200'; Abrir 'http://localhost:8080'; Abrir 'http://localhost:15672'
Info "RabbitMQ UI: usuario $($envDemo.RABBITMQ_USER) / clave $($envDemo.RABBITMQ_PASSWORD)"
Pausa

# ---------- IE3 identidad
Titulo 'IE3 (6%) - Frontend integrado con el IDaaS (Azure AD / Entra ID)'
Info "Tenant MiTest777 $TENANT"
Info "AgroTrack API $API_ID : App Roles ADMIN, OPERADOR, CLIENTE, AUDITOR; scope access_as_user; tokens v2; asignacion requerida"
Info "AgroTrack Web $WEB_ID : SPA, redirect http://localhost:4200, preautorizada (sin consentimiento)"
Info 'Usuarios: li.peralta@duocuc.cl (4 roles), jefe.acopio@, productor@, auditor@MiTest777.onmicrosoft.com'
Paso 'En el navegador: http://localhost:4200 (ventana de incognito) -> "Iniciar sesion con Microsoft"'
Decir 'MSAL usa Authorization Code + PKCE. El MsalInterceptor agrega el JWT a cada llamada al API Manager; los guards leen roles y scopes de los claims.'
Decir 'Un usuario nuevo queda PENDIENTE hasta que el ADMIN lo aprueba en Usuarios (registro al primer ingreso).'
Paso 'Menu "Mi sesion" (localhost:4200/sesion): roles, scp, iss, aud, exp e iat leidos del token. Opcional: pegarlo en https://jwt.io'
Decir 'Claims: iss (quien lo emite: Azure), aud (para quien: nuestra API), exp/nbf (vigencia), roles, scp, oid. La firma RS256 se valida con la clave publica del JWKS.'
Abrir 'http://localhost:4200/sesion'
Pausa 'Cuando hayas iniciado sesion, Enter'

if (-not $Token) {
  Write-Host "`n   Pega aqui el token (sin 'Bearer'). Se usa para las pruebas y no se guarda:" -ForegroundColor White
  $Token = Read-Host '   Token'
}
$Token = $Token.Trim() -replace '^Bearer\s+', ''
$hayToken = $Token.Length -gt 100

# ---------- IE4 JWT en el backend + API Manager
Titulo 'IE4 (6%) - El backend valida el JWT  +  API Manager'
Decir 'El gateway valida firma, issuer, audience, vigencia y scope access_as_user; tiene UNA ruta por endpoint (52), CORS solo para localhost:4200 y agrega X-Origen-Gateway. El BFF vuelve a validar el token y el rol, y cada microservicio otra vez por endpoint.'
if ($hayToken) { & powershell -ExecutionPolicy Bypass -File (Join-Path $demo 'probar-gateway.ps1') -Token $Token }
else { & powershell -ExecutionPolicy Bypass -File (Join-Path $demo 'probar-gateway.ps1') }
Paso 'CORS: un origen ajeno es rechazado'
try { Invoke-WebRequest -Method Options 'http://localhost:8000/api/deliveries' -Headers @{ Origin = 'http://evil.com'; 'Access-Control-Request-Method' = 'POST' } -UseBasicParsing | Out-Null; Mal 'origen ajeno aceptado' }
catch { Bien "origen http://evil.com -> $([int]$_.Exception.Response.StatusCode)" }
Pausa

# ---------- IE1 IE2 IE5 flujo con persistencia y colas
Titulo 'FLUJO DEL EFT + IE1 backend, IE2 frontend, IE5 base de datos, IE7/IE8 RabbitMQ, IE11 Kafka'
Decir 'En el frontend: Catalogo (producto y bodega), Entregas -> Nueva entrega, recibirla como Jefe de acopio. Se ve la maquina de estados, la capacidad y los KPIs.'
if ($hayToken) {
  Paso 'Ensayo automatico del flujo completo (pedido -> Postgres -> RabbitMQ/DLQ -> Kafka)'
  & powershell -ExecutionPolicy Bypass -File (Join-Path $demo 'ensayo.ps1') -Token $Token
} else { Mal 'Sin token: salto el ensayo automatico. Hazlo desde el frontend.' }
Paso 'IE5: el registro en la consola de la base (PostgreSQL)'
D exec at-postgres psql -U agro_deliveries -d agro_deliveries -c 'select codigo, estado, cantidad, peso_recibido, fecha_registro from entrega order by fecha_registro desc limit 5;'
Decir 'Una instancia, una base por microservicio (deliveries, catalog, audit, report, users), cada una con su rol. Entidades JPA, repositorios y Flyway.'
Pausa

# ---------- IE6 cluster RabbitMQ
Titulo 'IE6 (8%) - Cluster RabbitMQ con Docker Compose'
$cl = (& $docker exec at-rabbit-1 rabbitmqctl cluster_status --formatter json 2>$null) -join '' | ConvertFrom-Json
Bien "nodos del cluster: $($cl.disk_nodes -join ', ')"
Bien "nodos corriendo:   $($cl.running_nodes -join ', ')"
Paso 'Colas (3 de trabajo + 3 DLQ) y exchanges (direct, topic y DLX)'
D exec at-rabbit-1 rabbitmqctl list_queues name messages consumers durable | Select-String -NotMatch '^Timeout|^Listing' | ForEach-Object { "   $_" }
D exec at-rabbit-1 rabbitmqctl list_exchanges name type | Select-String 'cmd|dlx' | ForEach-Object { "   $_" }
Decir 'Dos nodos con la misma Erlang cookie; rabbit-2 se une a rabbit-1. Management UI -> Overview muestra ambos nodos.'
Pausa

# ---------- IE7 IE8
Titulo 'IE7 (12%) y IE8 (6%) - Colas de trabajo y DLQ'
Decir 'deliveries publica COMANDOS (email, ticket, guia) en exchanges direct y topic; notify consume con @RabbitListener y ACK manual (basicAck / basicNack).'
Decir 'Mensaje invalido -> basicNack(requeue=false) -> DLQ. Error transitorio -> 3 reintentos -> DLQ con log [dlq]. Nunca requeue=true ante un error del mensaje: bloquearia la cola.'
Paso 'Publico un mensaje roto en q.cmd.email para verlo llegar a la DLQ'
$antes = (Invoke-RestMethod 'http://localhost:15672/api/queues/%2F/q.cmd.email.dlq' -Headers $rabbitAuth).messages
$pub = @{ properties = @{}; routing_key = 'q.cmd.email'; payload = '{mensaje roto para la demo'; payload_encoding = 'string' } | ConvertTo-Json
Invoke-RestMethod -Method Post 'http://localhost:15672/api/exchanges/%2F/amq.default/publish' -Headers $rabbitAuth -Body $pub -ContentType 'application/json' | Out-Null
$desp = $antes; $limite = (Get-Date).AddSeconds(25)
do { Start-Sleep 2; $desp = (Invoke-RestMethod 'http://localhost:15672/api/queues/%2F/q.cmd.email.dlq' -Headers $rabbitAuth).messages } while ($desp -le $antes -and (Get-Date) -lt $limite)
if ($desp -gt $antes) { Bien "q.cmd.email.dlq: $antes -> $desp mensajes" } else { Mal "la DLQ no cambio ($antes -> $desp)" }
Paso 'El log del consumidor'
D logs at-notify --since 2m | Select-String -Pattern 'dlq|DLQ|rechaz' | Select-Object -Last 4 | ForEach-Object { "   $_" }
Info 'RabbitMQ UI -> Queues -> q.cmd.email.dlq -> Get messages: muestra el mensaje y la cabecera x-death.'
Abrir 'http://localhost:15672/#/queues/%2F/q.cmd.email.dlq'
Pausa

# ---------- IE9 admin RabbitMQ
Titulo 'IE9 (6%) - Microservicio administrador de RabbitMQ (ms-agrotrack-mq-admin)'
Decir 'API REST con DTO validados (@Valid): crear y eliminar colas (con su DLQ), exchanges DIRECT/TOPIC/FANOUT y bindings. Los recursos del sistema estan protegidos (403).'
if ($hayToken) { & powershell -ExecutionPolicy Bypass -File (Join-Path $back 'infra\aws\probar-mq-admin.ps1') -Base 'http://localhost:8000' -Token $Token }
else { Mal 'Sin token: salto la prueba del administrador.' }
Pausa

# ---------- IE10 Kafka
Titulo 'IE10 (15%) - Kafka: 3 Zookeeper + 3 brokers con Docker Compose'
Paso 'Brokers registrados en Zookeeper'
Dx at-zk-1 'zookeeper-shell localhost:2181 ls /brokers/ids 2>/dev/null | tail -1'
Paso 'Rol de cada Zookeeper en el ensamble (1 leader + 2 follower)'
foreach ($z in 'at-zk-1', 'at-zk-2', 'at-zk-3') {
  $modo = Dx $z 'echo srvr | (nc localhost 2181 2>/dev/null || (exec 3<>/dev/tcp/localhost/2181; echo srvr >&3; cat <&3)) | grep Mode'
  Info "$z  $modo"
}
Paso 'Topicos: particiones, replicas, lideres e ISR'
Dx at-kafka-1 'kafka-topics --bootstrap-server kafka-1:29092 --describe --topic deliveries.events 2>/dev/null'
Dx at-kafka-1 'kafka-topics --bootstrap-server kafka-1:29092 --describe --topic audit.timeline 2>/dev/null'
Decir '3 Zookeeper: metadatos y eleccion del controller; con quorum 2 de 3 tolera la caida de 1. 3 brokers con replica 3 y min.insync.replicas=2: si cae un broker, otra replica asume como lider y se sigue escribiendo con acks=all.'
Decir 'deliveries.events: delete, 7 dias. audit.timeline: compact,delete, 30 dias (compact deja el ultimo valor por clave).'
Info 'Kafka UI -> Brokers (3) y Topics.'
Pausa

# ---------- IE11 Kafka productores/consumidores
Titulo 'IE11 (10%) - Microservicios con topicos: clave, particion, offset, consumer groups y lag'
Paso 'Ultimos eventos de deliveries.events con su clave, particion y offset'
Dx at-kafka-1 'kafka-console-consumer --bootstrap-server kafka-1:29092 --topic deliveries.events --from-beginning --timeout-ms 6000 --property print.key=true --property print.partition=true --property print.offset=true 2>/dev/null | tail -6 | cut -c1-120'
Decir 'La clave es el codigo del pedido: particion = hash(clave) % 3. Todos los eventos del mismo pedido caen en la misma particion y se leen en orden; pedidos distintos se procesan en paralelo.'
Paso 'Dos consumer groups leyendo el MISMO topico (analitica y auditoria)'
foreach ($g in 'audit-consumer', 'report-consumer', 'report-timeline') {
  Write-Host "   -- $g" -ForegroundColor White
  Dx at-kafka-1 "kafka-consumer-groups --bootstrap-server kafka-1:29092 --describe --group $g 2>/dev/null | grep -v '^$' | cut -c1-110"
}
Decir 'Cola vs stream: en RabbitMQ un mensaje lo consume UNO y desaparece con el ACK. En Kafka el evento queda retenido en el log; cada grupo lleva su propio offset y todos leen todo. Lag = ultimo offset - offset confirmado.'
if ($hayToken -and -not $SinPausas) {
  $r = Read-Host "`n   Mostrar el LAG en vivo? Detengo at-report, creo un pedido y lo vuelvo a encender (s/N)"
  if ($r -match '^s') {
    D stop at-report | Out-Null; Bien 'at-report detenido'
    $h = @{ Authorization = "Bearer $Token" }
    try {
      $p = @(Invoke-RestMethod 'http://localhost:8000/api/catalog/productos' -Headers $h)[0]; if ($p.value) { $p = $p.value[0] }
      $b = @(Invoke-RestMethod 'http://localhost:8000/api/catalog/bodegas' -Headers $h)[0];  if ($b.value) { $b = $b.value[0] }
      $e = Invoke-RestMethod -Method Post 'http://localhost:8000/api/deliveries' -Headers $h -ContentType 'application/json' -Body (@{ productoId = $p.id; bodegaId = $b.id; cantidad = 50 } | ConvertTo-Json)
      Bien "pedido $($e.codigo) creado con report apagado"
    } catch { Mal "no pude crear el pedido: $($_.Exception.Message)" }
    Start-Sleep 3
    Dx at-kafka-1 "kafka-consumer-groups --bootstrap-server kafka-1:29092 --describe --group report-consumer 2>/dev/null | awk 'NR>1{print `$3, `$4, `$5, `$6}'"
    Info 'Kafka UI -> Consumers -> report-consumer muestra el lag > 0. Enter para encender report.'
    Pausa
    D start at-report | Out-Null; Start-Sleep 25
    Dx at-kafka-1 "kafka-consumer-groups --bootstrap-server kafka-1:29092 --describe --group report-consumer 2>/dev/null | awk 'NR>1{print `$3, `$4, `$5, `$6}'"
    Bien 'report alcanzo el ultimo offset: lag 0'
  }
}
Pausa

# ---------- IE12 admin Kafka
Titulo 'IE12 (5%) - Microservicio administrador de Kafka (ms-agrotrack-kafka-admin)'
Decir 'Crear, listar, modificar configuracion, aumentar particiones y eliminar topicos; listar consumer groups con su lag y mover offsets (solo con el grupo detenido).'
if ($hayToken) { & powershell -ExecutionPolicy Bypass -File (Join-Path $back 'infra\aws\probar-kafka-admin.ps1') -Base 'http://localhost:8000' -Token $Token }
else { Mal 'Sin token: salto la prueba del administrador.' }
Pausa

# ---------- tolerancia a fallos
if (-not $SinPausas) {
  $r = Read-Host "`n   Demostrar tolerancia a fallos de Kafka (detener un broker y seguir operando)? (s/N)"
  if ($r -match '^s') {
    Titulo 'Tolerancia a fallos: cae kafka-2'
    D stop at-kafka-2 | Out-Null; Bien 'at-kafka-2 detenido'; Start-Sleep 15
    Dx at-kafka-1 'kafka-topics --bootstrap-server kafka-1:29092 --describe --topic deliveries.events 2>/dev/null | tail -3'
    Decir 'El ISR quedo con 2 replicas (>= min.insync.replicas=2): se sigue escribiendo y leyendo. Los lideres de kafka-2 pasaron a otro broker.'
    if ($hayToken) { & powershell -ExecutionPolicy Bypass -File (Join-Path $demo 'ensayo.ps1') -Token $Token | Select-String 'OK|FALLA|ENSAYO' | ForEach-Object { "   $_" } }
    Pausa 'Enter para volver a encender kafka-2'
    D start at-kafka-2 | Out-Null; Bien 'at-kafka-2 encendido; vuelve al ISR en unos segundos'
  }
}

# ================================================================== 5. resumen
Titulo 'Resumen de la pauta'
@(
  'IE1  11%  Backend: 9 microservicios + gateway, todos sanos; flujo completo OK',
  'IE2   9%  Frontend Angular: Inicio, Entregas, Catalogo, Reporteria, Auditoria, Usuarios',
  'IE3   6%  MSAL + Entra ID: Auth Code + PKCE, guards, interceptor, roles/scp en claims',
  'IE4   6%  JWT validado en gateway (401/403/404), BFF y cada microservicio',
  'IE5   6%  PostgreSQL: una base por servicio, JPA, repositorios, Flyway',
  'IE6   8%  RabbitMQ: cluster de 2 nodos en Docker Compose',
  'IE7  12%  3 colas, exchanges direct y topic, @RabbitListener con ACK manual',
  'IE8   6%  3 DLQ; mensajes fallidos registrados en el log [dlq]',
  'IE9   6%  mq-admin: crear/eliminar colas, exchanges y bindings (DTO validados)',
  'IE10 15%  Kafka: 3 Zookeeper + 3 brokers + Kafka UI; replica 3, min.insync 2',
  'IE11 10%  2 topicos, clave = codigo del pedido, 2 grupos sobre el mismo topico, lag',
  'IE12  5%  kafka-admin: topicos, configuraciones, particiones y consumer groups'
) | ForEach-Object { Bien $_ }

Titulo 'Conceptos para explicar'
@(
  'JWT: header.payload.firma. iss = emisor (Azure), aud = nuestra API, exp/nbf = vigencia, roles/scp = permisos. Firma RS256 verificada con el JWKS.',
  'Cola vs stream: la cola entrega cada mensaje a UN consumidor y lo borra con el ACK; el stream retiene el log y cada grupo lo lee completo con su offset.',
  'DLQ: guarda lo que no se pudo procesar (invalido o reintentos agotados) para no perderlo ni bloquear la cola; se revisa y reprocesa.',
  '3 Zookeeper: metadatos y controller, quorum 2 de 3. 3 brokers + replica 3 + min.insync 2: tolera la caida de 1 broker sin perder escrituras.',
  'Particion: unidad de orden y paralelismo. Replica: copia en otro broker. Clave: elige la particion. Retencion: cuanto se guarda (delete/compact).',
  'Consumer group: consumidores que se reparten particiones. Offset: posicion leida. Lag: cuanto le falta al grupo para alcanzar el final.',
  'Administracion: mq-admin (/api/mq) y kafka-admin (/api/kafka) por REST con rol ADMIN, mas RabbitMQ Management y Kafka UI.'
) | ForEach-Object { Info "- $_" }

Write-Host ''
Info "Frontend  http://localhost:4200   |  Kafka UI  http://localhost:8080   |  RabbitMQ  http://localhost:15672"
Info "Repetir la demo:   powershell -ExecutionPolicy Bypass -File `"$PSCommandPath`" -SoloDemo -Carpeta `"$Carpeta`""
Info "Detener todo:      powershell -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Bajar -Carpeta `"$Carpeta`""
Write-Host ''
exit 0
