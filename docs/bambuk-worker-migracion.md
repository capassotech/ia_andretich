# bambuk-worker — plan de migración de procesos background

_Diciembre 2026_

---

## Contexto y motivación

bambuk-api acumula cada vez más procesos background (generación de remitos, facturas, sincronizaciones con ML, etc.). El problema es estructural: estos procesos son long-running y bloquean workers del web server ASP.NET Core, lo que bajo carga genera:

- Saturación del thread pool
- Timeouts en requests normales mientras un proceso de Paljet tarda 30-60s
- Un crash en un background job puede tirar el proceso entero (la API)
- Difícil escalar los procesos background sin escalar toda la API

La solución es extraer todos los procesos background a un proceso separado: **bambuk-worker**, un .NET Worker Service dedicado que corre de forma autónoma.

---

## Arquitectura propuesta

```
┌─────────────────────────────────────────────────────────────────┐
│                        SQL Server                               │
│                                                                 │
│   Jobs (tabla nueva)   Remitos   Facturas   ProcesosEnCurso    │
└────────────┬────────────────────────────────────┬──────────────┘
             │ escribe job                        │ lee resultado
             │                                    │
┌────────────▼──────────┐             ┌───────────▼──────────────┐
│      bambuk-api        │             │      bambuk-worker        │
│   (ASP.NET Core API)   │             │   (.NET Worker Service)   │
│                        │             │                           │
│  POST /remito          │             │  RemitosWorker.cs         │
│  POST /factura    ─────┼── escribe ──▶  FacturasWorker.cs       │
│                        │   job en DB │                           │
│  202 Accepted ◄────────┤             │  loop: polling Jobs table │
│                        │             │                           │
│  SignalR Hub      ◄────┼─── POST ────┤  → escribe Remito/Factura │
│  notifica al front     │  job done   │  → notifica bambuk-api    │
└──────────┬─────────────┘             └────────────┬─────────────┘
           │                                        │
           │  operaciones sincrónicas               │  procesos long-running
           │  (consultas, lecturas, etc.)           │  (remitos, facturas, etc.)
           │                                        │
           └──────────────┐  ┌─────────────────────┘
                          ▼  ▼
             ┌───────────────────────────┐
             │    ServiciosAndretichAPI   │
             │       → Paljet ERP        │
             └───────────────────────────┘

┌────────────────────────┐
│        bambuk          │
│   (React frontend)     │
│  NotificacionesPanel   │
└────────────────────────┘
```

> **Regla general**: bambuk-api sigue llamando a ServiciosAndretichAPI para todo lo que necesita respuesta inmediata (consultar un artículo, verificar stock, etc.). El worker lo llama solo para los procesos que antes bloqueaban bambuk-api (generar remito, generar factura). Ambos conviven con acceso independiente.

### Estructura interna del worker

```
bambuk-worker/
  Workers/
    RemitosWorker.cs        → BackgroundService, polling jobs de tipo "GenerarRemito"
    FacturasWorker.cs       → BackgroundService, polling jobs de tipo "GenerarFactura"
  Handlers/
    GenerarRemitoHandler.cs → lógica de negocio (hoy vive en bambuk-api)
    GenerarFacturaHandler.cs
  Services/
    JobClaimService.cs      → claim atómico en BD
    BambukApiNotifier.cs    → POST a bambuk-api cuando termina un job
  Program.cs                → registra todos los workers + DI
  appsettings.json          → connection string SQL Server, URL bambuk-api interna
```

Cada `BackgroundService` corre en su propio loop independiente dentro del mismo proceso. Si un worker falla, los demás siguen funcionando.

---

## Tabla Jobs (SQL Server)

Reemplaza/extiende la tabla `ProcesosEnCurso` existente. Se recomienda una tabla nueva más completa:

