# Examen Final Transversal (EFT): dónde se cumple cada requisito

Arquitectura: **Angular + MSAL → Azure AD (Entra ID) → AWS API Gateway (JWT
authorizer) → BFF → microservicios Spring Boot → PostgreSQL, RabbitMQ
(2 nodos) y Kafka (3 Zookeeper + 3 brokers) con Kafka UI**, todo en EC2 con
Docker Compose. En este caso de negocio el "pedido" es la **entrega**
(`ms-agrotrack-deliveries`).

## 1. Requisitos por capa

### Identidad (IDaaS)

| Requisito | Dónde |
|---|---|
| Tenant con usuarios, roles y scopes | Tenant de Entra ID; App Roles `ADMIN`, `JEFE_ACOPIO`, `PRODUCTOR`, `AUDITOR`; scope `access_as_user` ([07-azure-app-registration.md](07-azure-app-registration.md)) |
| App registrada (clientId, redirect URIs) y API expuesta | **AgroTrack Web** (SPA, redirect a la Invoke URL y `localhost:4200`) y **AgroTrack API** (`api://<client-id>`) |
| User flow de registro e inicio de sesión | Registro al primer ingreso: `POST /api/users/sincronizar` crea la cuenta pendiente y el admin la aprueba (`PUT /api/users/{id}/estado`) |
| OIDC Authorization Code + PKCE | MSAL Angular (`@azure/msal-browser`) usa Auth Code + PKCE por defecto para SPA |

### Frontend (Angular) — repo `frontend-agrotrack`

MSAL con login/logout, `MsalGuard` + guard de rol, `MsalInterceptor` que pone
el JWT en cada llamada al Gateway, y lectura de `roles`/`scp` desde
`idTokenClaims`. Desplegado en `ec2-apps` (servicio `frontend` de
[`infra/apps/compose.yml`](../infra/apps/compose.yml)) y servido por HTTPS a
través del Gateway ([`gateway-frontend.ps1`](../infra/aws/gateway-frontend.ps1)).

### API Manager (AWS API Gateway; en la demo local, `ms-agrotrack-gateway`)

En local el mismo contrato lo cumple [`ms-agrotrack-gateway`](../ms-agrotrack-gateway): 52 rutas en `application.yml`, authorizer JWT en `SeguridadConfig` (firma por JWKS de Azure, issuer, audience, exp y scope `access_as_user`), CORS solo para `localhost:4200` y la cabecera `X-Origen-Gateway`.


| Requisito | Dónde |
|---|---|
| Una ruta por endpoint | [`infra/aws/gateway-rutas.ps1`](../infra/aws/gateway-rutas.ps1): 52 rutas `METODO /api/...` explícitas; borra el comodín `ANY /api/{proxy+}` |
| Authorizer JWT (issuer + audience) | [`gateway.ps1`](../infra/aws/gateway.ps1): `azure-ad`, issuer `https://login.microsoftonline.com/<tenant>/v2.0`, audiencias `api://<client-id>` y `<client-id>`, scope `access_as_user` |
| CORS mínimo | Solo la Invoke URL, la IP de apps y `localhost:4200`; métodos que usa el backend; cabeceras `Authorization, Content-Type, Accept` |
| 200 / 401 / 403 coherentes | Sin token o vencido → 401 (Gateway); sin scope → 403 (Gateway); rol insuficiente → 403 (BFF). Demostración: [`probar-jwt.ps1`](../infra/aws/probar-jwt.ps1) |

### Microservicios (Spring Boot)

- 9 servicios: `bff`, `deliveries`, `catalog`, `notify`, `audit`, `report`,
  `users`, `mq-admin`, `kafka-admin`.
- El BFF vuelve a validar el JWT (firma con JWKS de Azure, `exp`, `iss`, `aud`
  y rol) y además cada microservicio valida token y rol por endpoint.
- PostgreSQL con entidades JPA, repositorios, Flyway y `application.yml` por
  servicio. `.gitignore` en cada servicio (`target/`, `.env`, IDE).

### RabbitMQ (cola de trabajo) — detalle en [11-pauta-ep3-ep4.md](11-pauta-ep3-ep4.md)

- Nombres en `application.yml`; beans `Queue`, `Exchange` y `Binding` en
  clases `@Configuration` separadas.
