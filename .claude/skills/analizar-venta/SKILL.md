---
name: analizar-venta
description: Dado un ID de venta de MercadoLibre (VentaMeliId) o ID interno (VentaId), reconstruir el ciclo completo de una venta: estado en ML, registro en Bambuk, pedido/remito/factura en Paljet, y procesos bloqueados. Usar cuando el usuario quiera saber "qué pasó con esta venta", o diagnosticar por qué una venta no avanzó en el flujo.
---

# Analizar venta completa

Reconstruye el ciclo de vida completo de una venta de ML: desde su importación en Bambuk
hasta la factura en Paljet, pasando por el remito. Identifica exactamente en qué paso
quedó y si hay algo bloqueando el avance.

## Paso 1 — Identificar el ID

El usuario puede dar:
- **VentaMeliId**: el ID largo de ML (ej. `2000019912994112`) — es string.
- **VentaId**: ID interno de Bambuk en la tabla `Ventas_MercadoLibre`.
- **Nro de pedido / comprador**: buscar con `SELECT * FROM Ventas_MercadoLibre WHERE CompradorNicknameMeli LIKE '%...%'` o por `MontoTotal`.

## Paso 2 — Estado en la tabla principal

```sql
SELECT Id, VentaMeliId, MontoTotal, CompradorNicknameMeli, ShipmentId, IdCuenta, FechaAlta
FROM Ventas_MercadoLibre
WHERE VentaMeliId = '<id>'
-- o: WHERE Id = <id_interno>
```

Verificar:
- ¿Existe la venta? Si no existe, el problema es de importación desde ML.
- `IdCuenta`: 3 (NexAnd) o 5 (NexAnd Buenos Aires) — afecta qué PtoVta y TalId se usa en factura.

## Paso 3 — Remito

```sql
SELECT Id, VentaId, NroRemito, Observaciones, FechaAlta
FROM Remitos
WHERE VentaId = <VentaId>
```

- Si no existe → el flujo nunca llegó a generar remito. Verificar si hay un proceso en curso bloqueado (Paso 5).
- `Observaciones` guarda `"RemitoId Paljet: 12345"` — ese número es el ID del remito en Paljet.

## Paso 4 — Factura

```sql
SELECT Id, VentaId, NroFactura, UsuarioCreacion, Observaciones, FechaProcesamiento
FROM Facturas
WHERE VentaId = <VentaId>
```

- Si no existe y el remito sí existe → el flujo se trabó en la generación de factura.
- `Observaciones` guarda `"FacturaId Paljet: 789"`.

## Paso 5 — Procesos bloqueados

```sql
SELECT Id, Accion, Estado, UsuarioId, FechaInicio
FROM ProcesosEnCurso
WHERE Id = '<VentaMeliId>'
```

- `Estado = 'EnProceso'` colgado → bloquea el reintento. Ver skill `proceso-colgado` para desbloquearlo.
- `Estado = 'Fallido'` → operación falló, ya no bloquea pero el paso no se completó.
- `Estado = 'Completado'` → el paso terminó bien; si falta el registro en Remitos/Facturas, es un bug de persistencia.

## Paso 6 — Auditoría (opcional)

```sql
SELECT Fecha, Movimiento, IdUsuario
FROM Movimientos
WHERE Movimiento LIKE '%<VentaMeliId>%'
ORDER BY Fecha DESC
```

Muestra acciones del usuario sobre esta venta y errores registrados.

## Diagnóstico final

Con los datos de los pasos anteriores, determinar en qué estado está la venta:

| Venta | Remito | Factura | ProcesosEnCurso | Diagnóstico |
|-------|--------|---------|-----------------|-------------|
| ✅ | ❌ | ❌ | EnProceso | Remito bloqueado en proceso colgado |
| ✅ | ✅ | ❌ | EnProceso | Factura bloqueada en proceso colgado |
| ✅ | ✅ | ❌ | Fallido / vacío | Generación de factura falló — revisar logs |
| ✅ | ❌ | ❌ | vacío | Remito nunca se intentó generar |
| ✅ | ✅ | ✅ | — | Ciclo completo ✅ |

## Logs de Paljet

Si la factura falló, el log más útil está en:
`ServiciosAndretichAPI/Archivos/facturas-ml-log.txt` — buscar por VentaMeliId o fecha.
