---
name: security-audit
description: Escaneo de seguridad automático sobre todos los repos del cliente Andretich. Busca secrets hardcodeados, patrones de SQL injection, vulnerabilidades XSS, funciones peligrosas y dependencias desactualizadas. Escribe un reporte en logs/security-audit-FECHA.md. Usar cuando se ejecuta vía cron o cuando el usuario pide una revisión de seguridad.
---

# Security Audit — repos Andretich

Escanea todos los repos del cliente en busca de vulnerabilidades estáticas y escribe
el resultado en `logs/security-audit-<FECHA>.md`.

## Principio fundamental: calidad sobre cantidad

**Preferir no reportar antes que reportar un falso positivo.**
Cada finding reportado debe haber pasado por el análisis de contexto descripto abajo.
Un reporte con 3 findings reales vale más que uno con 20 donde la mitad son ruido.

---

## Preparación

1. Leer `.claude/repos.config` para resolver las rutas de cada repo.
2. Crear el archivo de log: `logs/security-audit-<YYYY-MM-DD>.md` con la cabecera.
3. Para cada repo, ejecutar los checks en el orden de abajo.
4. Al final, escribir el resumen consolidado al tope del archivo.

---

## Checks a ejecutar por repo

### 1. Secrets hardcodeados

Buscar en archivos `.cs`, `.ts`, `.tsx`, `.js`, `.json`, `appsettings*.json`, `.env*`.
Excluir `node_modules/`, `bin/`, `obj/`, `.git/`, `*.example`, `*.sample`, `*.template`.

Patrones a buscar:
```
password\s*=\s*["'][^"']{4,}["']
Password\s*=\s*["'][^"']{4,}["']
connectionString.*=
api[_-]?key\s*[=:]\s*["'][^"']{8,}["']
secret\s*[=:]\s*["'][^"']{8,}["']
token\s*[=:]\s*["'][^"']{20,}["']
Authorization.*Basic\s+[A-Za-z0-9+/]{10,}
-----BEGIN.*PRIVATE KEY
```

**Análisis de contexto obligatorio antes de reportar:**

Leer las líneas con contexto (`-C 2`) y descartar si:
- El valor es claramente un placeholder: `<PASSWORD>`, `YOUR_KEY_HERE`, `TODO`, `CHANGE_ME`,
  `example`, `test`, `dummy`, `fake`, o cualquier variante obvia.
- Es una variable de entorno (`Environment.GetEnvironmentVariable(`, `process.env.`),
  no el valor hardcodeado.
- Está en un archivo de configuración de ejemplo o documentación.
- Es un comentario (línea que empieza con `//`, `#`, `<!--`, `*`).
- El valor es un string vacío `""` o `''`.
- Es una cadena de conexión con `{variables}` o `$(variables)` interpoladas.

Reportar solo si el valor parece real: contiene caracteres aleatorios, es un token con
formato reconocible (JWT, UUID, base64 largo), o es una password que parece elegida por
un humano (no un placeholder).

---

### 2. SQL Injection

Principalmente en repos .NET (bambuk-api, flok-back, api-servicios).

Buscar concatenaciones de strings en queries SQL:
```
"SELECT.*\+
"INSERT.*\+
"UPDATE.*\+
"DELETE.*\+
string\.Format\(.*SELECT
string\.Format\(.*INSERT
string\.Format\(.*UPDATE
string\.Format\(.*DELETE
```

**Análisis de contexto obligatorio antes de reportar:**

Leer el bloque completo de la query (al menos 10 líneas de contexto) y descartar si:
- La concatenación es solo con constantes o variables internas (no vienen de un parámetro
  de request, ni de input del usuario). Por ejemplo: `"SELECT * FROM " + tableName` donde
  `tableName` es una constante definida en el mismo archivo → no es injection.
- Inmediatamente después del patrón hay un `SqlParameter` o `.Parameters.Add(` que
  parametriza los valores dinámicos — el problema no es la concatenación del nombre de
  tabla/columna, sino la de valores.
