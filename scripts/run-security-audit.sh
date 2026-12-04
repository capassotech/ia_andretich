#!/bin/bash
# ============================================================
# Security Audit — Andretich
# Ejecutado por launchd en segundo plano.
# Corre el skill security-audit de Claude Code en modo headless
# y deja el log en logs/security-audit-FECHA.md
# ============================================================

set -euo pipefail

# --- Rutas ---
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOGS_DIR="$PROJECT_DIR/logs"
DATE_LABEL=$(date +%Y-%m-%d)
TIME_LABEL=$(date +%H-%M)
RUN_LOG="$LOGS_DIR/run-$DATE_LABEL.log"

# --- Asegurar que exista el directorio de logs ---
mkdir -p "$LOGS_DIR"

# --- Encabezado del log de ejecución ---
echo "=======================================" >> "$RUN_LOG"
echo "[$(date '+%Y-%m-%d %H:%M:%S')] Security audit iniciado" >> "$RUN_LOG"
echo "Project dir: $PROJECT_DIR" >> "$RUN_LOG"
echo "=======================================" >> "$RUN_LOG"

# --- PATH: asegurar que claude y node estén disponibles ---
export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:$PATH"

# --- Verificar que claude esté disponible ---
if ! command -v claude &>/dev/null; then
    echo "[ERROR] claude no encontrado en PATH: $PATH" >> "$RUN_LOG"
    exit 1
fi

CLAUDE_VERSION=$(claude --version 2>/dev/null || echo "desconocida")
echo "[INFO] Claude version: $CLAUDE_VERSION" >> "$RUN_LOG"

# --- Ejecutar el audit ---
cd "$PROJECT_DIR"

PROMPT="Corré el skill security-audit sobre todos los repos del cliente. \
Escribí el reporte en logs/security-audit-${DATE_LABEL}.md con el formato definido en el skill. \
Hoy es ${DATE_LABEL} ${TIME_LABEL}."

echo "[INFO] Ejecutando audit..." >> "$RUN_LOG"

claude --dangerously-skip-permissions -p "$PROMPT" >> "$RUN_LOG" 2>&1
EXIT_CODE=$?

echo "---------------------------------------" >> "$RUN_LOG"
if [ $EXIT_CODE -eq 0 ]; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] Audit completado OK (exit 0)" >> "$RUN_LOG"
    # Verificar que el archivo de reporte fue creado
    REPORT_FILE="$LOGS_DIR/security-audit-${DATE_LABEL}.md"
    if [ -f "$REPORT_FILE" ]; then
        SIZE=$(wc -l < "$REPORT_FILE")
        echo "[INFO] Reporte generado: $REPORT_FILE ($SIZE líneas)" >> "$RUN_LOG"
    else
        echo "[WARN] El reporte no fue generado en la ruta esperada: $REPORT_FILE" >> "$RUN_LOG"
    fi
else
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] Audit terminó con error (exit $EXIT_CODE)" >> "$RUN_LOG"
fi

echo "=======================================" >> "$RUN_LOG"
echo "" >> "$RUN_LOG"

exit $EXIT_CODE