- `notify` consume con `@RabbitListener`, ACK manual (`basicAck`/`basicNack`),
  3 reintentos y luego **DLQ** con log `[dlq]`.
- 3 colas (`q.cmd.email`, `q.cmd.receipt`, `q.cmd.voucher`) cada una con DLQ;
  exchanges **direct** y **topic**; clúster de **2 nodos**
  ([`infra/mq/compose.yml`](../infra/mq/compose.yml)).
- `mq-admin`: API REST para crear/eliminar colas, exchanges y bindings con DTO
  validados (`@Valid`).

### Kafka (stream) — detalle en [12-pauta-ep5.md](12-pauta-ep5.md)

| Requisito | Dónde |
|---|---|
| 3 ZK + 3 brokers + Kafka UI | [`infra/kafka/compose.yml`](../infra/kafka/compose.yml) |
| 2 tópicos, 3 particiones, 3 réplicas, retención y cleanup | `deliveries.events` (delete, 7 d) y `audit.timeline` (compact,delete, 30 d); `min.insync.replicas=2` |
| Productores con DTO y serializers | `Envelope` / `ResumenTimeline` con `StringSerializer` (clave) + `JsonSerializer` |
| Consumidores con `@KafkaListener` y errores | Validación, logs, `DefaultErrorHandler` (3 intentos) y `<tópico>.DLT` |
| **Dos grupos leyendo el mismo tópico** | `audit-consumer` (auditoría) y `report-consumer` (analítica) leen **`deliveries.events`** completo cada uno |
| **Clave de mensaje** | El código de la entrega (`env.subject()`) en `PublicadorMensajeria` |
| Administrador | `kafka-admin`: crear, modificar config, aumentar particiones, listar, eliminar tópicos; listar/inspeccionar consumer groups y mover offsets |

**Efecto de la clave:** la partición es `hash(clave) % 3`. Todos los eventos de
la misma entrega caen en la misma partición y Kafka garantiza orden dentro de
una partición, así que `CREADA → RECIBIDA → DESPACHADA` se leen en orden. Entre
entregas distintas no hay orden global, y eso permite paralelizar (un hilo por
partición). Si se aumentan las particiones, las claves se redistribuyen.

### Despliegue

3 EC2 (`ec2-apps`, `ec2-mq`, `ec2-kafka`) con security groups por rol e IP
elástica en apps ([`crear.ps1`](../infra/aws/crear.ps1)). **Toda la solución
corre en Docker Compose**: apps (Postgres, 9 microservicios y frontend),
RabbitMQ y Kafka, cada stack en su instancia ([infra/README.md](../infra/README.md)).

**Demo local (AWS cerrado):** [`infra/demo/levantar.ps1`](../infra/demo/levantar.ps1)
combina esos mismos tres compose más [`infra/demo/compose.yml`](../infra/demo/compose.yml)
(gateway, frontend en :4200 y límites de memoria) en un solo proyecto de
Docker Compose: Postgres, RabbitMQ x2, Zookeeper x3, Kafka x3, Kafka UI,
9 microservicios, gateway y frontend.

## 2. Guion del flujo (demo LOCAL)

> El módulo de AWS cerró antes del examen: la demo se expone en local. Se
> levanta **la misma solución con los mismos compose de EC2** combinados en un
> solo proyecto (`infra/demo`), y el API Gateway de AWS se reemplaza por
> `ms-agrotrack-gateway` (Spring Cloud Gateway) con el mismo contrato: una ruta
> por endpoint, authorizer JWT (firma, issuer, audience, exp y scope), CORS
> acotado y la cabecera `X-Origen-Gateway` hacia el BFF. Azure AD sigue siendo real.

```powershell
cd infra\demo; .\levantar.ps1
```

| Qué | Dónde |
|---|---|
| Frontend (MSAL) | http://localhost:4200 |
| API Manager (gateway) | http://localhost:8000 |
| RabbitMQ Management | http://localhost:15672 (nodo 1) y :15673 (nodo 2) — usuario `agrotrack` |
| Kafka UI | http://localhost:8080 |
| Contenedores | `docker ps` (unos 22) |

