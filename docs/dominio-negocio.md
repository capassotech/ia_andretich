# Dominio de negocio — Andretich

Contexto general del cliente para poder responder preguntas y tomar decisiones sin tener
que preguntar lo obvio en cada conversación.

---

## Quién es Andretich

Empresa argentina que vende **repuestos de autos** (amortiguadores, filtros, kits de
servicio, etc.). Vende principalmente a través de **MercadoLibre**, con dos cuentas
vendedoras activas. Su ERP es **Paljet**, donde viven los artículos, precios, remitos y
facturas. El sistema de gestión interna es **Bambuk** (desarrollado por Capasso Tech),
que actúa como capa intermedia entre ML y Paljet.

---

## Sistemas involucrados

| Sistema | Qué es | Cómo se accede |
|---|---|---|
| **Bambuk** | Sistema de gestión interna (frontend React + backend .NET) | Repos `bambuk` y `bambuk-api` |
| **Flok** | Catálogo/ecommerce propio de Andretich | Repos `flok-front` y `flok-back` (en monorepo `CatalogoYApi`) |
| **Paljet ERP** | ERP del cliente. Gestiona artículos, precios, comprobantes (pedidos, remitos, facturas) | Via `ServiciosAndretichAPI` → REST con Basic Auth |
| **MercadoLibre** | Marketplace donde se venden los repuestos | Via API de ML con OAuth por cuenta |
| **ServiciosAndretichAPI** | API .NET intermediaria entre bambuk-api y Paljet. Serializa a snake_case y llama a Paljet | Dentro del monorepo `CatalogoYApi/ServiciosAndretichAPI/` |
| **SQL Server** | BD principal del cliente | MCP `sqlserver` (DB principal) y `sqlserver-carrito` (DB_CARRITO) |

---

## Cuentas de MercadoLibre

| `idCuenta` | Nombre | `TalId` Fact.B | `PtoVta` | `CtaId` |
|---|---|---|---|---|
| 3 | NexAnd | 438 | 126 | 239 |
| 5 | NexAnd Buenos Aires | 513 | 138 | 268 |

Cada cuenta tiene su propio token OAuth guardado en la BD. Cuando algo falla en un flujo
ML, lo primero es verificar con qué `idCuenta` se hizo la operación.

---

## Flujos principales de negocio

### Venta en MercadoLibre
```
Compra en ML → Bambuk la importa → Usuario gestiona en Bambuk:
  1. Procesar pedido   → crea pedido en Paljet
  2. Generar remito    → crea remito en Paljet
  3. Generar factura   → crea factura en Paljet (ver docs/facturacion-ml.md)
```
Cada paso requiere el anterior. La factura requiere remito previo obligatoriamente.

### Artículos y precios
- Los artículos viven en Paljet con un `ArtId` propio.
- Bambuk tiene su propia tabla `Productos` donde guarda `SkuPropio` y `SkuMarca` para
  mapear al `ArtId` de Paljet.
- Los **kits** son artículos compuestos: Paljet los conoce y devuelve sus componentes
  via `GET Pedidos/ComponentesKit?artId={id}`. El precio del kit en ML se distribuye
  proporcionalmente entre sus componentes según el `PrecioUnitario` de cada uno en Paljet
  (ver docs/facturacion-ml.md, sección kits).

---

## Tablas de BD principales (SQL Server)

### Base de datos principal

| Tabla | Qué guarda | Columnas clave |
|---|---|---|
| `Ventas_MercadoLibre` | Una fila por venta importada de ML | `Id`, `VentaMeliId` (ID de ML), `MontoTotal`, `CompradorNicknameMeli`, `ShipmentId`, `IdCuenta` |
| `Productos` | Catálogo interno de Bambuk | `Id`, `SkuPropio`, `SkuMarca`, `IdErp` (ArtId en Paljet), `Nombre`, `CalcDesc` |
| `Remitos` | Remitos generados en Paljet para ventas ML | `Id`, `VentaId` (FK a Ventas_MercadoLibre), `NroRemito`, `Observaciones` (guarda `"RemitoId Paljet: {id}"`) |
| `Facturas` | Facturas generadas en Paljet para ventas ML | `Id`, `VentaId` (FK), `NroFactura`, `UsuarioCreacion`, `Observaciones` (guarda `"FacturaId Paljet: {id}"`), `FechaProcesamiento` |
| `ProcesosEnCurso` | Bloqueo de concurrencia para operaciones largas | `Id` (VentaMeliId), `Accion` (`"GenerarFacturaVentaML"`, etc.), `Estado` (`"EnProceso"`, `"Completado"`, `"Fallido"`), `UsuarioId`, `FechaInicio` |
| `Movimientos` | Auditoría de acciones de usuarios | `Id`, `Fecha`, `Movimiento` (texto libre), `IdUsuario` |
| `Usuarios` | Usuarios del sistema Bambuk | `Id`, claim `userId` en JWT |
| `CuentasMercadoLibre` | Cuentas ML configuradas | `Id` (`idCuenta`), tokens OAuth, datos de la cuenta |

