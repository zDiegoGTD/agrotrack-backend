<#
.SYNOPSIS
  Ensayo del flujo del EFT contra la demo local, con un token real de Azure
  de un usuario que tenga los roles ADMIN, CLIENTE y OPERADOR:

    1-2 el gateway valida el token y deriva al BFF
    3   se crea un pedido (entrega) y se lee en Postgres
    4   RabbitMQ: los comandos se consumen; un mensaje roto termina en la DLQ
    5   Kafka: el evento lleva la clave del pedido; particion, offset y lag de
        cada consumer group (audit-consumer y report-consumer)

.EXAMPLE
  .\ensayo.ps1 -Token eyJ0eXAi...
#>
param([Parameter(Mandatory)] [string]$Token, [string]$Gateway = 'http://localhost:8000')
$ErrorActionPreference = 'Continue'
$docker = (Get-Command docker -ErrorAction SilentlyContinue).Source
if (-not $docker) { $docker = "$env:LOCALAPPDATA\Programs\DockerDesktop\resources\bin\docker.exe" }
$envDemo = Get-Content (Join-Path $PSScriptRoot '.env.demo') | ConvertFrom-StringData
$fallos = 0
function Ok($c, [string]$m) {
  if ([bool]$c) { Write-Host "  OK    $m" -ForegroundColor Green } else { Write-Host "  FALLA $m" -ForegroundColor Red; $script:fallos++ }
}
function Api([string]$metodo, [string]$ruta, $cuerpo = $null) {
  $p = @{ Method = $metodo; Uri = "$Gateway$ruta"; Headers = @{ Authorization = "Bearer $Token" }; TimeoutSec = 30 }
  if ($null -ne $cuerpo) { $p.Body = [Text.Encoding]::UTF8.GetBytes(($cuerpo | ConvertTo-Json -Compress)); $p.ContentType = 'application/json; charset=utf-8' }
  Invoke-RestMethod @p
}
function Sh([string]$contenedor, [string]$cmd) { (& $docker exec $contenedor sh -c $cmd 2>$null) -join "`n" }

Write-Host "`n== 1-2 Login y validacion" -ForegroundColor Cyan
$yo = Api GET '/api/me'
Ok ($null -ne $yo) "gateway + BFF aceptan el token ($($yo.nombre); roles $($yo.roles -join ','))"

Write-Host "`n== 3 Persistencia" -ForegroundColor Cyan
$stamp = Get-Date -Format 'HHmmss'
$prod = Api POST '/api/catalog/productos' @{ codigo = "EFT-$stamp"; nombre = 'Trigo demo EFT'; unidadMedida = 'KG'; tarifa = 120.5 }
$bod  = Api POST '/api/catalog/bodegas' @{ nombre = "Bodega EFT $stamp"; ubicacion = 'Talca'; capacidadTotal = 1000 }
$ent  = Api POST '/api/deliveries' @{ productoId = $prod.id; bodegaId = $bod.id; cantidad = 300 }
Ok ($ent.codigo) "pedido creado: $($ent.codigo) ($($ent.estado))"
$fila = (& $docker exec at-postgres psql -U agro_deliveries -d agro_deliveries -tA -c "select codigo, estado from entrega where codigo = '$($ent.codigo)'" 2>$null) -join ' ' 
Ok ($fila -like "$($ent.codigo)*") "fila en Postgres: $fila"

Write-Host "`n== 4 RabbitMQ (cola de trabajo y DLQ)" -ForegroundColor Cyan
Api PUT "/api/deliveries/$($ent.id)/status" @{ status = 'RECIBIDA'; pesoRecibido = 280 } | Out-Null
Start-Sleep 4
$notify = Sh 'at-notify' 'true'; $logs = (& $docker logs at-notify --since 1m 2>&1) -join "`n"
Ok ($logs -match [regex]::Escape($ent.codigo)) 'notify consumio el comando de la recepcion (ticket con ACK)'
$u = $envDemo.RABBITMQ_USER; $pw = $envDemo.RABBITMQ_PASSWORD
$auth = @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${u}:${pw}")) }
$antes = (Invoke-RestMethod "http://localhost:15672/api/queues/%2F/q.cmd.email.dlq" -Headers $auth).messages
$pub = @{ properties = @{}; routing_key = 'q.cmd.email'; payload = '{roto'; payload_encoding = 'string' } | ConvertTo-Json
Invoke-RestMethod -Method Post "http://localhost:15672/api/exchanges/%2F/amq.default/publish" -Headers $auth -Body $pub -ContentType 'application/json' | Out-Null
$despues = $antes; $limite = (Get-Date).AddSeconds(20)
do { Start-Sleep 2; $despues = (Invoke-RestMethod "http://localhost:15672/api/queues/%2F/q.cmd.email.dlq" -Headers $auth).messages } while ($despues -le $antes -and (Get-Date) -lt $limite)
Ok ($despues -gt $antes) "mensaje roto en q.cmd.email.dlq ($antes -> $despues)"
Ok (((& $docker logs at-notify --since 1m 2>&1) -join "`n") -match 'dlq') 'notify dejo el rechazo en su log ([dlq])'

Write-Host "`n== 5 Kafka (stream, clave, particion, offset, lag)" -ForegroundColor Cyan
Start-Sleep 3
$msgs = Sh 'at-kafka-1' "kafka-console-consumer --bootstrap-server kafka-1:29092 --topic deliveries.events --from-beginning --timeout-ms 8000 --property print.key=true --property print.partition=true --property print.offset=true 2>/dev/null | grep '$($ent.codigo)' | cut -c1-110"
Ok ($msgs) "eventos del pedido con su clave:`n$($msgs -replace '(?m)^','          ')"
$parts = @([regex]::Matches($msgs, 'Partition:(\d+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
Ok ($parts.Count -eq 1) "todos en la misma particion ($($parts -join ',')): misma clave = mismo orden"
foreach ($g in 'audit-consumer', 'report-consumer') {
  $d = Sh 'at-kafka-1' "kafka-consumer-groups --bootstrap-server kafka-1:29092 --describe --group $g 2>/dev/null | grep deliveries.events"
  $lag = ($d -split "`n" | ForEach-Object { ($_ -split '\s+')[5] } | Where-Object { $_ -match '^\d+$' } | Measure-Object -Sum).Sum
  Ok ($d) "$g lee deliveries.events, lag total $lag"
}
$tl = @(); $limite = (Get-Date).AddSeconds(20)
do { Start-Sleep 2; $r = Api GET "/api/audit/deliveries/$($ent.codigo)/timeline"; $tl = if ($null -ne $r.value) { @($r.value) } else { @($r) } } while ($tl.Count -lt 2 -and (Get-Date) -lt $limite)
Ok ($tl.Count -ge 2) "audit (grupo audit-consumer) tiene $($tl.Count) eventos en el timeline"

Write-Host ''
if ($fallos) { Write-Host "ENSAYO CON $fallos FALLAS" -ForegroundColor Red; exit 1 }
Write-Host "ENSAYO OK - el flujo del EFT funciona de punta a punta." -ForegroundColor Green
Write-Host "Mira ahora: Kafka UI http://localhost:8080 (Topics -> deliveries.events, Consumers) y RabbitMQ http://localhost:15672 (q.cmd.email.dlq)."
