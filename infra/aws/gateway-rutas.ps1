<#
.SYNOPSIS
  EFT: "una ruta por endpoint del backend". Reemplaza la ruta comodin
  ANY /api/{proxy+} por una ruta explicita (METODO /api/...) por cada endpoint
  de los microservicios, todas con el authorizer JWT 'azure-ad' y el scope
  access_as_user. Lo que no tenga ruta lo rechaza el Gateway con 404 sin
  tocar el BFF.

  Requiere haber corrido antes gateway.ps1 (API, authorizer y secreto).

.EXAMPLE
  .\gateway-rutas.ps1
  .\gateway-rutas.ps1 -MantenerComodin   # agrega las rutas sin borrar ANY /api/{proxy+}
#>
param(
  [string]$Region = 'us-east-1',
  [string]$Nombre = 'agrotrack-api',
  [switch]$MantenerComodin
)
$ErrorActionPreference = 'Stop'
$env:AWS_DEFAULT_REGION = $Region
$env:AWS_PAGER = ''
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
function Aws {
  $ErrorActionPreference = 'Continue'
  $out = & aws.exe @args 2>&1
  if ($LASTEXITCODE -ne 0) { throw "aws $($args -join ' ') -> $($out | Out-String)" }
  return (($out | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) | Out-String)
}

# Un endpoint por linea: METODO ruta. Las variables van entre llaves.
$rutas = @(
  # bff
  'GET /api/me'
  # deliveries (pedidos/entregas)
  'POST /api/deliveries'
  'GET /api/deliveries'
  'GET /api/deliveries/{id}'
  'PUT /api/deliveries/{id}/status'
  'GET /api/deliveries/{id}/transiciones'
  # catalog
  'GET /api/catalog/bodegas'
  'POST /api/catalog/bodegas'
  'GET /api/catalog/bodegas/{id}'
  'PUT /api/catalog/bodegas/{id}'
  'POST /api/catalog/bodegas/{id}/capacidad/reservar'
  'POST /api/catalog/bodegas/{id}/capacidad/liberar'
  'GET /api/catalog/productos'
  'POST /api/catalog/productos'
  'GET /api/catalog/productos/{id}'
  'PUT /api/catalog/productos/{id}'
  'GET /api/catalog/services'
  'POST /api/catalog/services'
  'GET /api/catalog/services/{id}'
  'PUT /api/catalog/services/{id}'
  # audit
  'GET /api/audit/events'
  'GET /api/audit/deliveries/{codigo}/timeline'
  # report
  'GET /api/report/kpis'
  'GET /api/report/top-services'
  'GET /api/report/top-productos'
  'GET /api/report/actividad'
  # users
  'POST /api/users/sincronizar'
  'GET /api/users'
  'GET /api/users/me'
  'GET /api/users/{id}'
  'PUT /api/users/{id}/estado'
  'PUT /api/users/{id}/perfil'
  # mq-admin (RabbitMQ)
  'GET /api/mq/topology'
  'GET /api/mq/protegidos'
  'POST /api/mq/queues'
  'GET /api/mq/queues/{nombre}'
  'DELETE /api/mq/queues/{nombre}'
  'DELETE /api/mq/queues/{nombre}/mensajes'
  'POST /api/mq/exchanges'
  'DELETE /api/mq/exchanges/{nombre}'
  'POST /api/mq/bindings'
  'DELETE /api/mq/bindings'
  # kafka-admin
  'GET /api/kafka/topics'
  'POST /api/kafka/topics'
  'GET /api/kafka/topics/{nombre}'
  'DELETE /api/kafka/topics/{nombre}'
  'PATCH /api/kafka/topics/{nombre}/config'
  'POST /api/kafka/topics/{nombre}/particiones'
  'GET /api/kafka/protegidos'
  'GET /api/kafka/consumer-groups'
  'GET /api/kafka/consumer-groups/{grupo}'
  'POST /api/kafka/consumer-groups/{grupo}/topics/{topico}/offsets'
)

$hosts = Get-Content (Join-Path $root 'infra\.aws-hosts.json') -Raw | ConvertFrom-Json
$appsIp = $hosts.apps.publica
$secreto = ((Get-Content (Join-Path $root 'infra\.env.aws')) | Where-Object { $_ -like 'GATEWAY_SECRETO=*' }) -replace '^GATEWAY_SECRETO=', ''
if (-not $secreto) { throw 'Falta GATEWAY_SECRETO en infra/.env.aws: corre antes gateway.ps1' }

