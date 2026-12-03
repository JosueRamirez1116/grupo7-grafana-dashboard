#!/usr/bin/env bash
# =============================================================================
#  Proyecto Integrador - Grupo 7
#  Dashboard analítico con Rocky Linux y Grafana
#
#  Automatiza todo el proceso:
#    1. Instala Grafana OSS (repositorio oficial rpm.grafana.com)
#    2. Realiza las configuraciones necesarias (puerto, firewall, servicio,
#       plugin Infinity, datasource y proveedor de dashboards)
#    3. Descarga el CSV de estadísticas desde un repositorio de GitHub
#    4. Crea el dashboard en Grafana con los datos del CSV
#
#  Uso:
#    sudo bash instalar_dashboard_grafana.sh
#
#  Variables opcionales (se pueden pasar por entorno):
#    CSV_URL         URL "raw" del CSV en GitHub
#    DASHBOARD_URL   URL "raw" del JSON del dashboard (si no está junto al script)
#    GRAFANA_PORT    Puerto web de Grafana (por defecto 3000)
#    ADMIN_PASSWORD  Nueva contraseña del usuario admin (opcional)
#
#  Ejemplo:
#    sudo CSV_URL="https://raw.githubusercontent.com/JosueRamirez1116/grupo7-grafana-dashboard/main/datos/Grupo7_Estadisticas_1980_2025_COMPLETO.csv" \
#         ADMIN_PASSWORD="MiClaveSegura" bash instalar_dashboard_grafana.sh
#
#  Probado para: Rocky Linux 8/9 (también RHEL, AlmaLinux, CentOS Stream)
# =============================================================================

set -Eeuo pipefail

# ----------------------------- Configuración ---------------------------------
REPO_RAW="${REPO_RAW:-https://raw.githubusercontent.com/JosueRamirez1116/grupo7-grafana-dashboard/main}"
CSV_URL="${CSV_URL:-${REPO_RAW}/datos/Grupo7_Estadisticas_1980_2025_COMPLETO.csv}"
DASHBOARD_URL="${DASHBOARD_URL:-${REPO_RAW}/dashboard/grupo7_dashboard.json}"
GRAFANA_PORT="${GRAFANA_PORT:-3000}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-}"

PLUGIN_ID="yesoreyeram-infinity-datasource"
DS_UID="grupo7-csv"
DASH_UID="grupo7-centroamerica"

GRAFANA_INI="/etc/grafana/grafana.ini"
GRAFANA_HOME="/usr/share/grafana"
CSV_DIR="${GRAFANA_HOME}/public/datos"          # Grafana sirve esta carpeta en /public/datos
CSV_FILE="${CSV_DIR}/grupo7.csv"
PROV_DS="/etc/grafana/provisioning/datasources/grupo7-infinity.yaml"
PROV_DASH="/etc/grafana/provisioning/dashboards/grupo7.yaml"
DASH_DIR="/var/lib/grafana/dashboards"
DASH_FILE="${DASH_DIR}/grupo7_dashboard.json"
LOG_FILE="/var/log/grupo7_grafana.log"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ----------------------------- Utilidades ------------------------------------
VERDE='\033[0;32m'; ROJO='\033[0;31m'; AMARILLO='\033[1;33m'; AZUL='\033[0;34m'; NC='\033[0m'

log()   { echo "$(date '+%F %T') $*" >> "$LOG_FILE"; }
paso()  { echo -e "\n${AZUL}==> $*${NC}"; log "PASO: $*"; }
ok()    { echo -e "  ${VERDE}[OK]${NC} $*"; log "OK: $*"; }
aviso() { echo -e "  ${AMARILLO}[AVISO]${NC} $*"; log "AVISO: $*"; }
error() { echo -e "  ${ROJO}[ERROR]${NC} $*" >&2; log "ERROR: $*"; exit 1; }

trap 'error "Falló el comando en la línea ${LINENO}. Revise ${LOG_FILE}"' ERR

