# Flok — arquitectura y guía de desarrollo (flok-front + flok-back)

Flok cubre dos proyectos del cliente con repos/ubicaciones distintas:

| Proyecto | Dónde vive |
|---|---|
| **flok-front** | Repo propio `flok-front` (`FLOK_FRONT` en `repos.config`) |
| **flok-back** | Subcarpeta `CatalogoWeb.Host/` dentro del monorepo `CatalogoYApi` (`FLOK_BACK`/`CATALOGOYAPI`) |

**Antes de buscar o editar código**, resolver las rutas vía `.claude/repos.config` —
ver [../CLAUDE.md](../CLAUDE.md). `CATALOGOYAPI`, `FLOK_BACK` y `SERVICIOS_ANDRETICH`
pueden apuntar a la misma ruta local porque flok-back y api-servicios viven juntos en
`CatalogoYApi` (ver [api-servicios-arquitectura.md](api-servicios-arquitectura.md) para
el otro habitante del monorepo).

**Importante — este código es más legacy que bambuk/bambuk-api.** bambuk-api sigue Clean
Architecture estricta con CQRS/MediatR; acá conviven capas modernas puntuales con una
base N-Layer clásica sin DI, sin ORM, con SQL embebido a mano. No copiar patrones de
bambuk-api acá sin verificar primero qué convención sigue el código vecino inmediato.

---

## flok-front (repo propio `flok-front`)

**Stack**: React 18 + JavaScript puro (sin TypeScript, sin React Router), Vite 5 con
**17 entry points** distintos, Tailwind CSS 4 + CSS por componente + Bootstrap heredado.
Sin testing, sin ESLint/Prettier.

### Arquitectura: multi-widget sobre vistas Razor, no una SPA

No hay un único árbol de rutas cliente. Es un conjunto de **"widgets" React
independientes**, cada uno montado con su propio `root.render()` sobre un
`<div id="...">` que una vista Razor de `CatalogoWeb.Host` (MVC clásico) inyecta. La
navegación entre pantallas es server-side (Razor), no client-side. `vite.config.js`
declara un entry point por pantalla: `main`, `ProductoDetalle`, `Navbar`,
`CuentaCorriente`, `Pedidos`, `Garantias`, `clientes-main`, `usuarios-main`,
`transportes-main`, `logistica-pedidos-main`, `configuracion-*-main`, `login-main`,
`configurar-password-main`.

Capas informales dentro de `src/`:
- `components/` — presentación, organizada por dominio (`layout/`, `search/`,
  `filters/`, `products/`, `brands/`, `tables/`, `ui/`, más `cart/` que es el módulo más
  grande del proyecto, `clientes/`, `usuarios/`, `pedidos/`, etc. — ver
  `ESTRUCTURA_COMPONENTES.md`/`ORGANIZACION_COMPONENTES.md` en la raíz del monorepo).
- `services/` — funciones `fetch` por dominio, sin capa de mapeo a modelos (devuelven
  el JSON crudo del backend).
- `hooks/` — estado y fetch de datos por feature (`useCatalogProducts.js`,
  `useCatalogFilters.js`).
- `utils/` — funciones puras.
- Pero además hay **componentes "página" gigantes sueltos en la raíz de `src/`**
  (`App.jsx` ~758 líneas, `ProductoDetalle.jsx` ~1068 líneas, y dentro de `cart/`
  archivos como `CartDataShipment.jsx` ~1102 líneas) — no siguen el patrón de carpetas
  por feature, señal de organización orgánica/legacy en evolución, no capas estrictas.

### Comunicación entre widgets

No hay Context ni Redux/Zustand: el estado es local por widget (`useState`/`useEffect`).
Los widgets se sincronizan entre sí leyendo el DOM directamente (ej. `App.jsx` lee
`document.getElementById('searchInput')` para reaccionar al Navbar, que es otro root de
React separado) o vía `localStorage`. Tenerlo presente al debuggear: un bug de estado
puede no estar en el componente que lo muestra sino en otro widget que lo escribe al DOM
o a `localStorage`.

### Conexión al backend

Sin variables de entorno (`.env`)/`import.meta.env`: la config runtime, incluida la
"base URL" de API, se inyecta desde el servidor vía `window.REACT_APP_CONFIG`, seteado
inline en cada vista Razor (`CatalogoWeb.Host/Views/Catalogo/Index.cshtml`, etc.). La
mayoría de los `services/*.js` llaman con rutas relativas same-origin directo a
controllers MVC del propio host (`/Catalogo/Get...`, `/Producto/GetProductosCatalogador`,
`/Usuarios/...`), no a una API externa. `axios` está en `package.json` pero no se usa en
ningún archivo — todo es `fetch` nativo.