```sql
CREATE TABLE Jobs (
    Id              UNIQUEIDENTIFIER    NOT NULL DEFAULT NEWID() PRIMARY KEY,
    Tipo            NVARCHAR(100)       NOT NULL,   -- 'GenerarRemito', 'GenerarFactura', etc.
    Payload         NVARCHAR(MAX)       NOT NULL,   -- JSON con los datos necesarios
    Estado          NVARCHAR(50)        NOT NULL DEFAULT 'Pendiente',
                                                    -- Pendiente | EnProceso | Completado | Fallido
    WorkerId        NVARCHAR(100)       NULL,       -- qué instancia del worker lo tomó
    Intentos        INT                 NOT NULL DEFAULT 0,
    MaxIntentos     INT                 NOT NULL DEFAULT 3,
    FechaCreacion   DATETIME2           NOT NULL DEFAULT GETUTCDATE(),
    FechaInicio     DATETIME2           NULL,
    FechaFin        DATETIME2           NULL,
    Error           NVARCHAR(MAX)       NULL,       -- mensaje de error si Estado = 'Fallido'
    UsuarioId       INT                 NULL,       -- quién disparó el job (para auditoría)
    VentaMeliId     NVARCHAR(100)       NULL        -- índice rápido para buscar por venta
);

CREATE INDEX IX_Jobs_Estado_Tipo ON Jobs (Estado, Tipo) INCLUDE (FechaCreacion);
CREATE INDEX IX_Jobs_VentaMeliId ON Jobs (VentaMeliId);
```

**Estados del ciclo de vida:**
```
Pendiente → EnProceso → Completado
                      → Fallido (si Intentos < MaxIntentos → vuelve a Pendiente)
```

---

## Flujo de comunicación

### 1. bambuk-api dispara un job

Cuando el usuario hace POST /remito, bambuk-api ya no llama a ServiciosAndretichAPI directamente — solo escribe un job y responde 202:

```csharp
// En GenerarRemitoCommandHandler.cs (bambuk-api)
var job = new Job
{
    Tipo = "GenerarRemito",
    Payload = JsonSerializer.Serialize(new { VentaMeliId = command.VentaMeliId, UsuarioId = command.UsuarioId }),
    VentaMeliId = command.VentaMeliId,
    UsuarioId = command.UsuarioId
};
context.Jobs.Add(job);
await context.SaveChangesAsync();
return new GenerarRemitoResponse { JobId = job.Id, Estado = "Pendiente" };
// Controller responde 202 Accepted con el JobId
```

### 2. El worker hace claim atómico

El claim debe ser una sola operación SQL para evitar que dos instancias del worker tomen el mismo job:

```sql
UPDATE TOP(1) Jobs
SET
    Estado    = 'EnProceso',
    WorkerId  = @workerId,
    FechaInicio = GETUTCDATE(),
    Intentos  = Intentos + 1
OUTPUT INSERTED.*
WHERE
    Tipo   = @tipo
    AND Estado = 'Pendiente'
    AND Intentos < MaxIntentos
```

En C# con EF Core esto se ejecuta como raw SQL dentro de una transacción serializable.

### 3. El worker ejecuta el handler

```csharp
// RemitosWorker.cs
protected override async Task ExecuteAsync(CancellationToken stoppingToken)
{
    while (!stoppingToken.IsCancellationRequested)
    {
        var job = await _jobClaimService.ClaimAsync("GenerarRemito", stoppingToken);

        if (job is null)
        {
            await Task.Delay(TimeSpan.FromSeconds(5), stoppingToken);
            continue;
        }

        try
        {
            await _handler.EjecutarAsync(job, stoppingToken);
            await _jobClaimService.CompletarAsync(job.Id);
            await _notifier.NotificarJobCompletadoAsync(job);
        }
        catch (Exception ex)
        {
            await _jobClaimService.FallarAsync(job.Id, ex.Message);
        }
    }
}
```

### 4. El worker notifica a bambuk-api

Cuando un job termina, el worker hace un POST simple al endpoint interno de bambuk-api:

```
POST http://bambuk-api-internal/internal/job-completado
{
  "jobId": "...",
  "tipo": "GenerarRemito",
  "ventaMeliId": "2000019912994112",
  "resultado": { "remitoId": 12345, "nroRemito": "R-00456" }
}
```

bambuk-api recibe esto, actualiza lo que necesite (si aplica), y pushea via SignalR al front.