# ----------------------------- 1. Validaciones -------------------------------
validar_sistema() {
    [[ $EUID -eq 0 ]] || { echo "Ejecute el script como root: sudo bash $0" >&2; exit 1; }
    : > "$LOG_FILE"
    paso "1/8 Validando el sistema"

    [[ -r /etc/os-release ]] || error "No se encontró /etc/os-release"
    # shellcheck disable=SC1091
    . /etc/os-release
    case "${ID:-} ${ID_LIKE:-}" in
        *rocky*|*rhel*|*centos*|*fedora*|*almalinux*) ok "Sistema detectado: ${PRETTY_NAME}" ;;
        *) error "Sistema no soportado (${PRETTY_NAME:-desconocido}). Use Rocky Linux." ;;
    esac

    command -v dnf >/dev/null || error "No se encontró el gestor de paquetes dnf"

    if [[ "$CSV_URL" == *"USUARIO/REPO"* ]]; then
        aviso "CSV_URL aún usa el valor de ejemplo (USUARIO/REPO)."
        aviso "Edite REPO_RAW/CSV_URL en el script o páselos por entorno."
    fi

    curl -fsS --max-time 15 -o /dev/null https://rpm.grafana.com \
        || error "Sin conexión a Internet (no se pudo alcanzar rpm.grafana.com)"
    ok "Conexión a Internet disponible"
}

# ----------------------------- 2. Dependencias -------------------------------
instalar_dependencias() {
    paso "2/8 Instalando dependencias (jq, certificados)"
    # curl ya viene en Rocky Linux (curl-minimal); no se reinstala para evitar conflictos
    dnf install -y jq ca-certificates >>"$LOG_FILE" 2>&1
    ok "Dependencias instaladas"
}

# ----------------------------- 3. Grafana ------------------------------------
instalar_grafana() {
    paso "3/8 Instalando Grafana OSS"
    if rpm -q grafana >/dev/null 2>&1; then
        ok "Grafana ya está instalado ($(rpm -q grafana)); se omite la instalación"
        return
    fi

    cat > /etc/yum.repos.d/grafana.repo <<'EOF'
[grafana]
name=grafana
baseurl=https://rpm.grafana.com
repo_gpgcheck=1
enabled=1
gpgcheck=1
gpgkey=https://rpm.grafana.com/gpg.key
sslverify=1
sslcacert=/etc/pki/tls/certs/ca-bundle.crt
EOF
    ok "Repositorio oficial de Grafana agregado"

    rpm --import https://rpm.grafana.com/gpg.key >>"$LOG_FILE" 2>&1
    dnf install -y grafana >>"$LOG_FILE" 2>&1
    ok "Grafana instalado: $(rpm -q grafana)"
}

# ----------------------------- 4. Configuración ------------------------------
configurar_grafana() {
    paso "4/8 Configurando Grafana (puerto, plugin, firewall, servicio)"

    # Puerto HTTP
    if grep -qE '^\s*;?\s*http_port\s*=' "$GRAFANA_INI"; then
        sed -i -E "s/^\s*;?\s*http_port\s*=.*/http_port = ${GRAFANA_PORT}/" "$GRAFANA_INI"
    else
        sed -i "/^\[server\]/a http_port = ${GRAFANA_PORT}" "$GRAFANA_INI"
    fi
    ok "Puerto HTTP configurado: ${GRAFANA_PORT}"

    # Plugin Infinity (lee CSV/JSON desde una URL)
    if [[ -d "/var/lib/grafana/plugins/${PLUGIN_ID}" ]]; then
        ok "Plugin ${PLUGIN_ID} ya instalado"
    else
        if command -v grafana-cli >/dev/null; then
            grafana-cli --homepath "$GRAFANA_HOME" plugins install "$PLUGIN_ID" >>"$LOG_FILE" 2>&1
        else
            grafana cli --homepath "$GRAFANA_HOME" plugins install "$PLUGIN_ID" >>"$LOG_FILE" 2>&1
        fi
        chown -R grafana:grafana /var/lib/grafana/plugins
        ok "Plugin ${PLUGIN_ID} instalado"
    fi

    # Firewall
    if systemctl is-active --quiet firewalld; then
        firewall-cmd --permanent --add-port="${GRAFANA_PORT}/tcp" >>"$LOG_FILE" 2>&1
        firewall-cmd --reload >>"$LOG_FILE" 2>&1
        ok "Puerto ${GRAFANA_PORT}/tcp abierto en firewalld"
    else
        aviso "firewalld no está activo; no se modificó el firewall"
    fi

    # SELinux: solo es necesario si se usa un puerto distinto a 3000
    if [[ "$GRAFANA_PORT" != "3000" ]] && command -v semanage >/dev/null \
       && [[ "$(getenforce 2>/dev/null)" == "Enforcing" ]]; then
        semanage port -a -t http_port_t -p tcp "$GRAFANA_PORT" >>"$LOG_FILE" 2>&1 \
            || semanage port -m -t http_port_t -p tcp "$GRAFANA_PORT" >>"$LOG_FILE" 2>&1 || true
        ok "Puerto ${GRAFANA_PORT} permitido en SELinux"
    fi

    # El primer arranque de Grafana (migraciones de la base de datos) puede
    # superar los 90 s que systemd espera por defecto en una máquina virtual.
    mkdir -p /etc/systemd/system/grafana-server.service.d
    cat > /etc/systemd/system/grafana-server.service.d/10-timeout.conf <<'EOF'
[Service]
TimeoutStartSec=600
EOF
    ok "Tiempo máximo de arranque del servicio ampliado a 10 minutos"

    # grafana-cli se ejecuta como root: devolver la propiedad al usuario grafana
    chown -R grafana:grafana /var/lib/grafana /var/log/grafana

    systemctl daemon-reload
    systemctl enable grafana-server >>"$LOG_FILE" 2>&1
    iniciar_grafana restart
    ok "Servicio grafana-server habilitado e iniciado"
}