- La variable concatenada es un `int`, `bool`, o enum — no puede contener SQL injection.

Reportar solo si una variable que viene de input externo (query string, body, header,
formulario) se concatena directamente en la query sin pasar por un parámetro SQL.

---

### 3. XSS en frontend (React / JS / TS)

Principalmente en bambuk y flok-front.

**Paso 1 — encontrar los patrones:**
```
dangerouslySetInnerHTML
innerHTML\s*=
document\.write\(
eval\(
new Function\(
```

**Paso 2 — análisis de contexto OBLIGATORIO para cada match (leer al menos 20 líneas):**

#### `innerHTML =` y variantes

Descartar si es un nodo desconectado del DOM usado como parser:
```js
// FALSO POSITIVO — patrón "parser de HTML":
const container = document.createElement('div');   // o 'table', 'tbody', etc.
container.innerHTML = someHtml;                    // ← este innerHTML NO es XSS
const rows = container.querySelectorAll('...');    // se usa solo para parsear
// el container nunca se agrega al DOM con appendChild/insertBefore/etc.
```
Si después del `innerHTML =` el nodo se usa con `querySelectorAll`, `querySelector`,
`children`, `rows`, o similares pero nunca con `appendChild`/`insertBefore`/`document.body.append` → es un parser, no un render → descartar.

Reportar si el nodo sí se inserta en el DOM visible:
```js
document.getElementById('target').innerHTML = userInput; // ← esto sí es XSS
```

#### `dangerouslySetInnerHTML`

No reportar solo por existir. Analizar el origen del valor `__html`:

**Descartar (no reportar):**
- Strings estáticos hardcodeados: `{{ __html: '<span>texto fijo</span>' }}` → sin riesgo.
- HTML que viene exclusivamente del servidor Razor (no hay template literal con
  interpolaciones de datos de usuario). Ejemplo: estado guardado desde
  `const html = await response.text()` y luego `setTablaHtml(html)` sin manipulación
  → el riesgo depende del servidor, no del front. Anotar como 🔵 Info si aplica.

**Reportar como 🔴 Crítico:**
- El valor `__html` se construye con un template literal (`` ` `` ... `` ` ``) que
  interpola **directamente** campos de texto libre que provienen de una API o de input
  del usuario, sin ninguna función de escape. Ejemplo:
  ```js
  setDetalleHtml(`<p>${data.MotivoDenegacion}</p>`);  // ← CRÍTICO
  ```
  Verificar que `data.MotivoDenegacion` (o el campo interpolado) sea efectivamente texto
  libre que el usuario puede ingresar, no un ID, fecha, o número.

**Reportar como 🟡 Warning:**
- El valor viene de una API y no está claro si está sanitizado del lado del servidor.

#### `eval()` y `new Function()`

Descartar si:
- El argumento es un string literal constante, no una variable.
- Está en un archivo de test o de configuración de build.
- Es código de una librería externa en `node_modules/` (ya excluido del scan).

Reportar si el argumento incluye input del usuario o datos de red.

#### JSON-LD en `<script>` tags

Si se ve `dangerouslySetInnerHTML` en un `<script type="application/ld+json">` con
`JSON.stringify(...)`:
- `JSON.stringify` **no escapa** la secuencia `</script>`.
- Si los datos vienen del servidor y un atacante puede controlar el nombre/descripción
  de un producto, puede inyectar `</script><script>alert(1)</script>`.
- Reportar como 🟡 Warning indicando que la solución es
  `.replace(/</g, '\\u003c')` después del `JSON.stringify`.

---

### 4. Path traversal (.NET)

Buscar:
```
Path\.Combine\(.*Request
File\.ReadAllText\(.*Request
Directory\.GetFiles\(.*Request
\.\.\/.*Request
```

**Análisis de contexto:** leer 15 líneas alrededor. Descartar si hay una validación
explícita del path antes del uso (whitelist de directorios, `Path.GetFullPath` +
comparación de prefijo, etc.). Reportar solo si el path del request se usa directamente
sin validación.

