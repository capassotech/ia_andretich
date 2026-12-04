# Facturación ML — Documentación del flujo

## Flujo macro

```
bambuk (React) → bambuk-api (.NET) → ServiciosAndretichAPI (.NET) → Paljet ERP
```

---

## Mapa de archivos relevantes

### bambuk (frontend)
| Archivo | Rol |
|---|---|
| `src/pages/ventas-ml/MercadoLibrePage.tsx` | UI: botón "Generar factura", modal de confirmación, handler `handleConfirmGenerarFactura` |
| `src/api/mercadolibre/generarFacturaPaljet.ts` | Función `fetchGenerarFacturaPaljet` — POST al endpoint de bambuk-api |

### bambuk-api (backend)
| Archivo | Rol |
|---|---|
| `bambu-api/Controllers/V1/MercadoLibreController.cs` | Endpoint `POST ventas/{ventaMeliId}/generar-factura-paljet` |
| `bambu-api/Helpers/MercadoLibreOperacionHttpResults.cs` | Convierte `GenerarFacturaMLResultado` a 200 / 422 |
| `Application/UseCases/V1/MercadoLibreOperation/Commands/GenerarFacturaML/GenerarFacturaMLCommand.cs` | Record MediatR con los parámetros del comando |
| `Application/UseCases/V1/MercadoLibreOperation/Commands/GenerarFacturaML/GenerarFacturaMLCommandHandler.cs` | Handler MediatR — delega a `IGenerarFacturaMLService` |
| `Infrastructure/Services/MercadoLibre/Facturas/GenerarFacturaMLService.cs` | **Lógica central** — validaciones, armado del detalle, llamada a Paljet |
| `Domain/Dtos/MercadoLibre/Facturas/GenerarFacturaMLResultado.cs` | DTO de respuesta al frontend |
| `Domain/Dtos/PaljetErp/PaljetFacturaRequestDto.cs` | DTOs de request a Paljet (request, detalle, impuesto, valor) |
| `Domain/Dtos/PaljetErp/PaljetFacturaResponseDto.cs` | DTO de respuesta de Paljet (`CprId`, `NroCpr`, `Error`) |
| `Domain/Dtos/Productos/ComponenteKitDto.cs` | DTO de componentes de un kit (`ArtIdDet`, `Cant`, `PrecioUnitario`, etc.) |
| `Application/Common/Interfaces/IMercadoLibreVentasService.cs` | Interface para las llamadas a la API de ML |
| `Application/Common/Interfaces/IAndretichService.cs` | Interface para las llamadas a ServiciosAndretichAPI (Paljet) |

---

## 1. Frontend — bambuk

**Dónde:** `src/pages/ventas-ml/MercadoLibrePage.tsx`  
**Función:** `handleConfirmGenerarFactura` → `mercadoLibreService.postGenerarFacturaPaljet` → `src/api/mercadolibre/generarFacturaPaljet.ts`  
**Endpoint llamado:** `POST /api/v1/mercadolibre/ventas/{ventaMeliId}/generar-factura-paljet`

**Parámetros enviados por query string:**
| Param | Valor |
|---|---|
| `idCuenta` | ID de la cuenta ML del vendedor |
| `clienteNombre` | `buyer.firstName + lastName` o `buyer.nickname` si no tiene nombre |

`ventaMeliId` va en la URL (path param), no en query string.

**Post-respuesta en el front:** si el backend devuelve `nroFactura`, el row en la tabla se actualiza a `estadoFactura: 'Con factura'` y se muestra el número.

---

## 2. bambuk-api — Controller

**Archivo:** `MercadoLibreController.cs`  
**Método:** `POST ventas/{ventaMeliId}/generar-factura-paljet`  
**Autenticación:** JWT — extrae `userId` (claim `"userId"`) y `usuarioLogueado` (claim `sub` o `nameidentifier`)

```csharp
// Respuestas HTTP posibles:
200 OK   → factura generada (con o sin advertencias en post-procesamiento)
422      → error de negocio (venta ya tiene factura, sin remito, Paljet rechazó, etc.)
401      → JWT inválido / sin claim userId
```

La conversión de `GenerarFacturaMLResultado` a código HTTP la hace `MercadoLibreOperacionHttpResults.GenerarFacturaPaljet`:
- Si `result.Error != null && result.NroFactura == null` → 422
- Cualquier otro caso → 200 (incluye "Generado con errores posteriores" — la factura existe en Paljet)

---

## 3. bambuk-api — Lógica central (`GenerarFacturaMLService`)

