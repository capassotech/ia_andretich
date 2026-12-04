---
name: proceso-colgado
description: Diagnosticar y desbloquear un registro en ProcesosEnCurso que quedó en estado 'EnProceso' y está impidiendo que el usuario reintente una operación (generar remito, factura, etc.). Usar cuando el usuario dice "no me deja generar la factura/remito", "sigue girando", o "ya lo intenté y no pasa nada".
---

# Debug y resolución de proceso colgado

Cuando una operación (generar remito, generar factura) falla antes de llegar al `finally`
del código, el registro en `ProcesosEnCurso` queda en `'EnProceso'` para siempre.
Mientras esté así, el sistema rechaza cualquier reintento del usuario para esa venta.

## Verificar si hay un proceso colgado

```sql
SELECT Id, Accion, Estado, UsuarioId, FechaInicio
FROM ProcesosEnCurso
WHERE Id = '<VentaMeliId>'
  AND Estado = 'EnProceso'
```

Si devuelve filas → hay un bloqueo activo para esa venta.

Columnas a revisar:
- `Accion`: qué operación está colgada (`'GenerarFacturaVentaML'`, `'GenerarRemitoVentaML'`, etc.)
- `FechaInicio`: si es de hace horas o días, casi seguro es un proceso zombie.
- `UsuarioId`: quién lo inició (útil para saber si fue un proceso automático o manual).

## Confirmar que la operación realmente no se completó

**Antes de desbloquear**, verificar que el paso correspondiente no se completó de todas formas:

- **Si la acción es `GenerarRemitoVentaML`**: chequear `SELECT * FROM Remitos WHERE VentaId = <VentaId>`. Si existe el remito → el proceso se completó pero no actualizó el estado. Marcar `Completado`, no `Fallido`.
- **Si la acción es `GenerarFacturaVentaML`**: chequear `SELECT * FROM Facturas WHERE VentaId = <VentaId>`. Igual lógica.

## Desbloquear el proceso

Si la operación **no se completó** (lo normal cuando el proceso está colgado):

```sql
UPDATE ProcesosEnCurso
SET Estado = 'Fallido'
WHERE Id = '<VentaMeliId>'
  AND Accion = '<accion>'
  AND Estado = 'EnProceso'
```

Si la operación **sí se completó** (el proceso terminó pero quedó mal el estado):

```sql
UPDATE ProcesosEnCurso
SET Estado = 'Completado'
WHERE Id = '<VentaMeliId>'
  AND Accion = '<accion>'
  AND Estado = 'EnProceso'
```

**Siempre confirmar con el usuario antes de ejecutar el UPDATE** — es una operación de escritura en BD.

## Ver todos los procesos colgados del sistema

Útil para hacer un triage general:

```sql
SELECT Id, Accion, Estado, UsuarioId, FechaInicio
FROM ProcesosEnCurso
WHERE Estado = 'EnProceso'
  AND FechaInicio < DATEADD(hour, -1, GETDATE())
ORDER BY FechaInicio ASC
```

## Causas comunes

- **Excepción no atrapada en bambuk-api**: el `finally` que actualiza `ProcesosEnCurso` no se ejecutó.
- **Timeout de Paljet** (> 60s): la llamada a ServiciosAndretichAPI tiró timeout, el catch no llegó a limpiar.
- **Restart del servidor** mientras procesaba: el proceso en memoria murió sin limpiar.

## Post-desbloqueo

Después de hacer el UPDATE, avisar al usuario que puede reintentar la operación desde
Bambuk. Si vuelve a fallar, usar el skill `facturacion-ml` o revisar
`ServiciosAndretichAPI/Archivos/facturas-ml-log.txt` para ver el error real de Paljet.