---

### 5. Dependencias con riesgo

- **JS/TS**: leer `package.json`. Listar dependencias de producción (no `devDependencies`)
  con versiones que sean major version 0.x o que tengan fecha de release anterior a 2022
  (estimarla por el número de versión si no hay otra referencia). Solo las de impacto en
  runtime (no herramientas de build).
- **.NET**: leer archivos `.csproj`. Listar paquetes `<PackageReference>` con versiones
  anteriores a 2022 en su numeración (ej. `1.x` o `2.x` para paquetes que ya van por `7.x`).

Reportar como 🔵 Info. No alarmar — solo listar para revisión manual.

---

## Formato del reporte

Escribir en `logs/security-audit-<YYYY-MM-DD>.md`:

```markdown
# Security Audit — YYYY-MM-DD HH:MM

## Resumen ejecutivo
| Repo | Críticos | Warnings | Info |
|------|----------|----------|------|
| bambuk | 0 | 2 | 1 |
| bambuk-api | 1 | 3 | 0 |
| flok-front | 0 | 1 | 2 |
| CatalogoYApi | 2 | 1 | 0 |
| **TOTAL** | **3** | **7** | **3** |

> 🔴 Crítico = requiere atención inmediata
> 🟡 Warning = revisar, puede ser falso positivo  
> 🔵 Info = informativo, sin riesgo directo

---

## [nombre-repo]

### 🔴 Críticos
- `ruta/al/archivo.jsx:929` — **XSS almacenado**: template literal con campo de texto
  libre del usuario interpolado en dangerouslySetInnerHTML sin sanitizar.
  ```js
  setDetalleHtml(`<p>${data.MotivoDenegacion}</p>`);
  ```
  **Por qué es real**: `data.MotivoDenegacion` es texto ingresado por el operador desde
  la UI y se renderiza sin escape en el browser de cualquier usuario que abra el modal.
  **Fix sugerido**: `escHtml(data.MotivoDenegacion)` antes de interpolar.

### 🟡 Warnings
- `src/ProductoDetalle.jsx:380` — **JSON-LD sin escape de `</script>`**: `JSON.stringify`
  no escapa la secuencia `</script>`. Si un producto tiene ese string en nombre o
  descripción, puede cerrar el tag y ejecutar código.
  **Fix**: `.replace(/</g, '\\u003c')` después del `JSON.stringify`.

### 🔵 Info
- `package.json` — `axios@0.21.1` (estimado ~2021). Versión actual es 1.x.

---
_Generado automáticamente por security-audit skill_
```

Cada finding crítico y warning debe incluir:
1. La línea de código relevante.
2. Una explicación de **por qué es un riesgo real** (no solo "usa innerHTML").
3. Un fix sugerido concreto.

---

## Reglas de clasificación

| Severidad | Criterio |
|-----------|----------|
| 🔴 Crítico | Secret con valor real confirmado, SQL injection con input de usuario sin parametrizar, XSS con texto libre de usuario interpolado sin escape |
| 🟡 Warning | Patrón de riesgo que no pudo confirmarse como explotable pero merece revisión, JSON-LD sin escape de `</script>`, dependencia > 3 años desactualizada en área crítica |
| 🔵 Info | HTML del servidor en dangerouslySetInnerHTML (riesgo depende del back), dependencia potencialmente desactualizada |
| ✅ Descartado | Patrón encontrado pero confirmado como falso positivo tras análisis de contexto — NO incluir en el reporte |

---

## Al terminar

1. Completar el resumen ejecutivo al tope del archivo con los totales reales.
2. Si no se encontró nada en un repo, escribir `✅ Sin findings` en su sección.
3. Agregar al final: `_Audit completado. Patrones analizados con contexto — falsos positivos descartados._`
4. **No modificar ningún archivo de los repos** — este skill es solo lectura + escritura del log.