### Cómo agregar una pantalla/feature nueva

Ejemplo de referencia (feature "Productos"/catálogo, ver todos los archivos reales en
`App.jsx`, `hooks/useCatalogProducts.js`, `components/products/*`,
`components/filters/*`, `services/catalogFacetApi.js`):

1. Vista Razor en `CatalogoWeb.Host/Views/...` con el `<div id="react-...-root">` y el
   `window.REACT_APP_CONFIG` inline.
2. Entry point en `vite.config.js` (`rollupOptions.input`) si es una pantalla nueva, o
   reutilizar uno existente si la pantalla ya monta desde `main.jsx`.
3. Componente página (en `src/` raíz para features viejas, o `src/<feature>/App.jsx`
   para features nuevas — ver inconsistencia abajo).
4. Hooks de datos/estado en `src/hooks/`.
5. Componentes de UI en `src/components/<dominio>/`.
6. Servicios de fetch en `src/services/`.

**Inconsistencia a tener presente**: features viejas tienen su entry `*-main.jsx` suelto
en la raíz de `src/` (`producto-detalle-main.jsx`); features nuevas meten `main.jsx`
dentro de su propia carpeta (`src/clientes/main.jsx`, `src/usuarios/main.jsx`). Para
código nuevo, seguir el patrón de carpeta propia (más reciente).

### Correr en local

```bash
cd <FLOK_FRONT>          # repo flok-front, NO dentro de CatalogoYApi
npm install
npm run dev              # Vite, puerto 3000, proxy /Tienda → localhost:44391
npm run build            # genera dist/ + manifest.json que consume Razor
```

> Dentro del monorepo `CatalogoYApi` existe `CatalogoWeb.Host/ClientApp/catalogo/` con
> otro `package.json` — ese es un frontend legacy distinto, no el vigente. No confundirlos.

---

## flok-back (`CatalogoWeb.Host/` dentro de `CatalogoYApi`)

**Stack**: ASP.NET MVC 5 clásico sobre **.NET Framework 4.7.2** (no .NET moderno),
`packages.config` (NuGet clásico), **sin ORM** (ADO.NET puro con SQL armado a mano,
también acceso directo a Firebird).

### Arquitectura: N-Layer clásico, no Clean Architecture

```
CatalogoWeb.Host          → Controllers MVC + Views Razor (orquesta la request HTTP)
   → ProyectoWeb.Services  → lógica de negocio: XxxServices.cs + XxxHandler.cs por acción
       → ProyectoWeb.Services.Contract → DTOs (Request/Response/Result)
       → HTTP a ServiciosAndretichAPI (fuente real de datos de catálogo, vía BambukHttpClient + Polly)
   → MigracionInformacion.Services → lógica/datos legacy con ADO.NET directo a SQL Server/Firebird
```

No hay DI: los controllers instancian sus dependencias a mano en el constructor
(`_productosServices = new ProductosServices();`), patrón repetido en toda la capa de
servicios. No hay repositorios formales ni AutoMapper — el mapeo es manual dentro de
cada `Handler`.

### Flujo real de un endpoint: `GetProductosCatalogador`

1. `CatalogoWeb.Host/Controllers/ProductoController.cs` — acción que lee `Session`,
   delega a `_productosServices.ObtenerProductosCatalogador(request)`.
2. `ProyectoWeb.Services/Productos/ProductosServices.cs` → delega en
   `ObtenerProductosCatalogadorHandler`.
3. `ObtenerProductosCatalogadorHandler.cs` orquesta: resuelve marca, llama
   `ConsultarCatalogadorHandler` (que hace HTTP contra `ServiciosAndretichAPI` con
   `BambukHttpClient`), normaliza imágenes, calcula precios/descuentos por usuario.
4. DTOs compartidos en `ProyectoWeb.Services.Contract/Productos/`.
5. Del lado de `ServiciosAndretichAPI`, el request llega a un controller .NET 6 que
   delega en handlers de `MigracionInformacion.Services`, que ejecutan SQL/Firebird
   directo.

**Nota de riesgo**: la ruta que arma `ConsultarCatalogadorHandler`
(`api/v1/catalogo/productos`) no coincide literalmente con las rutas de atributo
observadas en los controllers de `ServiciosAndretichAPI` — puede haber un proxy/rewrite
intermedio no explorado, o código desalineado. **Verificar la ruta real antes de tocar
este flujo**, no asumir que coincide con lo que dice el código de un solo lado.

### Convenciones

