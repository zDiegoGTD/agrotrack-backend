<#
.SYNOPSIS
  Demo: el API Manager local (ms-agrotrack-gateway, :8000) valida el JWT.
    sin token            -> 401
    token alterado       -> 401  (la firma no calza)
    token valido         -> 200  (GET /api/me, el BFF vuelve a validar)
    ruta no declarada    -> 404  (una ruta por endpoint)
    BFF directo :8081    -> no expuesto (solo se entra por el gateway)

  El token valido se copia del navegador (DevTools -> Network -> cabecera
  Authorization de cualquier llamada a localhost:8000, sin "Bearer ").

.EXAMPLE
  .\probar-gateway.ps1 -Token eyJ0eXAi...
#>
param([string]$Token, [string]$Gateway = 'http://localhost:8000')

function Probar([string]$nombre, [string]$url, [hashtable]$h, [int]$esperado) {
  try {
    $r = Invoke-WebRequest -Uri $url -Headers $h -UseBasicParsing -TimeoutSec 10
    $code = [int]$r.StatusCode
  } catch {
    $code = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
  }
  $ok = $code -eq $esperado
  $color = if ($ok) { 'Green' } else { 'Red' }
  $txt = if ($code -eq 0) { 'sin respuesta' } else { $code }
  Write-Host ("  {0,-32} esperado {1}  obtuvo {2}" -f $nombre, $esperado, $txt) -ForegroundColor $color
}

Write-Host "== API Manager local $Gateway" -ForegroundColor Cyan
Probar 'sin token'                "$Gateway/api/me" @{} 401
$falso = 'eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJ4Iiwic2NwIjoiYWNjZXNzX2FzX3VzZXIifQ.firma-falsa'
Probar 'token con firma falsa'    "$Gateway/api/me" @{ Authorization = "Bearer $falso" } 401

if ($Token) {
  if ($Token.Length -gt 20) {
    # Un caracter cambiado en la firma basta para que el token deje de ser valido
    $alterado = $Token.Substring(0, $Token.Length - 4) + 'AAAA'
    Probar 'token real alterado'  "$Gateway/api/me" @{ Authorization = "Bearer $alterado" } 401
  }
  Probar 'token valido GET /api/me' "$Gateway/api/me" @{ Authorization = "Bearer $Token" } 200
  Probar 'ruta no declarada'        "$Gateway/api/no-existe" @{ Authorization = "Bearer $Token" } 404
} else {
  Write-Host '  (pasa -Token <jwt> para probar 200 y 404 con un token real de Azure)' -ForegroundColor Yellow
}
Probar 'BFF directo (no expuesto)' 'http://localhost:8081/api/me' @{} 0
