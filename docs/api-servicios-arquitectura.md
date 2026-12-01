# api-servicios — arquitectura y guía de desarrollo (ServiciosAndretichAPI)

`api-servicios` vive en la subcarpeta `ServiciosAndretichAPI/` dentro del monorepo
`CatalogoYApi` (`SERVICIOS_ANDRETICH`/`CATALOGOYAPI` en `repos.config`). El otro
habitante del mismo monorepo es `flok-back` (`CatalogoWeb.Host/`) — ver
[flok-arquitectura.md](flok-arquitectura.md). Antes de buscar o editar código, resolver
la ruta vía `.claude/repos.config` — ver [../CLAUDE.md](../CLAUDE.md).

**Stack**: ASP.NET Core Web API **.NET 6** (minimal hosting, `Program.cs` sin
`Startup.cs`), **sin ORM** (ADO.NET puro contra SQL Server y Firebird), JWT Bearer +
BCrypt, Serilog, Swagger en `/swagger`.

---

## Qué expone

Es el **backend-for-multiple-frontends / façade** del ERP legado (Firebird "DBSIF" +
SQL Server) para todo el ecosistema Andretich: catálogo/productos/stock/precios,
ventas/pedidos/órdenes de compra, clientes/vendedores/usuarios, integraciones externas
(Nexand, Fulland, WhatsApp Business API para un bot), y **autenticación centralizada**
(JWT + refresh tokens) que el resto de las apps del cliente consume.

**Consumidores directos**:
- `flok-back` — via `BambukHttpClient` (ver [flok-arquitectura.md](flok-arquitectura.md))
- `bambuk-api` — para datos de catálogo/stock/precios (ver [bambuk-arquitectura.md](bambuk-arquitectura.md))

---

## Arquitectura: façade moderna sobre lógica legacy — dos calidades de código conviviendo

No es Clean Architecture ni CQRS. Los controllers (`ServiciosAndretichAPI/Controllers/`)
son delgados y delegan en los mismos proyectos legacy que usa flok-back
(`MigracionInformacion.Services`, `ProyectoWeb.Services`), que acceden a datos con
Handlers `internal static` y SQL/Firebird embebido a mano (Transaction Script, no
Repository).

**Excepción — el módulo `Auth/` es el único bien diseñado**: interfaces (`ITokenService`,
`IInvitacionService`), DI real (`AddScoped` en `Program.cs`), DTOs propios en
`Auth/DTOs/`, logging estructurado. **Para código nuevo en este proyecto, seguir el
patrón de `Auth/` (interfaz + implementación + DI + DTO), no el patrón `new
XxxServices()` del resto de los controllers** — es la única zona del código que
representa la dirección a la que el equipo parece estar migrando.

```
ServiciosAndretichAPI/
├── Controllers/              → controllers delgados, instancian servicios a mano
├── Auth/                     → único módulo moderno (interfaces, DI, DTOs propios)
│   ├── Controllers/
│   ├── Services/
│   └── DTOs/
└── Program.cs                → minimal hosting, registra Auth con AddScoped

MigracionInformacion.Services/   → handlers legacy con SQL/Firebird embebido a mano
ProyectoWeb.Services/            → servicios compartidos con flok-back
ProyectoWeb.Services.Contract/   → DTOs compartidos (Request/Response/Result)
```

---

## Flujo real de un endpoint: `GET /Productos/ObtenerStock/{idProducto}`

1. `ServiciosAndretichAPI/Controllers/ProductosController.cs` instancia
   `new ProductosServices(configuration)` en el constructor.
2. `MigracionInformacion.Services/Productos/ProductosServices.cs` delega a
   `ObtenerStockHandler.Handle(...)`.
3. `ObtenerStockHandler.cs` arma SQL a mano, abre `FbConnection` contra Firebird
   (connection string `"BdPaljet"`, resuelta vía `ConfigurationManager` — **no vive en
   `appsettings.json`**, viene de config legacy heredada; confirmar dónde antes de
   asumir que cambiarla en `appsettings.json` tiene efecto), mapea `DataTable` a
   `List<Stock>` a mano.
4. Controller devuelve `Ok(stock)`.

Nota: otros handlers del mismo controller sí usan `IConfiguration` moderno
correctamente — la inconsistencia es por handler, no por controller entero, así que hay
que revisar caso por caso antes de asumir de dónde sale una connection string.

---

## Convenciones

- Controllers: `<Entidad>Controller.cs`.
- Servicios legacy: `<Entidad>Services.cs` (fachada) + `<Accion><Entidad>Handler.cs`
  (`internal static`, sin interfaz).
- DTOs en proyectos `*.Contract`, nombres de dominio en español.
- Mezcla de convenciones de nombres de parámetros (español con ñ como `tamañoPagina`,
  abreviaturas como `AuxErr`) — reflejo de código migrado sin normalizar, no un estándar
  a replicar en código nuevo.

---

## Cómo agregar una funcionalidad nueva

- **Si es parte del dominio legacy** (productos, ventas, clientes, etc.): Handler nuevo
  en `MigracionInformacion.Services/<Dominio>/`, exponerlo en `<Dominio>Services.cs`,
  acción nueva en el controller correspondiente delegando al servicio. Hereda la policy
  global de JWT automáticamente salvo `[AllowAnonymous]`.
- **Si es autenticación o algo nuevo sin arrastre legacy**: replicar el patrón de
  `Auth/` — interfaz en `Auth/Services/`, implementación, registro `AddScoped` en
  `Program.cs`, DTO en `Auth/DTOs/`, acción en un controller de `Auth/Controllers/`.

---

## Gotchas importantes

- **Secretos committeados en texto plano** en `appsettings.json`/
  `appsettings.Development.json`: JWT `SecretKey`, credenciales SQL Server, connection
  string Firebird (`SYSDBA/masterkey`), credenciales SMTP, credenciales de la API
  PL/ERP. Variables de entorno `JWT_SECRET_KEY`/`JWT_ISSUER`/`JWT_AUDIENCE` las
  sobreescriben si están presentes — preferir env vars sobre editar el appsettings.
- Token y `phoneNumberId` de WhatsApp Business API están **hardcodeados como placeholder**
  en `WhatsappController.cs`, no en configuración — si se toca ese controller, mover a
  config en vez de perpetuar el hardcode.
- `ExceptionHandlingMiddleware` global tiene un bug conocido: serializa el error con
  `.ToString()` sobre un objeto anónimo, así que el body de error 500 no es JSON real
  sino el literal `"{ StatusCode = 500, Message = ... }"` — tenerlo en cuenta si un
  frontend intenta parsear ese body como JSON.
- **No hay tests** para este proyecto ni para los servicios legacy que usa.
- Referencia a un `.dll` de .NET Framework por ruta absoluta de Windows
  (`System.IdentityModel.dll`) — no portable a macOS/Linux.

---

## Correr y testear en local

```bash
cd ServiciosAndretichAPI
dotnet build
dotnet run          # Swagger UI en /swagger, soporta JWT bearer para probar autenticado
```

Sin proyecto de tests vinculado.
