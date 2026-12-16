<#
.SYNOPSIS
  Replica la identidad de AgroTrack en el tenant de la cuenta con la que se
  hizo `az login` (docs/07-azure-app-registration.md, automatizado):

    AgroTrack API  scope access_as_user, 4 App Roles, tokens v2,
                   asignacion requerida, AgroTrack Web preautorizada
    AgroTrack Web  SPA con redirect http://localhost:4200, permiso a la API

  Asigna los 4 roles a la cuenta conectada y escribe los IDs en
  infra/azure/.azure-ids.json. Es idempotente: si las apps existen, las reutiliza.

.EXAMPLE
  az login
  .\crear-apps.ps1
#>
param([string[]]$RedirectUris = @('http://localhost:4200'))
$ErrorActionPreference = 'Stop'
$tmp = Join-Path $env:TEMP 'agrotrack-azure'; New-Item -ItemType Directory -Force $tmp | Out-Null

function Az { # PS 5.1: el stderr de az no debe cortar el script; el codigo de salida si
  $ErrorActionPreference = 'Continue'
  $out = & az @args 2>&1
  if ($LASTEXITCODE -ne 0) { throw "az $($args -join ' ') -> $($out | Out-String)" }
  ($out | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] }) -join "`n"
}
function Graph([string]$metodo, [string]$url, $cuerpo) {
  $f = Join-Path $tmp ([guid]::NewGuid().ToString() + '.json')
  [IO.File]::WriteAllText($f, ($cuerpo | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $false))
  $r = Az rest --method $metodo --url "https://graph.microsoft.com/v1.0/$url" --headers 'Content-Type=application/json' --body "@$f"
  Remove-Item $f
  if ($r) { $r | ConvertFrom-Json }
}
function App([string]$nombre) {
  $id = Az ad app list --display-name $nombre --query '[0].appId' -o tsv
  if (-not $id) { $id = Az ad app create --display-name $nombre --sign-in-audience AzureADMyOrg --query appId -o tsv; Write-Host "  + app $nombre $id" -ForegroundColor Green }
  else { Write-Host "  = app $nombre $id" }
  $id
}
function Sp([string]$appId) {
  $id = Az ad sp list --filter "appId eq '$appId'" --query '[0].id' -o tsv
  if (-not $id) { $id = Az ad sp create --id $appId --query id -o tsv }
  $id
}

$tenant = Az account show --query tenantId -o tsv
$yo = Az ad signed-in-user show --query id -o tsv
$upn = Az ad signed-in-user show --query userPrincipalName -o tsv
Write-Host "Tenant $tenant  usuario $upn" -ForegroundColor Cyan

# ---------- AgroTrack API ----------
$apiAppId = App 'AgroTrack API'
$apiObj = Az ad app show --id $apiAppId | ConvertFrom-Json
$scopeId = ($apiObj.api.oauth2PermissionScopes | Where-Object value -eq 'access_as_user').id
if (-not $scopeId) { $scopeId = [guid]::NewGuid().ToString() }
$roles = @(
  @{ v = 'ADMIN';    n = 'Administrador';  d = 'Catalogo, capacidad, usuarios y KPIs de la red' }
  @{ v = 'OPERADOR'; n = 'Jefe de acopio'; d = 'Recibe, clasifica y despacha' }
  @{ v = 'CLIENTE';  n = 'Productor';      d = 'Registra y sigue sus entregas' }
  @{ v = 'AUDITOR';  n = 'Auditor';        d = 'Solo lectura del timeline' }
) | ForEach-Object {
  $prev = $apiObj.appRoles | Where-Object value -eq $_.v
  @{ allowedMemberTypes = @('User'); value = $_.v; displayName = $_.n; description = $_.d; isEnabled = $true
     id = $(if ($prev) { $prev.id } else { [guid]::NewGuid().ToString() }) }
}
Graph PATCH "applications/$($apiObj.id)" @{
  identifierUris = @("api://$apiAppId")
  appRoles = $roles
  api = @{
    requestedAccessTokenVersion = 2   # iss .../v2.0 y aud = clientId (lo que valida el backend)
    oauth2PermissionScopes = @(@{
      id = $scopeId; value = 'access_as_user'; type = 'User'; isEnabled = $true
      adminConsentDisplayName = 'Acceder a AgroTrack como el usuario'
      adminConsentDescription = 'Permite a la app llamar al API de AgroTrack en nombre del usuario'
      userConsentDisplayName = 'Acceder a AgroTrack'
      userConsentDescription = 'Permite a la app llamar al API de AgroTrack en tu nombre'
    })
  }
} | Out-Null
Write-Host '  API: scope access_as_user, 4 roles, tokens v2'
$apiSp = Sp $apiAppId
# Solo entra quien tenga un rol asignado
Graph PATCH "servicePrincipals/$apiSp" @{ appRoleAssignmentRequired = $true } | Out-Null

# ---------- AgroTrack Web (SPA) ----------
$webAppId = App 'AgroTrack Web'
$webObj = Az ad app show --id $webAppId | ConvertFrom-Json
Graph PATCH "applications/$($webObj.id)" @{
  spa = @{ redirectUris = $RedirectUris }
  isFallbackPublicClient = $true
  requiredResourceAccess = @(
    @{ resourceAppId = $apiAppId; resourceAccess = @(@{ id = $scopeId; type = 'Scope' }) }
    # Microsoft Graph: openid, profile, offline_access, User.Read
    @{ resourceAppId = '00000003-0000-0000-c000-000000000000'; resourceAccess = @(
        @{ id = '37f7f235-527c-4136-accd-4a02d197296e'; type = 'Scope' }
        @{ id = '14dad69e-099b-42c9-810b-d002981feec1'; type = 'Scope' }
        @{ id = '7427e0e9-2fba-42fe-b0c0-848c9e6a8182'; type = 'Scope' }
        @{ id = 'e1fe6dd8-ba31-4d61-89e7-88639da4683d'; type = 'Scope' }) }
  )
} | Out-Null
$webSp = Sp $webAppId
Write-Host "  Web: SPA $($RedirectUris -join ', ')"

# La API confia en la Web: sin pantalla de consentimiento para access_as_user
Graph PATCH "applications/$($apiObj.id)" @{
  api = @{ preAuthorizedApplications = @(@{ appId = $webAppId; delegatedPermissionIds = @($scopeId) }) }
} | Out-Null
Write-Host '  API: AgroTrack Web preautorizada'

# ---------- roles para la cuenta conectada ----------
$asignados = (Az rest --method GET --url "https://graph.microsoft.com/v1.0/servicePrincipals/$apiSp/appRoleAssignedTo" | ConvertFrom-Json).value |
  Where-Object principalId -eq $yo | ForEach-Object appRoleId
foreach ($r in $roles) {
  if ($asignados -contains $r.id) { Write-Host "  = rol $($r.value)"; continue }
  Graph POST "servicePrincipals/$apiSp/appRoleAssignedTo" @{ principalId = $yo; resourceId = $apiSp; appRoleId = $r.id } | Out-Null
  Write-Host "  + rol $($r.value) -> $upn" -ForegroundColor Green
}

$ids = [ordered]@{ tenantId = $tenant; apiClientId = $apiAppId; webClientId = $webAppId; usuario = $upn }
$ids | ConvertTo-Json | Set-Content (Join-Path $PSScriptRoot '.azure-ids.json') -Encoding ASCII
Write-Host "`nListo:" -ForegroundColor Green
$ids | Format-Table -AutoSize | Out-String | Write-Host