$apiId = (Aws apigatewayv2 get-apis --query "Items[?Name=='$Nombre'].ApiId | [0]" --output text).Trim()
if (-not $apiId -or $apiId -eq 'None') { throw "No existe la API '$Nombre': corre antes gateway.ps1" }
$authId = (Aws apigatewayv2 get-authorizers --api-id $apiId --query "Items[?Name=='azure-ad'].AuthorizerId | [0]" --output text).Trim()
if (-not $authId -or $authId -eq 'None') { throw "No existe el authorizer azure-ad: corre antes gateway.ps1" }

# Integracion para rutas explicitas: misma ruta que pidio el cliente hacia el BFF.
# overwrite:path = $request.path conserva /api/... tal cual (no hay {proxy}).
$uriBase = "http://${appsIp}:8081"
$paramsFile = Join-Path $env:TEMP 'agrotrack-gateway-rutas.json'
@{ 'append:header.X-Origen-Gateway' = $secreto; 'overwrite:path' = '$request.path' } | ConvertTo-Json -Compress | Set-Content $paramsFile -Encoding ASCII
$intId = (Aws apigatewayv2 get-integrations --api-id $apiId --query "Items[?IntegrationUri=='$uriBase'].IntegrationId | [0]" --output text).Trim()
if (-not $intId -or $intId -eq 'None') {
  $intId = (Aws apigatewayv2 create-integration --api-id $apiId --integration-type HTTP_PROXY --integration-method ANY --integration-uri $uriBase --payload-format-version 1.0 --request-parameters "file://$paramsFile" --query 'IntegrationId' --output text).Trim()
  Write-Host "   integracion por ruta creada $intId"
} else {
  Aws apigatewayv2 update-integration --api-id $apiId --integration-id $intId --request-parameters "file://$paramsFile" | Out-Null
  Write-Host "   integracion por ruta actualizada $intId"
}
Remove-Item $paramsFile -ErrorAction SilentlyContinue

$existentes = @{}
(Aws apigatewayv2 get-routes --api-id $apiId --query 'Items[].[RouteKey,RouteId]' --output text) -split "`r?`n" |
  Where-Object { $_ } | ForEach-Object { $p = $_ -split "`t"; $existentes[$p[0]] = $p[1] }

foreach ($r in $rutas) {
  if ($existentes.ContainsKey($r)) {
    Aws apigatewayv2 update-route --api-id $apiId --route-id $existentes[$r] --target "integrations/$intId" --authorization-type JWT --authorizer-id $authId --authorization-scopes access_as_user | Out-Null
    Write-Host "   = $r"
  } else {
    Aws apigatewayv2 create-route --api-id $apiId --route-key $r --target "integrations/$intId" --authorization-type JWT --authorizer-id $authId --authorization-scopes access_as_user | Out-Null
    Write-Host "   + $r" -ForegroundColor Green
  }
}

# CORS: solo los metodos que realmente usa el backend (PATCH lo usa kafka-admin)
$invokeCors = (Aws apigatewayv2 get-api --api-id $apiId --query 'ApiEndpoint' --output text).Trim()
Aws apigatewayv2 update-api --api-id $apiId --cors-configuration "AllowOrigins=$invokeCors,http://$appsIp,http://localhost:4200,AllowMethods=GET,POST,PUT,PATCH,DELETE,OPTIONS,AllowHeaders=Authorization,Content-Type,Accept,MaxAge=3600" | Out-Null

if (-not $MantenerComodin -and $existentes.ContainsKey('ANY /api/{proxy+}')) {
  Aws apigatewayv2 delete-route --api-id $apiId --route-id $existentes['ANY /api/{proxy+}'] | Out-Null
  Write-Host '   - ANY /api/{proxy+} eliminada: solo responden las rutas declaradas' -ForegroundColor Yellow
}
# OPTIONS /api/{proxy+} se mantiene sin authorizer para el preflight CORS.

Write-Host "`n   $($rutas.Count) rutas con JWT + scope access_as_user en $invokeCors" -ForegroundColor Green