### Columnas frecuentes a recordar

- `Ventas_MercadoLibre.VentaMeliId`: el ID que usa ML (ej. `2000019912994112`), tipo string.
- `Remitos.Observaciones`: texto libre donde se guarda `"RemitoId Paljet: 12345"` — se parsea con regex.
- `Facturas.Observaciones`: igual, guarda `"FacturaId Paljet: 789"`.
- `ProcesosEnCurso`: si una operación queda en `EnProceso` colgada, bloquea el reintento. Se puede desbloquear actualizando el `Estado` a `Fallido`.

---

## Paljet ERP — lo que necesitás saber

### Autenticación
- HTTP Basic (`Authorization: Basic base64(user:pass)`) + header `EmpID: {empId}`
- Las credenciales viven en `appsettings` de `ServiciosAndretichAPI` (texto plano, no secretos gestionados)

### Endpoints conocidos

| Endpoint | Método | Qué hace |
|---|---|---|
| `cprclientes/facturas` | POST | Genera una factura (comprobante cliente) |
| `Pedidos/GenerarFacturaML` | POST | Endpoint de ServiciosAndretichAPI que envuelve el anterior |
| `Pedidos/ComponentesKit?artId={id}` | GET | Devuelve los componentes de un kit |
| Producto por SKU | GET | Resuelve `ArtId`, descripción y precio de un artículo |

### Comportamiento conocido
- Paljet valida que cada línea de detalle tenga `prVta > 0` (propiedad `[9]`). Si manda `0`, rechaza con 400.
- Responde `{ "nro_cpr": int, "cpr_id": int }` en éxito.
- Timeout configurado en 60s — las facturas pueden tardar.
- Log de cada llamada en `Archivos/facturas-ml-log.txt` dentro de ServiciosAndretichAPI (útil para debuggear sin logs de bambuk-api).

### Campos fijos en facturas ML (nunca cambian)
```
CliId       = 1          // cliente genérico ML
CondVtaId   = 40         // condición de venta ML
Cuit        = "20111111112"  // genérico, lógica real comentada en código
RazonSocial = "CONSUMIDOR FINAL VTA ON LINE"
ValTipoId   = 6          // tipo de pago ML
NroDepBco   = 45821      // hardcodeado
MonedaId    = 1          // ARS
esFacturaA  = false      // siempre Factura B
```

---

## Gotchas de negocio frecuentes

- **Precio de kits en ML ≠ suma de precios de componentes en Paljet.** ML aplica un descuento
  al kit. El precio de cada componente en la factura se calcula proporcionalmente:
  `prVtaComp = mlUnitPrice × (comp.PrecioUnitario / Σ(comp.PrecioUnitario × comp.Cant))`.
- **Una venta puede quedar bloqueada en `ProcesosEnCurso`** si el proceso falló antes de
  llegar al `finally`. Para desbloquearla: `UPDATE ProcesosEnCurso SET Estado = 'Fallido' WHERE Id = '{ventaMeliId}' AND Accion = 'GenerarFacturaVentaML'`.
- **El remito es obligatorio antes de la factura.** Si un usuario pide generar factura y
  el sistema dice "sin remito", verificar en la tabla `Remitos` si existe y si el `VentaId`
  está bien asociado.
- **Las credenciales de Paljet están en texto plano** en `appsettings.json` de
  `ServiciosAndretichAPI` — tenerlo presente, no compartir ese contenido.