### 3.1 Validaciones previas (en orden)

1. **¿Ya tiene factura?** → consulta `Ventas_MercadoLibre v INNER JOIN Facturas f ON v.Id = f.VentaId WHERE v.VentaMeliId = @id`
2. **¿Tiene remito?** → consulta `Ventas_MercadoLibre v INNER JOIN Remitos r ON v.Id = r.VentaId WHERE v.VentaMeliId = @id`
3. **¿Proceso en curso?** → check + INSERT en tabla `ProcesosEnCurso` dentro de una transacción SQL (evita race conditions si el usuario hace doble click). Acción registrada: `"GenerarFacturaVentaML"`.

### 3.2 Datos que obtiene internamente

**De la BD bambuk-api:**
```sql
SELECT v.Id, v.MontoTotal, v.CompradorNicknameMeli, r.NroRemito, r.Observaciones
FROM Ventas_MercadoLibre v
LEFT JOIN Remitos r ON v.Id = r.VentaId
WHERE v.VentaMeliId = @VentaMeliId
```
- `MontoTotal`: monto total de la venta guardado en la BD local — se usa para calcular base imponible e impuestos (ver sección 3.4).
- `RemitoIdPaljet`: se parsea desde `r.Observaciones` buscando el patrón `"RemitoId Paljet: {numero}"`.

**De la API de ML (via `IMercadoLibreVentasService`):**

| Dato | Método | Fuente en ML |
|---|---|---|
| Items (SKU, cantidad, `UnitPrice`) | `ObtenerVentaAsync` | `GET orders/{id}` → `order_items` |
| Billing info del comprador | `ObtenerBillingInfoAsync` | `GET orders/{id}/billing_info` |
| Costo de envío | `ObtenerEnvioDespachoAsync` | `GET shipments/{shipmentId}` → `shipping_option.cost` |
| Descuento de cupón | `ObtenerDescuentoCuponVentaAsync` | `GET orders/{id}/discounts` → suma `amounts.seller` donde `type == "coupon"` |

**De ServiciosAndretichAPI (via `IAndretichService`):**
- `GetProductoPaljetAsync(sku)` → resuelve `ArtId` y descripción en Paljet para un SKU
- `GetComponentesKitAsync(artId)` → si el artículo es un kit, devuelve sus componentes con `ArtIdDet`, `Cant`, `PrecioUnitario`, etc.

### 3.3 Resolución del detalle (`ResolverDetalleAsync`)

Para cada item de la orden ML:

1. **Busca el producto en la BD local** (`Productos` donde `SkuPropio == sku || SkuMarca == sku`) para obtener `ArtId` y descripción.
2. **Consulta Paljet** (`GetProductoPaljetAsync`) como fallback si no encontró `ArtId` en la BD local.
3. Si no resuelve `ArtId` → **el item se omite** (log de warning).
4. **Detecta si es kit** llamando siempre a `GetComponentesKitAsync(artId)`:
   - Si devuelve componentes → **explota el kit**: genera una línea de detalle por cada componente.
   - Si no devuelve componentes → genera una línea de detalle por el item directamente.

#### Precio para items normales (no kit)
```csharp
var prVta = esFacturaA
    ? Math.Round(item.UnitPrice / 1.21m, 2)   // Factura A: sin IVA
    : item.UnitPrice;                           // Factura B: con IVA incluido (precio ML)
```
`item.UnitPrice` viene directo de la API de ML.

#### Precio para componentes de kit
```csharp
var totalPaljet = componentes.Sum(c => c.PrecioUnitario * (c.Cant > 0 ? c.Cant : 1));

var prVtaComp = totalPaljet > 0
    ? Math.Round(mlUnitPrice * comp.PrecioUnitario / totalPaljet, 2)
    : 0m;
```
El precio de cada componente es una porción proporcional del precio ML del kit, ponderada por el `PrecioUnitario` de Paljet. Si `totalPaljet == 0` (todos los componentes tienen precio cero en Paljet), `prVtaComp` queda en 0 → Paljet rechaza con `"propiedad [9] no lo permite"`.

**Historia del bug de kits:** en algún punto existió una versión donde `prVtaComp = 0m` hardcodeado. El fix fue la distribución proporcional actual.

#### Cantidad para componentes de kit
```csharp
var cantComp = comp.Cant > 0 ? item.Quantity * comp.Cant : item.Quantity;
```
Si el componente tiene `Cant > 0` en Paljet, se multiplica por la cantidad pedida en ML. Si no, se usa la cantidad de ML directamente.

