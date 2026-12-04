---
name: debrief
description: Captura estructurada de conocimiento al finalizar una sesión de debugging, triage, o implementación significativa. Extrae lo aprendido y lo guarda en memoria automáticamente. Usar al cerrar un bug resuelto, después de entender un flujo nuevo, o cuando el usuario confirma que algo funcionó.
---

# Debrief — captura de conocimiento

Al finalizar una tarea significativa (bug resuelto, flujo entendido, feature implementada,
patrón confirmado), pasar por este checklist para asegurarse de que el aprendizaje quede
registrado en memoria y no se pierda entre conversaciones.

## Cuándo ejecutar este skill

- El usuario dice "perfecto", "listo", "funcionó", "cerramos el ticket".
- Se resolvió un bug que involucró diagnóstico en más de un sistema.
- Se entendió cómo funciona un flujo que no estaba documentado.
- El usuario confirmó (explícita o implícitamente) que un enfoque fue el correcto.
- Se descubrió una causa raíz inesperada.

## Checklist de captura

Evaluar cada categoría. Si hay algo nuevo → guardarlo en memoria de inmediato.

### 1. Reglas de negocio descubiertas
¿Entendimos cómo funciona algo del negocio que no estaba documentado?
- Comportamientos de flujos (qué dispara qué, en qué orden)
- Significado de un campo o valor especial en BD
- Restricciones implícitas ("X requiere Y previo", "Z siempre es fijo")

→ Guardar como memoria tipo `project`.

### 2. Comportamientos de la DB
¿Encontramos algo sobre cómo se relacionan las tablas o cómo se usan?
- Relaciones no obvias entre tablas
- Valores especiales, estados posibles, invariantes
- Consultas SQL que resultaron ser las correctas para un diagnóstico

→ Guardar como memoria tipo `project`.

### 3. Gotchas de código
¿Encontramos algo raro en el código que vale la pena recordar?
- Por qué algo está escrito de cierta manera (restricción, bug anterior, decisión)
- Archivos clave para un tipo de problema
- Patrones que el equipo usa y no están documentados

→ Guardar como memoria tipo `project`.

### 4. Interacciones entre proyectos
¿Vimos cómo dos sistemas se comunican de una forma específica?
- Cómo bambuk-api llama a ServiciosAndretichAPI
- Cómo el front maneja errores del back
- Dependencias entre flujos de distintos repos

→ Guardar como memoria tipo `project`.

### 5. Feedback del usuario sobre el enfoque
¿El usuario confirmó o corrigió la forma de trabajar?
- "Siempre buscá primero en ProcesosEnCurso antes de revisar el código"
- "No toques X sin confirmar primero con Y"
- Cualquier preferencia sobre cómo diagnosticar o presentar resultados

→ Guardar como memoria tipo `feedback`.

### 6. Patrón de error nuevo
¿Este bug tiene una firma reconocible que puede aparecer de nuevo?
- Síntoma → causa → solución
- Qué verificar primero la próxima vez

→ Guardar como memoria tipo `project` con nombre descriptivo (ej. `pattern_proceso_colgado.md`).

## Formato de las memorias

Para tipo `project`:
```
<hecho o regla descubierta>

**Por qué:** <contexto o evidencia que lo confirma>
**Cómo aplicar:** <qué hacer diferente la próxima vez gracias a este conocimiento>
```

Para tipo `feedback`:
```
<regla de comportamiento>

**Why:** <razón que dio el usuario o se infiere del contexto>
**How to apply:** <cuándo y cómo aplicar esta regla>
```

## Acción final

Después de guardar las memorias relevantes, actualizar `MEMORY.md` con los nuevos
punteros. No crear memorias duplicadas — si existe una relacionada, actualizarla.