- Controllers: `XxxController.cs`, heredan de `BaseController`.
- Servicios: `XxxServices.cs` (fachada) + `<Verbo><Entidad>Handler.cs` por operación
  (patrón "Handler" ad-hoc, sin interfaz común, sin mediador — no confundir con el CQRS
  de bambuk-api).
- DTOs en `ProyectoWeb.Services.Contract/<Dominio>/` con sufijos `Request`/`Response`/
  `Result`.
- Dominio en español (Productos, Marcas, Ventas, Garantías).

### Cómo agregar una funcionalidad nueva

1. DTO en `ProyectoWeb.Services.Contract/<Dominio>/`.
2. `XxxHandler.cs` nuevo en `ProyectoWeb.Services/<Dominio>/` (SQL directo o HTTP a
   `ServiciosAndretichAPI` vía `BambukHttpClient`).
3. Exponer el método en `XxxServices.cs`.
4. Acción nueva en el `Controller` de `CatalogoWeb.Host/Controllers/`, con try/catch y
   `Json(...)`/`Content(..., "application/json")`.
5. Ruta especial (si hace falta) en `CatalogoWeb.Host/App_Start/RouteConfig.cs`.

No hay migraciones de EF ni scaffolding — todo se escribe a mano, y el esquema de BD se
asume preexistente.

### Gotchas importantes

- **Connection strings y credenciales de `ServiciosAndretichAPI` en texto plano** en
  `CatalogoWeb.Host/web.config` (`<connectionStrings>`, `<appSettings>`
  `ServiciosAndretichAPI:Username/Password`). No pegar este contenido en lugares
  compartidos sin necesidad.
- Autenticación por `Session` clásica de ASP.NET (`Session["Usuario"]`), no JWT ni
  ASP.NET Identity.
- Logging con `Debug.WriteLine`/`Console.WriteLine`, sin logging estructurado.
- **No hay tests automatizados.** `ProyectoTest.csproj` no es un proyecto de tests pese
  al nombre — es un sitio MVC clásico completo/duplicado.
- Se compila con Visual Studio/MSBuild clásico, no con `dotnet run` (proyecto no
  SDK-style, `packages.config`).

### Correr en local

Abrir `Catalogo-API.sln` en Visual Studio, restaurar NuGet clásico, correr con IIS
Express (puerto SSL configurado: `44391`). No hay comando de terminal equivalente a
`dotnet run` para este proyecto.

---

## Cómo se conectan flok-front, flok-back y api-servicios

Flok involucra tres proyectos que se llaman en cadena. Ver también
[api-servicios-arquitectura.md](api-servicios-arquitectura.md) para el detalle del
tercer eslabón.

```
flok-front  ──(same-origin HTTP)──►  flok-back  ──(HTTP via BambukHttpClient)──►  api-servicios
   (React, Vite)                    (ASP.NET MVC 5,                               (ASP.NET Core .NET 6,
                                     .NET Framework 4.7.2)                         ServiciosAndretichAPI/)
                                            │                                              │
                                            └──────────────────────────────────────────────┘
                                                          ambos terminan en
                                                     Firebird (DBSIF / Paljet ERP)
                                                          + SQL Server
```

**flok-front → flok-back**: mayormente same-origin, rutas relativas a controllers MVC
de `CatalogoWeb.Host`. La "base URL" cuando hace falta apuntar afuera viene de
`window.REACT_APP_CONFIG` inyectado inline por cada vista Razor.

**flok-back → api-servicios**: HTTP vía
`ProyectoWeb.Services/Http/BambukHttpClient.cs` (con Polly para reintentos), URL
configurada en `CatalogoWeb.Host/web.config` (`ServiciosAndretichAPI:BaseUrl`). Antes de
asumir dónde está un bug de datos, revisar si el problema es de este salto HTTP (timeout,
credenciales, ruta desalineada — ver gotcha de rutas arriba) en vez de ir directo al ERP.

**Autenticación**: `api-servicios` (`ServiciosAndretichAPI/Auth/`) es la fuente de JWT
para el ecosistema; `flok-back` la consume vía `BambukHttpClient` con credenciales en
`web.config`, mientras que `flok-front` usa sesión clásica ASP.NET contra `flok-back`
(no JWT directo desde el browser).

**Base de datos real**: ambos backends terminan leyendo el mismo ERP (Firebird `DBSIF`)
y/o SQL Server. Para bugs de datos mal mostrados, el MCP de SQL Server (ver
[../CLAUDE.md](../CLAUDE.md)) es más confiable que asumir en qué capa de código está
el problema.

**Relación con bambuk**: bambuk-api también consume `api-servicios` para datos de
catálogo/stock/precios — ver [bambuk-arquitectura.md](bambuk-arquitectura.md) para ese
flujo.
