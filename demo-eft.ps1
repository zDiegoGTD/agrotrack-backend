<#
.SYNOPSIS
  AgroTrack - Examen Final Transversal (DSY1107). Script unico para cualquier PC
  con Windows y Docker Desktop:

    1. Comprueba Docker y la memoria
    2. Descarga backend y frontend de GitHub (sin git) y prepara la demo local
    3. Levanta TODA la solucion con Docker Compose (21 contenedores):
       Postgres, RabbitMQ x2, Zookeeper x3, Kafka x3, Kafka UI,
       9 microservicios, API Manager (gateway) y frontend
    4. Recorre la pauta IE1..IE12 y el flujo del EFT, paso a paso,
       con pausas para mostrar cada cosa en pantalla
    5. Repasa los conceptos que hay que explicar

  Uso (PowerShell, desde cualquier carpeta):
    powershell -ExecutionPolicy Bypass -File .\demo-eft.ps1

  Opciones:
    -Carpeta  donde se instala (por defecto Escritorio\agrotrack-eft)
    -SoloDemo no descarga ni levanta: recorre la demo sobre lo ya levantado
    -SinPausas  corre todo de corrido (para ensayar)
    -Bajar    detiene todos los contenedores
#>
param(
  [string]$Carpeta = (Join-Path ([Environment]::GetFolderPath('Desktop')) 'agrotrack-eft'),
  [switch]$SoloDemo,
  [switch]$SinPausas,
  [switch]$Bajar,
  # Token de Azure (sin 'Bearer'); si falta, se pide durante la demo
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

$back  = Join-Path $Carpeta 'agrotrack-backend'
$front = Join-Path $back 'frontend-agrotrack'
$demo  = Join-Path $back 'infra\demo'

# ------------------------------------------------------------------ utilidades
function Titulo([string]$t) { Write-Host ''; Write-Host ('=' * 78) -ForegroundColor DarkCyan; Write-Host "  $t" -ForegroundColor Cyan; Write-Host ('=' * 78) -ForegroundColor DarkCyan }
function Paso([string]$t)   { Write-Host "`n>> $t" -ForegroundColor Yellow }
function Info([string]$t)   { Write-Host "   $t" -ForegroundColor Gray }
function Bien([string]$t)   { Write-Host "   OK  $t" -ForegroundColor Green }
function Mal([string]$t)    { Write-Host "   !!  $t" -ForegroundColor Red }
function Decir([string]$t)  { Write-Host "   DECIR: $t" -ForegroundColor Magenta }
function Pausa([string]$t = 'Enter para continuar') { if (-not $SinPausas) { Read-Host "`n   [$t]" | Out-Null } }
function Abrir([string]$url) { try { Start-Process $url } catch { Info "Abre a mano: $url" } }

function Buscar-Docker {
  $c = (Get-Command docker -ErrorAction SilentlyContinue).Source
  foreach ($p in @($c, "$env:ProgramFiles\Docker\Docker\resources\bin\docker.exe",
                   "$env:LOCALAPPDATA\Programs\DockerDesktop\resources\bin\docker.exe")) {
    if ($p -and (Test-Path $p)) { return $p }
  }
  return $null
}
$docker = Buscar-Docker
function D { & $docker @args 2>&1 | ForEach-Object { "$_" } }
function Dx([string]$cont, [string]$cmd) { & $docker exec $cont sh -c $cmd 2>&1 | ForEach-Object { "$_" } }

function Compose-Args {
  @('compose', '-p', 'agrotrack', '--env-file', (Join-Path $demo '.env.demo'),
    '-f', (Join-Path $back 'infra\mq\compose.yml'), '-f', (Join-Path $back 'infra\kafka\compose.yml'),
    '-f', (Join-Path $back 'infra\apps\compose.yml'), '-f', (Join-Path $demo 'compose.yml'))
}

# ------------------------------------------------------------------ 1. requisitos
Titulo 'AgroTrack - EFT DSY1107 - demo local completa'
if (-not $docker) {
  Mal 'No encuentro Docker. Instala Docker Desktop: https://www.docker.com/products/docker-desktop/'
  Info 'O con winget:  winget install -e --id Docker.DockerDesktop   (luego reinicia y abre Docker Desktop)'
  exit 1
}
& $docker info *> $null
if ($LASTEXITCODE -ne 0) {
  Info 'Docker esta instalado pero no corriendo: abro Docker Desktop y espero...'
  foreach ($exe in "$env:ProgramFiles\Docker\Docker\Docker Desktop.exe", "$env:LOCALAPPDATA\Programs\DockerDesktop\Docker Desktop.exe") {
    if (Test-Path $exe) { Start-Process $exe; break }
  }
  $limite = (Get-Date).AddMinutes(4)
  do { Start-Sleep 5; & $docker info *> $null } while ($LASTEXITCODE -ne 0 -and (Get-Date) -lt $limite)
  if ($LASTEXITCODE -ne 0) { Mal 'Docker no respondio. Abre Docker Desktop, espera a que diga "Engine running" y vuelve a correr el script.'; exit 1 }
}
Bien "Docker $((& $docker version --format '{{.Server.Version}}') 2>$null)"
$ramGb = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)
if ($ramGb -lt 12) { Mal "El PC tiene $ramGb GB de RAM; la solucion completa usa ~9 GB. Cierra otros programas." } else { Bien "RAM: $ramGb GB" }

