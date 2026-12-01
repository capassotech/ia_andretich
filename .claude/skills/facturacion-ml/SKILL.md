---
name: facturacion-ml
description: Trabajar sobre el módulo de facturación de MercadoLibre en bambuk-api (bugs, features, debugging). Usar cuando el usuario reporte problemas con generación de facturas ML, pregunte cómo funciona el flujo, o pida agregar lógica al módulo.
---

# Facturación ML — skill de trabajo

Antes de cualquier cosa, leer **[docs/facturacion-ml.md](../../docs/facturacion-ml.md)**
completo. Tiene el flujo exacto, mapa de archivos, lógica de precios, kits, impuestos,
campos fijos y gotchas conocidos. No asumir nada sin haberlo leído.

## Archivos clave a tener siempre en mente

```
bambuk-api:
  Infrastructure/Services/MercadoLibre/Facturas/GenerarFacturaMLService.cs  ← lógica central
  Domain/Dtos/PaljetErp/PaljetFacturaRequestDto.cs                          ← contrato con Paljet
  Domain/Dtos/Productos/ComponenteKitDto.cs                                 ← estructura de kits
  bambu-api/Controllers/V1/MercadoLibreController.cs                        ← endpoint HTTP

bambuk:
  src/api/mercadolibre/generarFacturaPaljet.ts                              ← llamada al endpoint
  src/pages/ventas-ml/MercadoLibrePage.tsx                                  ← UI
```

## Debugging de una factura que falló

1. **Leer el log de bambuk-api** — buscar el `VentaMeliId` para ver el flujo completo.
   Los logs más útiles son:
   - `"SKU {Sku} es un kit"` → confirma si el artículo se detectó como kit
   - `"Componente {CodArt}: cant {Cant}, prVta {PrVta}"` → precio calculado por componente
   - `"POST Pedidos/GenerarFacturaML → Status: BadRequest"` → Paljet rechazó, el body tiene el detalle

2. **Verificar estado en BD** (MCP `sqlserver`):
   ```sql
   SELECT v.VentaMeliId, v.MontoTotal, r.NroRemito, f.NroFactura, p.Estado AS ProcesoEstado
   FROM Ventas_MercadoLibre v
   LEFT JOIN Remitos r ON v.Id = r.VentaId
   LEFT JOIN Facturas f ON v.Id = f.VentaId
   LEFT JOIN ProcesosEnCurso p ON v.VentaMeliId = p.Id AND p.Accion = 'GenerarFacturaVentaML'
   WHERE v.VentaMeliId = '{id}'
   ```

3. **Si el proceso quedó colgado** (Estado = 'EnProceso'):
   ```sql
   UPDATE ProcesosEnCurso SET Estado = 'Fallido'
   WHERE Id = '{ventaMeliId}' AND Accion = 'GenerarFacturaVentaML' AND Estado = 'EnProceso'
   ```

4. **Revisar el log de Paljet** en `ServiciosAndretichAPI/Archivos/facturas-ml-log.txt` —
   tiene el payload completo enviado y la respuesta exacta de Paljet.

## Técnica de dry run (para testear sin generar factura real)

En `GenerarFacturaMLService.cs`, después de `ConstruirRequestPaljet(...)`:

```csharp
logger.LogInformation("DRY RUN payload: {Payload}",
    System.Text.Json.JsonSerializer.Serialize(paljetRequest,
        new System.Text.Json.JsonSerializerOptions { WriteIndented = true }));
return new GenerarFacturaMLResultado { VentaMeliId = ventaMeliIdStr, EstadoProceso = "DRY RUN" };
```

Esto loguea el payload completo y corta sin llamar a Paljet ni tocar la BD.
**Recordar revertirlo antes de deployar.**

## Lógica de precios — resumen rápido

**Items normales:** `prVta = item.UnitPrice` (precio ML, con IVA para Factura B)

**Kits:** precio ML distribuido proporcionalmente según peso de cada componente en Paljet:
```
totalPaljet = Σ(comp.PrecioUnitario × comp.Cant)
prVtaComp   = mlUnitPrice × comp.PrecioUnitario / totalPaljet
```

**Impuestos:** calculados desde `montoTotalML` (BD), **no** desde la suma del detalle:
```
baseImponible = montoTotalML / 1.21
montoImp      = montoTotalML - baseImponible
```

**Cupón:** se distribuye proporcionalmente entre líneas del detalle según el peso de cada una.

## Errores conocidos de Paljet y su causa

| Error Paljet | Causa | Fix |
|---|---|---|
| `"tiene precio 0 y la propiedad [9] no lo permite"` | `prVta = 0` en alguna línea de detalle | Ver si es un kit y si `comp.PrecioUnitario` está bien |
| Status 400 genérico | Payload mal formado | Activar dry run, revisar JSON en logs |
| Timeout | Paljet tardó más de 60s | Reintentable, verificar si la factura se creó igual en Paljet antes de reintentar |
