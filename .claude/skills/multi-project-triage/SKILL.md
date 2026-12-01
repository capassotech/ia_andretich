---
name: multi-project-triage
description: Diagnosticar un bug o comportamiento inesperado cuyo origen no está claro entre los proyectos del cliente Andretich (flok-front, flok-back, bambuk, bambuk-api, api-servicios) y la base de datos. Usar cuando el usuario reporte un problema sin especificar en qué proyecto está, o cuando el síntoma se ve en un lugar pero la causa podría estar en otro.
---

# Triage multi-proyecto

El cliente tiene varios proyectos que interactúan entre sí (front/back de Flok, front/back
de Bambuk, y una API de servicios compartida) contra una misma base de datos SQL Server.
Un síntoma visible en un front puede originarse en cualquier capa de atrás.

Antes de empezar, leer **[docs/dominio-negocio.md](../../docs/dominio-negocio.md)** para
tener contexto de negocio y el mapa de tablas de BD.

## Orden de diagnóstico recomendado

1. **Identificar el flujo** al que pertenece el bug (venta ML, remito, factura, catálogo,
   pedido, carrito). Consultar `docs/dominio-negocio.md` para entender qué sistemas
   participan en ese flujo.

2. **Verificar los datos reales** con el MCP `sqlserver`:
   - ¿El dato existe en BD y es correcto?
   - ¿La relación entre tablas es consistente? (ej. Venta → Remito → Factura)
   - ¿Hay un proceso colgado en `ProcesosEnCurso`?

3. **Revisar la capa de API** correspondiente:
   - Flujos ML → `bambuk-api` (`Infrastructure/Services/MercadoLibre/`)
   - Catálogo/pedidos Flok → `flok-back` (`CatalogoYApi/CatalogoWeb.Host/`)
   - Integración Paljet → `ServiciosAndretichAPI` (`CatalogoYApi/ServiciosAndretichAPI/`)

4. **Revisar el front** (`flok-front` o `bambuk`) solo si los pasos anteriores confirman
   que el dato llega bien pero se muestra o procesa mal en el cliente.

5. Si el problema toca `ServiciosAndretichAPI`, verificar si el fix puede impactar otros
   flujos — es compartida entre bambuk-api y otros consumidores.

## Acceso a los repos

Los repos se acceden con las herramientas nativas (Read, Glob, Grep) — **no hay MCP de
filesystem**. Las rutas están en `.claude/repos.config`. Si una herramienta rechaza el
path, el problema es que falta en `permissions.additionalDirectories` en
`.claude/settings.json` o `settings.local.json` — ver CLAUDE.md.

## Reglas

- No asumir que el bug está en el proyecto donde se reportó el síntoma — verificar datos
  y API primero.
- Para bugs en el flujo de facturación ML, usar el skill `facturacion-ml` que tiene
  herramientas específicas de debugging para ese módulo.
- Documentar el diagnóstico en el ticket de Jira correspondiente (skill `jira-tickets`)
  una vez identificada la causa raíz.
- Si hay un proceso en `ProcesosEnCurso` con `Estado = 'EnProceso'` colgado, puede ser
  la causa de que el usuario no pueda reintentar la operación.