# Inicia/reinicia Grafana sin que un timeout de systemd aborte el script y
# espera hasta que la API responda (máximo 10 minutos).
iniciar_grafana() {
    local accion="${1:-restart}" base="http://localhost:${GRAFANA_PORT}" i
    echo "  ... ${accion} de grafana-server (el primer arranque puede tardar varios minutos)"
    systemctl reset-failed grafana-server >/dev/null 2>&1 || true
    systemctl "$accion" grafana-server >>"$LOG_FILE" 2>&1 \
        || aviso "systemctl ${accion} devolvió error; se esperará a que Grafana responda"
    for i in $(seq 1 120); do
        curl -fsS "${base}/api/health" >/dev/null 2>&1 && return 0
        # Si el proceso murió, intentar arrancarlo de nuevo
        local estado
        estado="$(systemctl show -p ActiveState --value grafana-server 2>/dev/null || true)"
        if [[ "$estado" != "active" && "$estado" != "activating" ]]; then
            systemctl reset-failed grafana-server >/dev/null 2>&1 || true
            systemctl start grafana-server >>"$LOG_FILE" 2>&1 || true
        fi
        sleep 5
    done
    error "Grafana no respondió en ${base} tras 10 minutos. Revise: journalctl -u grafana-server -n 80"
}

# ----------------------------- 5. CSV ----------------------------------------
descargar_csv() {
    paso "5/8 Descargando el CSV desde GitHub"
    mkdir -p "$CSV_DIR"
    local tmp
    tmp="$(mktemp)"
    curl -fsSL --retry 3 --max-time 60 "$CSV_URL" -o "$tmp" \
        || error "No se pudo descargar el CSV desde: ${CSV_URL}"

    # Quitar BOM UTF-8 y saltos de línea de Windows (CRLF)
    sed -i '1s/^\xEF\xBB\xBF//; s/\r$//' "$tmp"

    head -n 1 "$tmp" | grep -q 'codigo_indicador' \
        || error "El archivo descargado no tiene el encabezado esperado (¿URL incorrecta?)"
    local filas
    filas=$(( $(wc -l < "$tmp") - 1 ))
    (( filas > 0 )) || error "El CSV no contiene registros"

    install -m 0644 -o root -g grafana "$tmp" "$CSV_FILE"
    rm -f "$tmp"
    ok "CSV guardado en ${CSV_FILE} (${filas} registros)"
}

# ----------------------------- 6. Datasource ---------------------------------
crear_datasource() {
    paso "6/8 Provisionando el datasource Infinity"
    cat > "$PROV_DS" <<EOF
apiVersion: 1
datasources:
  - name: Grupo7 CSV (Infinity)
    type: ${PLUGIN_ID}
    uid: ${DS_UID}
    access: proxy
    isDefault: true
    editable: true
    jsonData:
      allowedHosts:
        - http://localhost:${GRAFANA_PORT}
EOF
    chown root:grafana "$PROV_DS"; chmod 0640 "$PROV_DS"
    ok "Datasource creado: ${PROV_DS}"
}