#### Distribución del cupón de descuento
Si hay `cuponDescuento > 0`, se distribuye proporcionalmente entre todas las líneas del detalle según el peso de cada una en el total:
```csharp
var proporcion = (d.PrVta * d.Cant) / totalSinCupon;
var descuentoPorUnidad = Math.Round(cuponDescuento * proporcion / d.Cant, 2);
d.PrVta = Math.Round(d.PrVta - descuentoPorUnidad, 2);
// También actualiza PrVtaOrig, PrFinal, PrFinalOrig, PrMinVta
```

### 3.4 Cálculo de impuestos y monto total

**Importante:** los impuestos se calculan desde `montoTotalML` (el monto guardado en la BD), **no** desde la suma del detalle. Esto fue cambiado en el commit `29aeec6` para desacoplar ambos cálculos.

```csharp
// Factura B (siempre): montoTotalML ya incluye IVA
var baseImponible = Math.Round(montoTotalML / 1.21m, 2);
var montoConIva   = montoTotalML;
var montoImp      = Math.Round(montoConIva - baseImponible, 2);

// ImpId = 1 → IVA 21%
```

El monto final enviado a Paljet:
```csharp
var monto = Math.Round(impuestos.Sum(i => i.BaseImponible + i.MontoImp), 2);
// = Math.Round(montoTotalML, 2)
```

**El costo de envío** (`costoBaseEnvio`) se obtiene de ML pero actualmente **no se incluye** en el request a Paljet — ni en el `Monto` ni en los impuestos. El parámetro se recibe en `ConstruirRequestPaljet` pero no se usa. Es un TODO pendiente.

> **Inconsistencia conocida:** el detalle (líneas con precios reales) puede no sumar exactamente `montoTotalML` — especialmente en kits donde el precio del componente viene de Paljet, no de ML. Paljet acepta esto siempre que cada línea tenga precio > 0.

### 3.5 Tipo de factura y talonarios

**Siempre Factura B.** `esFacturaA = false` hardcodeado — toda la lógica de Factura A existe en el código pero nunca se activa.

| Cuenta (`idCuenta`) | `TalId` (B) | `TalId` (A) | `PtoVta` | `CtaId` |
|---|---|---|---|---|
| 3 — NexAnd | 438 | 437 | 126 | 239 |
| 5 — NexAnd Buenos Aires | 513 | 512 | 138 | 268 |
| default (cualquier otro) | 438 | 437 | 126 | 239 |

### 3.6 Datos fijos enviados a Paljet

| Campo | Valor | Motivo |
|---|---|---|
| `CliId` | `1` | Cliente genérico ML en Paljet |
| `CondVtaId` | `40` | Condición de venta ML |
| `Cuit` | `"20{dni}2"` si billing tiene DNI, sino `"20111111112"` | Construido desde el DNI del billing info de ML; genérico como fallback |
| `IdentificationType` | `"CUIT"` | Siempre CUIT |
| `RazonSocial` | `"CONSUMIDOR FINAL VTA ON LINE"` | Factura B siempre |
| `CprClasifId` | `0` | — |
| `EscalaId` | `0` | — |
| `LocalidadId` | `0` | — |
| `PorcDtoRgo` | `0` | — |
| `Anulado` | `false` | — |
| `DtoRgoCondVta` | `true` | — |
| `ImpId` | `1` | IVA 21% |
| `Valores[0].ValTipoId` | `6` | Tipo de pago ML |
| `Valores[0].NroDepBco` | `45821` | Número de depósito bancario hardcodeado |
| `Valores[0].MonedaId` | `1` | ARS |

### 3.7 Nota y Observación de la factura

```
Nota:       "Venta MercadoLibre #{ventaMeliId} - Generado por: {usuarioLogueado} - Cliente que realizó la venta: {clienteNombre}"
Observacion: "Remito: {nroRemito}"   (vacío si no hay nroRemito)
```

### 3.8 CUIT — lógica comentada (`DerivarCuitDesdeDni`)

Existe el método `DerivarCuitDesdeDni(string dni)` que intenta generar un CUIT a partir de un DNI probando los prefijos `20`, `27`, `23` con algoritmo módulo 11. Está comentado y no se usa — se usa CUIT genérico en su lugar.

---

## 4. ServiciosAndretichAPI

**Endpoint:** `POST /Pedidos/GenerarFacturaML`  
**Auth:** Bearer JWT (token generado por bambuk-api)