**Identidad (tenant MiTest777):** AgroTrack API `0854db31-…` (roles, scope
`access_as_user`, tokens v2, asignación requerida) y AgroTrack Web `50194be6-…`
(SPA, `localhost:4200`, preautorizada). Usuarios: `li.peralta@duocuc.cl` (4 roles),
`jefe.acopio@MiTest777.onmicrosoft.com` (OPERADOR), `productor@…` (CLIENTE) y
`auditor@…` (AUDITOR). Un usuario nuevo entra como *pendiente* hasta que el
ADMIN lo aprueba en **Usuarios** (registro al primer ingreso).

**Scripts de respaldo** (token copiado de DevTools, sin "Bearer"):

| Script | Qué demuestra |
|---|---|
| `.\ensayo.ps1 -Token …` | Los 5 pasos: token → pedido en Postgres → RabbitMQ y DLQ → Kafka con clave, partición, offset y lag de los dos grupos |
| `.\probar-gateway.ps1 -Token …` | 401 sin token o alterado, 200 válido, 404 ruta no declarada |
| `.\probar-admin.ps1 -Token …` | IE9 y IE12: 14 casos de `mq-admin` y 15 de `kafka-admin` |

1. **Login**: abrir http://localhost:4200 en incógnito → Microsoft → volver con
   sesión. En DevTools → Network mostrar el `Authorization: Bearer` hacia
   `localhost:8000` y pegar el claims en **Mi sesión** (`localhost:4200/sesion`) o jwt.io.
2. **Validación**: `.\probar-gateway.ps1` → 401 sin token, 401 token
   alterado, 404 ruta no declarada, 200 con token válido. El BFF vuelve a
   validar: `curl http://localhost:8081` ya no está expuesto, solo se entra por el gateway.
3. **Persistencia**: crear una entrega desde el frontend. Luego:
   `docker exec -it at-postgres psql -U agro_deliveries -d agro_deliveries -c "select codigo, estado from entrega order by id desc limit 3;"`.
4. **RabbitMQ**: Management UI → *Overview* muestra los 2 nodos; *Queues*: el
   mensaje pasa por `q.cmd.receipt`/`q.cmd.email` y se consume. Fallo: en
   `q.cmd.email` → *Publish message* con cuerpo `{roto` → aparece en
   `q.cmd.email.dlq`, y `docker logs at-notify | Select-String dlq`.
5. **Kafka**: Kafka UI → *Brokers* (3) → *Topics → deliveries.events →
   Messages*: clave = código de la entrega, partición y offset. *Consumers*:
   `audit-consumer` y `report-consumer` con su lag. Para mostrar lag:
   `docker stop at-report`, crear otra entrega (lag 1), `docker start at-report` (lag 0).
   Tolerancia a fallos: `docker stop at-kafka-2` y el flujo sigue (min.insync=2).

## 3. Conceptos para explicar

- **JWT**: header.payload.firma (Base64URL). Claims: `iss` (quién lo emitió:
  Azure), `aud` (para quién: nuestra API), `exp`/`nbf` (vigencia), `roles`,
  `scp`, `oid`. La firma RS256 se verifica con la clave pública del JWKS; si se
  altera un byte, la firma no calza → 401.
- **Cola vs stream**: en la cola (RabbitMQ) cada mensaje es trabajo que
  consume **un** consumidor y desaparece al hacer ACK. En el stream (Kafka) el
  evento queda en un log retenido; cada consumer group lleva su propio offset
  y todos leen todo, incluso pueden releer.
- **DLQ**: destino de los mensajes que no se pudieron procesar (inválidos o
  reintentos agotados). Evita perderlos y evita que bloqueen la cola; se
  revisan, corrigen y reprocesan.
- **3 Zookeeper**: guardan los metadatos del clúster y eligen el controller;
  con quórum 2 de 3 tolera la caída de 1 nodo. **3 brokers** con réplica 3 y
  `min.insync.replicas=2`: si cae un broker otro asume como líder de sus
  particiones y se sigue escribiendo con `acks=all`.
- **Partición** (unidad de paralelismo y orden), **réplica** (copia en otro
  broker), **clave** (decide la partición), **retención** (cuánto tiempo se
  guarda; `compact` deja el último valor por clave), **consumer group**
  (consumidores que se reparten las particiones), **offset** (posición leída),
  **lag** (último offset del tópico − offset confirmado del grupo).
- **Administración**: `mq-admin` (`/api/mq/...`) y `kafka-admin`
  (`/api/kafka/...`) por API REST protegida con rol ADMIN, más las consolas
  RabbitMQ Management y Kafka UI. Los recursos del sistema están protegidos (403).
