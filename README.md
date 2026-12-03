# Proyecto Grupo 7 – Dashboard socioeconómico con Rocky Linux y Grafana

Un único script instala Grafana en Rocky Linux, lo configura, descarga el CSV de estadísticas desde GitHub y crea el dashboard automáticamente.

## Estructura del repositorio

```
proyecto_grafana/
├── instalar_dashboard_grafana.sh      # Script de automatización
├── dashboard/grupo7_dashboard.json    # Modelo del dashboard (uid: grupo7-centroamerica)
├── datos/Grupo7_Estadisticas_1980_2025_COMPLETO.csv
└── README.md
```

## Repositorio

Repositorio público: https://github.com/JosueRamirez1116/grupo7-grafana-dashboard

El script ya tiene configurada la variable `REPO_RAW` con la ruta "raw" del repositorio (si se usa un fork, cámbiela):
   ```bash
   REPO_RAW="https://raw.githubusercontent.com/JosueRamirez1116/grupo7-grafana-dashboard/main"
   ```
   A partir de ella se construyen `CSV_URL` y `DASHBOARD_URL`.

## Ejecución (Rocky Linux 8/9)

```bash
# Opción A: clonar el repositorio y ejecutar (recomendada)
sudo dnf install -y git
git clone https://github.com/JosueRamirez1116/grupo7-grafana-dashboard.git
cd grupo7-grafana-dashboard
sudo bash instalar_dashboard_grafana.sh

# Opción B: sin clonar (descarga el JSON del dashboard desde GitHub)
curl -fsSLO https://raw.githubusercontent.com/JosueRamirez1116/grupo7-grafana-dashboard/main/instalar_dashboard_grafana.sh
sudo bash instalar_dashboard_grafana.sh

# Opción C: definir variables al vuelo
sudo REPO_RAW="https://raw.githubusercontent.com/JosueRamirez1116/grupo7-grafana-dashboard/main" \
     ADMIN_PASSWORD="ClaveSegura123" bash instalar_dashboard_grafana.sh
```

| Variable         | Por defecto                          | Descripción                                   |
|------------------|--------------------------------------|-----------------------------------------------|
| `REPO_RAW`       | `https://raw.githubusercontent.com/JosueRamirez1116/grupo7-grafana-dashboard/main` | Base "raw" del repositorio       |
| `CSV_URL`        | `$REPO_RAW/datos/Grupo7_...csv`      | URL del CSV                                   |
| `DASHBOARD_URL`  | `$REPO_RAW/dashboard/grupo7_dashboard.json` | Solo si el JSON no está junto al script |
| `GRAFANA_PORT`   | `3000`                               | Puerto web                                    |
| `ADMIN_PASSWORD` | *(vacío)*                            | Si se define, cambia la clave de `admin`      |

Al terminar, abra `http://<IP-del-servidor>:3000/d/grupo7-centroamerica` (usuario `admin`).

## ¿Qué hace el script?

| Paso | Acción |
|------|--------|
| 1 | Verifica root, sistema Rocky/RHEL y conexión a Internet |
| 2 | Instala `jq` y certificados |
| 3 | Agrega el repositorio oficial `rpm.grafana.com` e instala Grafana OSS |
| 4 | Configura el puerto, instala el plugin **Infinity**, abre el puerto en firewalld y habilita `grafana-server` |
| 5 | Descarga el CSV de GitHub, quita BOM/CRLF, valida encabezado y lo guarda en `/usr/share/grafana/public/datos/grupo7.csv` (Grafana lo sirve en `/public/datos/grupo7.csv`) |
| 6 | Provisiona el datasource Infinity (`uid: grupo7-csv`) |
| 7 | Provisiona el dashboard en la carpeta "Proyecto Grupo 7" |
| 8 | Reinicia Grafana, espera `/api/health` y verifica datasource y dashboard por API |

El script es idempotente: se puede volver a ejecutar para actualizar el CSV o el dashboard. Registro: `/var/log/grupo7_grafana.log`.

## Contenido del dashboard

- **Resumen Honduras**: PIB, IDH, % usuarios de Internet, % acceso a electricidad (último dato).
- **Económico**: PIB Honduras vs EE. UU. (escala log), composición del PIB por sector (barras apiladas y dona del último año), exportaciones vs importaciones, balanza comercial.
- **Desarrollo y demografía**: evolución del IDH con bandas de clasificación, población por departamento (barras y tabla, EPHPM 2023).
- **Infraestructura y servicios**: electricidad total/urbana/rural, penetración de Internet, gasto público en salud (% PIB), índice de cobertura universal de salud.

## Solución de problemas

| Síntoma | Solución |
|---------|----------|
| Paneles "No data" | Verifique `curl http://localhost:3000/public/datos/grupo7.csv`; vuelva a ejecutar el script |
| No abre desde otra PC | `sudo firewall-cmd --list-ports` debe mostrar `3000/tcp` |
| Grafana no inicia | `sudo journalctl -u grafana-server -n 50` |
| Error al descargar CSV | Revise que `REPO_RAW`/`CSV_URL` apunten a la URL **raw** y el repo sea público |
| `$'\r': command not found` | El script se guardó con CRLF: `sed -i 's/\r$//' instalar_dashboard_grafana.sh` |