# ----------------------------- 7. Dashboard ----------------------------------
crear_dashboard() {
    paso "7/8 Creando el dashboard"
    mkdir -p "$DASH_DIR"

    cat > "$PROV_DASH" <<EOF
apiVersion: 1
providers:
  - name: grupo7
    orgId: 1
    folder: Proyecto Grupo 7
    type: file
    disableDeletion: false
    allowUiUpdates: true
    updateIntervalSeconds: 30
    options:
      path: ${DASH_DIR}
EOF
    chown root:grafana "$PROV_DASH"; chmod 0640 "$PROV_DASH"

    local origen="${SCRIPT_DIR}/dashboard/grupo7_dashboard.json"
    if [[ -f "$origen" ]]; then
        cp "$origen" "$DASH_FILE"
        ok "Dashboard tomado de ${origen}"
    else
        curl -fsSL --retry 3 "$DASHBOARD_URL" -o "$DASH_FILE" \
            || error "No se encontró el JSON del dashboard ni se pudo descargar de ${DASHBOARD_URL}"
        ok "Dashboard descargado de ${DASHBOARD_URL}"
    fi
    jq empty "$DASH_FILE" || error "El JSON del dashboard no es válido"

    # Ajustar la URL del CSV si se usa un puerto distinto a 3000
    sed -i "s#http://localhost:3000/public/datos/grupo7.csv#http://localhost:${GRAFANA_PORT}/public/datos/grupo7.csv#g" "$DASH_FILE"
    chown -R grafana:grafana "$DASH_DIR"
    ok "Dashboard provisionado en ${DASH_FILE}"
}

# ----------------------------- 8. Verificación -------------------------------
reiniciar_y_verificar() {
    paso "8/8 Reiniciando Grafana y verificando"
    chown -R grafana:grafana /var/lib/grafana
    iniciar_grafana restart

    local base="http://localhost:${GRAFANA_PORT}"
    ok "Grafana responde en ${base}"

    if [[ -n "$ADMIN_PASSWORD" ]]; then
        grafana-cli --homepath "$GRAFANA_HOME" --config "$GRAFANA_INI" \
            admin reset-admin-password "$ADMIN_PASSWORD" >>"$LOG_FILE" 2>&1 \
            && ok "Contraseña del usuario admin actualizada" \
            || aviso "No se pudo cambiar la contraseña de admin"
    fi

    curl -fsS "${base}/public/datos/grupo7.csv" -o /dev/null \
        && ok "CSV accesible en ${base}/public/datos/grupo7.csv" \
        || aviso "Grafana no está sirviendo el CSV en /public/datos"

    local cred="admin:${ADMIN_PASSWORD:-admin}"
    sleep 3
    if curl -fsS -u "$cred" "${base}/api/datasources/uid/${DS_UID}" >/dev/null 2>&1; then
        ok "Datasource '${DS_UID}' registrado"
    else
        aviso "No se pudo verificar el datasource por API (¿credenciales de admin cambiadas?)"
    fi
    if curl -fsS -u "$cred" "${base}/api/dashboards/uid/${DASH_UID}" >/dev/null 2>&1; then
        ok "Dashboard '${DASH_UID}' registrado"
    else
        aviso "No se pudo verificar el dashboard por API (¿credenciales de admin cambiadas?)"
    fi
}

resumen() {
    local ip
    ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
    echo -e "\n${VERDE}=============================================================${NC}"
    echo -e "${VERDE} Instalación completada${NC}"
    echo -e "  URL Grafana : http://${ip:-localhost}:${GRAFANA_PORT}"
    echo -e "  Dashboard   : http://${ip:-localhost}:${GRAFANA_PORT}/d/${DASH_UID}"
    if [[ -n "$ADMIN_PASSWORD" ]]; then
        echo -e "  Usuario     : admin  (contraseña definida en ADMIN_PASSWORD)"
    else
        echo -e "  Usuario     : admin / admin  (Grafana pedirá cambiarla al ingresar)"
    fi
    echo -e "  Registro    : ${LOG_FILE}"
    echo -e "${VERDE}=============================================================${NC}"
}

main() {
    validar_sistema
    instalar_dependencias
    instalar_grafana
    configurar_grafana
    descargar_csv
    crear_datasource
    crear_dashboard
    reiniciar_y_verificar
    resumen
}

main "$@"