Lo que hace:
1. Recibe el payload de bambuk-api sin modificar campos.
2. Serializa a JSON con **snake_case** (ej. `PrVta` → `pr_vta`, `CliId` → `cli_id`).
3. Llama a Paljet:
   ```
   POST {ApiPL_BaseUrl}/cprclientes/facturas
   Authorization: Basic {base64(user:pass)}
   EmpID: {empId}
   Content-Type: application/json
   Timeout: 60s
   ```
4. Registra en disco: `Archivos/facturas-ml-log.txt` con payload completo y respuesta de Paljet.

**Respuesta de Paljet esperada:**
```json
{ "nro_cpr": 12345, "cpr_id": 789 }
```

---

## 5. Post-procesamiento en bambuk-api

Tras recibir respuesta exitosa de Paljet:

1. **Guarda en tabla `Facturas`:**
   - `VentaId`, `NroFactura` (= `NroCpr`), `UsuarioCreacion`, `FechaProcesamiento`
   - `Observaciones`: `"FacturaId Paljet: {CprId}"`

2. **Registra en tabla `Movimientos`:**
   - `Movimiento`: `"Generó factura ML: {nroFactura}"`

3. **Agrega nota en la venta ML** (`AgregarNotaVentaAsync`):
   - Llama a la API de ML para agregar `"F {nroFactura}"` como nota en la venta.
   - No lanza excepción si falla (loguea y sigue).

4. **Marca proceso como finalizado** en `ProcesosEnCurso` → `Estado = "Completado"` o `"Fallido"` (siempre en el `finally`).

**Manejo de errores post-Paljet:** los errores en pasos 1 y 2 no revientan el proceso — se acumulan en `erroresPost` y se devuelven con `EstadoProceso = "Generado con errores posteriores"` y `Advertencia`. La factura ya existe en Paljet en ese caso.

---

## 6. Tablas de BD involucradas

| Tabla | Uso |
|---|---|
| `Ventas_MercadoLibre` | Fuente de `MontoTotal`, `CompradorNicknameMeli`, `Id` interno |
| `Remitos` | Verificación de remito previo + extracción de `NroRemito` y `RemitoIdPaljet` |
| `Facturas` | Verificación de factura existente + guardado del resultado |
| `ProcesosEnCurso` | Bloqueo de concurrencia — acción `"GenerarFacturaVentaML"` |
| `Movimientos` | Auditoría |
| `Productos` | Resolución de `ArtId` y descripción por SKU (fallback a Paljet si no encuentra) |

---

## 7. TODOs conocidos en el código

Marcados con `// TODO` en `PaljetFacturaRequestDto.cs`:
- `CliId`: mapear comprador ML → cliente real en Paljet (hoy siempre `1`)
- `Cuit`: obtener CUIT real del comprador desde billing info de ML
- `Domicilio` / `LocalidadId`: mapear desde dirección de envío ML
- `ImpId`: confirmar que `1` = IVA 21% en la instancia Paljet del cliente

---

## 8. Gotchas y decisiones de diseño

- **El detalle y el monto total son independientes.** Los impuestos se calculan desde `montoTotalML` (BD local), no sumando el detalle. Esto significa que si hay discrepancias de redondeo entre lo que suma el detalle y `montoTotalML`, Paljet lo ve igual porque el campo `Monto` del request se calcula desde los impuestos.

- **Los kits siempre se consultan.** `GetComponentesKitAsync` se llama para **todos** los artículos, no solo los que se sabe que son kits. Si la respuesta es vacía, se trata como item normal.

- **El item del kit no aparece en el detalle.** Cuando un SKU es kit, se generan líneas por sus componentes y el kit padre no va. El precio de cada componente viene de Paljet (`comp.PrecioUnitario`), no de ML.

- **El cupón se aplica al detalle, no al total.** La distribución proporcional puede generar diferencias de centavos por redondeo.

- **El costo de envío** solo entra en `Valores[0].Monto` y en el `Monto` del request. No se incluye en la base imponible del IVA.

- **Factura A está implementada pero desactivada.** `esFacturaA = false` hardcodeado. Toda la lógica de Factura A (precio sin IVA, `TalId` diferente, `RazonSocial` real) existe y es funcional, solo falta activarla cuando el caso lo requiera.

- **CUIT semi-automático.** Si el billing info de ML tiene DNI, se construye `"20{dni}2"` como CUIT tentativo. Si no hay DNI, se usa `"20111111112"` como fallback. La función `DerivarCuitDesdeDni` existe y hace el cálculo correcto con módulo 11, pero NO se usa — el código usa la concatenación directa `"20{dni}2"` que no valida dígito verificador.