if ($Bajar) {
  if (Test-Path $demo) { Push-Location (Join-Path $back 'infra'); & $docker @(Compose-Args) down 2>&1 | Out-Null; Pop-Location }
  Bien 'Contenedores detenidos (los datos se conservan; usa "down -v" para borrarlos).'; exit 0
}

# ------------------------------------------------------------------ 2. descarga y preparacion
if (-not $SoloDemo) {
  Titulo 'Preparacion: codigo fuente y configuracion'
  New-Item -ItemType Directory -Force $Carpeta | Out-Null
  if (-not (Test-Path (Join-Path $back 'infra\demo\compose.yml'))) {
    Paso 'Descargando backend desde GitHub'
    $zip = Join-Path $env:TEMP 'agrotrack-backend.zip'
    Invoke-WebRequest $REPO_BACK -OutFile $zip -UseBasicParsing
    $tmp = Join-Path $env:TEMP 'agrotrack-back-x'; Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    Expand-Archive $zip $tmp -Force
    Move-Item (Get-ChildItem $tmp | Select-Object -First 1).FullName $back
    Bien "backend en $back"
  } else { Bien "backend ya estaba en $back" }

  if (-not (Test-Path (Join-Path $front 'package.json'))) {
    Paso 'Descargando frontend desde GitHub'
    $zip = Join-Path $env:TEMP 'agrotrack-frontend.zip'
    Invoke-WebRequest $REPO_FRONT -OutFile $zip -UseBasicParsing
    $tmp = Join-Path $env:TEMP 'agrotrack-front-x'; Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    Expand-Archive $zip $tmp -Force
    Move-Item (Get-ChildItem $tmp | Select-Object -First 1).FullName $front
    Bien "frontend en $front"
  } else { Bien 'frontend ya estaba' }

  Paso 'Configurando el frontend para la demo local (MSAL -> gateway :8000)'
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
  Bien 'environment.azure.ts y Dockerfile listos'

  Paso 'Levantando la solucion completa (la primera vez tarda 10-20 min: compila 11 imagenes)'
  & powershell -ExecutionPolicy Bypass -File (Join-Path $demo 'levantar.ps1')
}

# ------------------------------------------------------------------ 3. esperar a que todo este sano
Paso 'Esperando a que los 21 contenedores esten sanos'
$limite = (Get-Date).AddMinutes(10)
do {
  $lineas = @(& $docker ps --filter 'name=at-' --format '{{.Names}}|{{.Status}}' 2>$null)
  $pend = @($lineas | Where-Object { $_ -match 'starting|unhealthy|Restarting' })
  if ($lineas.Count -ge 21 -and $pend.Count -eq 0) { break }
  Info "$($lineas.Count) arriba, $($pend.Count) arrancando..."; Start-Sleep 10
} while ((Get-Date) -lt $limite)
if ($pend.Count -or $lineas.Count -lt 21) {
  Mal "No todo quedo sano ($($lineas.Count) contenedores). Reintento el arranque una vez (RabbitMQ a veces tarda la primera vez)."
  Push-Location (Join-Path $back 'infra'); & $docker @(Compose-Args) up -d 2>&1 | Out-Null; Pop-Location; Start-Sleep 60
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
Start-Sleep 5
$desp = (Invoke-RestMethod 'http://localhost:15672/api/queues/%2F/q.cmd.email.dlq' -Headers $rabbitAuth).messages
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
