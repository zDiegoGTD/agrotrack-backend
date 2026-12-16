<#
.SYNOPSIS
  Demo local de los administradores (IE9 RabbitMQ, IE12 Kafka) pasando por
  el API Manager local (http://localhost:8000) con un token real de Azure.

  El token se copia del navegador: DevTools -> Network -> cualquier llamada a
  localhost:8000 -> cabecera Authorization, sin "Bearer ". Debe ser de un
  usuario con rol ADMIN.

.EXAMPLE
  .\probar-admin.ps1 -Token eyJ0eXAi...
  .\probar-admin.ps1 -Token eyJ0eXAi... -Solo mq -Pausa
#>
param(
  [Parameter(Mandatory)] [string]$Token,
  [ValidateSet('mq', 'kafka', 'ambos')] [string]$Solo = 'ambos',
  [switch]$Pausa
)
$aws = Join-Path (Split-Path $PSScriptRoot -Parent) 'aws'
$extra = @{ Base = 'http://localhost:8000'; Token = $Token }
if ($Pausa) { $extra.Pausa = $true }
if ($Solo -ne 'kafka') { & (Join-Path $aws 'probar-mq-admin.ps1') @extra }
if ($Solo -ne 'mq')    { & (Join-Path $aws 'probar-kafka-admin.ps1') @extra }