**Este endpoint `/internal/job-completado` debe requerir autenticación** — una API Key compartida entre los dos servicios, o JWT con un claim especial, para que no sea accesible desde fuera.

---

## Notificaciones SignalR

El hub de SignalR vive en bambuk-api (`Infrastructure/Hubs/NotificacionHub.cs`), no en el worker. El flujo es:

```
worker
  → POST /internal/job-completado a bambuk-api

bambuk-api (JobCompletadoController)
  → recibe el resultado
  → actualiza estado en BD si hace falta
  → hubContext.Clients.User(usuarioId).SendAsync("JobCompletado", resultado)

bambuk (front)
  → NotificacionesProvider.tsx ya tiene la conexión SignalR
  → recibe el evento y actualiza la UI
```

No hace falta tocar el front — el evento viaja por el canal SignalR existente. Solo hay que agregar el handler del evento `"JobCompletado"` en `NotificacionesProvider.tsx`.

---

## Opciones de hosting

| Opción | Cuándo usar | Cómo |
|---|---|---|
| **Windows Service** | bambuk-api está en Windows Server / VPS | `sc create bambuk-worker binPath= "C:\...\bambuk-worker.exe"` — se integra con el Service Manager, restart automático |
| **Azure WebJob** | bambuk-api está en Azure App Service | Se sube como WebJob "continuo" desde el portal, sin infra extra |
| **Docker / Render / Railway** | Infra cloud-agnostic | `Dockerfile` + deploy como "Background Worker" (sin HTTP port expuesto) |

**Recomendación**: si hoy bambuk-api corre en Windows Server, el Worker Service como Windows Service es la opción de menor fricción — mismo servidor, mismo SQL Server, costo operativo cero adicional.

Para cualquier opción, el worker necesita:
- Connection string a SQL Server (mismo que bambuk-api o read/write específico)
- URL interna de bambuk-api (para el callback de job completado)
- API Key compartida con bambuk-api

---

## Plan de migración

### Fase 0 — preparación (sin romper nada)

1. Crear la tabla `Jobs` en la BD (script SQL, no migración EF — seguir el patrón de `scripts/`).
2. Crear el repo `bambuk-worker` como .NET Worker Service vacío.
3. Configurar DI: connection string, HttpClient hacia bambuk-api, ServiciosAndretichAPI.
4. Implementar `JobClaimService` (claim atómico, completar, fallar).

### Fase 1 — migrar GenerarRemito

1. Copiar la lógica de `GenerarRemitoCommandHandler` de bambuk-api al `GenerarRemitoHandler` del worker.
2. Implementar `RemitosWorker` (loop de polling + claim).
3. En bambuk-api, cambiar el handler para que solo escriba en `Jobs` y devuelva 202.
4. Agregar endpoint `/internal/job-completado` en bambuk-api.
5. Agregar handler `"JobCompletado"` en `NotificacionesProvider.tsx` del front.
6. **Deploy en paralelo**: el worker corre junto a bambuk-api, bambuk-api deja de procesar remitos sincrónicamente.
7. Monitorear por 1-2 semanas antes de seguir.

### Fase 2 — migrar GenerarFactura

Mismo proceso que Fase 1 pero para facturas.

### Fase 3 — limpiar bambuk-api

Eliminar el código de procesamiento background que ya no se usa en bambuk-api.

---

## Consideraciones finales

- **Retry automático**: la tabla `Jobs` tiene `Intentos` / `MaxIntentos`. Si Paljet está caído, el job reintenta hasta 3 veces antes de quedar en `Fallido`. Hoy ese comportamiento no existe.
- **Visibilidad**: se puede agregar una página en bambuk que muestre el estado de los jobs (`Pendiente`, `EnProceso`, `Completado`, `Fallido`) para que el equipo pueda ver qué está pasando sin consultar la BD directamente.
- **`ProcesosEnCurso`**: esta tabla puede coexistir o migrarse gradualmente. En Fase 1 y 2, escribir en ambas tablas para mantener la lógica de desbloqueo manual que ya existe.
- **No hay tests en bambuk-api hoy**: el worker es una oportunidad para arrancar con tests de integración desde cero, dado que es un proyecto nuevo.
