#!/usr/bin/env bash
# iDempiere 13 - provisionamiento seguro para Ubuntu 24.04 / PostgreSQL local.
# Adaptación del flujo de provision.sh de josianascanio (rama 13/13-x86).
# Revisión 6: instalador reutilizable, importación desde utils, servicio = nombre de instancia.
set -Eeuo pipefail
umask 077
export DEBIAN_FRONTEND=noninteractive

usage() {
  printf '%s\n' 'Uso: sudo bash provision.sh [--check|--ui-test]' \
    'iDempiere 13 para Ubuntu 24.04 amd64, con PostgreSQL local.' \
    '  --check    Revisa el entorno sin instalar ni modificar nada.' \
    '  --ui-test  Prueba whiptail sin aprovisionar el servidor.'
}
case "${1:-}" in
  -h|--help) [[ $# -eq 1 ]] || { usage >&2; exit 2; }; usage; exit 0 ;;
esac
[[ $# -eq 0 || ( $# -eq 1 && ( ${1:-} == --check || ${1:-} == --ui-test ) ) ]] ||
  { usage >&2; exit 2; }
[[ -r /etc/os-release ]] || { echo 'Falta /etc/os-release' >&2; exit 1; }
source /etc/os-release
[[ "${ID:-}:${VERSION_ID:-}:$(uname -m)" == ubuntu:24.04:x86_64 ]] ||
  { echo 'ERROR: esta rama requiere Ubuntu 24.04 x86_64 (amd64).' >&2; exit 1; }
if [[ "${1:-}" == --check ]]; then
  echo 'PRECHECK (solo lectura):'
  for c in bash awk sed find wget unzip whiptail runuser pg_lsclusters pg_ctlcluster psql pg_isready ss systemctl; do
    if command -v "$c" >/dev/null 2>&1; then printf 'OK %s\n' "$c"; else printf 'FALTA %s\n' "$c"; fi
  done
  if command -v pg_lsclusters >/dev/null 2>&1; then pg_lsclusters; fi
  echo 'Precheck terminado: no modifica nada. No sustituye una prueba de instalación.'
  exit 0
fi
[[ $EUID -eq 0 ]] || { echo 'ERROR: ejecutar con sudo bash provision.sh' >&2; exit 1; }
[[ -t 0 && -t 1 ]] || { echo 'ERROR: se requiere una terminal interactiva (TTY).' >&2; exit 1; }

log() { printf '\n==> %s\n' "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }
command -v whiptail >/dev/null || { apt-get update -qq && apt-get install -y whiptail; }
command -v runuser >/dev/null || die 'Falta runuser (util-linux).'
# La UI siempre se muestra en la terminal real. --output-fd 3 reserva el
# descriptor 3 SOLO para el dato ingresado; funciona dentro de $(...).
# Es importante redirigir en este orden: 3>&1 antes de stdout/stderr a /dev/tty.
[[ -r /dev/tty && -w /dev/tty ]] || die 'No hay terminal de control para whiptail.'
msg() { whiptail --title "$1" --msgbox "$2" 20 88 </dev/tty >/dev/tty 2>/dev/tty; }
confirm() { whiptail --title "$1" --yesno "$2" 20 88 </dev/tty >/dev/tty 2>/dev/tty; }
ask() {
  local val
  val=$(whiptail --output-fd 3 --title "$1" --inputbox "$2" 12 85 "$3" \
    3>&1 </dev/tty >/dev/tty 2>/dev/tty) || die "Entrada cancelada: $1"
  printf '%s' "$val"
}
secret() {
  local val
  val=$(whiptail --output-fd 3 --title "$1" --passwordbox "$2" 13 86 \
    3>&1 </dev/tty >/dev/tty 2>/dev/tty) || die "Contraseña cancelada: $1"
  printf '%s' "$val"
}
# Caracteres deliberadamente limitados para no romper propiedades Java, shell o SQL.
check_secret() {
  local name=$1 val=$2
  [[ ${#val} -ge 8 && ${#val} -le 128 && "$val" =~ ^[a-zA-Z0-9_@%+=:,\.\!?-]+$ ]] ||
    die "$name: usa 8-128 caracteres de [a-z A-Z 0-9 _ @ % + = : , . ! ? -]; sin espacios ni comillas."
}
warn_default() {
  local what=$1 default=$2
  if [[ "$default" == yes ]]; then
    confirm 'RIESGO DE SEGURIDAD CRÍTICO' "Has elegido la contraseña PREDETERMINADA para $what.\n\nEs pública y trivial de adivinar incluso en un servidor de pruebas. Esto permite acceso no autorizado, robo de datos y escalada de privilegios.\n\nSe recomienda NO continuar.\n\n¿ACEPTAS EXPRESAMENTE ESTE RIESGO y deseas continuar?" || die "No se aceptó el riesgo para $what"
    echo "ADVERTENCIA: se aceptó explícitamente una contraseña predeterminada para $what" >&2
  fi
}
ask_password() {
  local kind=$1 default=$2 answer p1 p2
  if confirm "Contraseña: $kind" "¿Utilizar la contraseña predeterminada '$default' para $kind?\n\nSelecciona NO para definir una contraseña segura."; then
    warn_default "$kind" yes
    printf '%s' "$default"
    return
  fi
  p1=$(secret "$kind" 'Introduce una contraseña (mínimo 8 caracteres).')
  p2=$(secret "$kind" 'Repite la contraseña.')
  [[ "$p1" == "$p2" ]] || die "Las contraseñas de $kind no coinciden."
  check_secret "$kind" "$p1"
  printf '%s' "$p1"
}

if [[ "${1:-}" == '--ui-test' ]]; then
  UI_TEXT=$(ask 'PRUEBA UI' 'Escribe cualquier texto para verificar la captura.' 'prueba')
  [[ -n "$UI_TEXT" ]] || die 'La caja de texto volvió vacía.'
  UI_SECRET=$(secret 'PRUEBA UI' 'Escribe una contraseña de prueba (no se guarda ni muestra).')
  [[ -n "$UI_SECRET" ]] || die 'La contraseña volvió vacía.'
  unset UI_SECRET
  if confirm 'PRUEBA UI' '¿Se muestran correctamente los botones Sí y No? (Selecciona Sí para terminar.)'; then
    echo 'PRUEBA UI OK: texto, contraseña y confirmación funcionan. No se modificó PostgreSQL ni iDempiere.'
  else
    die 'Prueba UI cancelada; no se modificó nada.'
  fi
  exit 0
fi

FOLDER=$(ask 'Directorio principal' 'Subdirectorio bajo /opt (ejemplo: sistemas). Obligatorio.' '')
PREFIX=$(ask 'Prefijo de instancia' 'Número identificador de la instancia (ejemplo: 01). Obligatorio.' '')
ENVNAME=$(ask 'Nombre de instancia' 'Nombre de entorno (ejemplo: pruebas). Obligatorio.' '')
[[ "$FOLDER" =~ ^[a-zA-Z0-9_-]+$ && "$PREFIX" =~ ^[0-9]{1,3}$ && "$ENVNAME" =~ ^[a-zA-Z0-9_-]+$ ]] || die 'Nombre o carpeta no válida.'
INSTANCE="${PREFIX}_${ENVNAME}"
BASE="/opt/$FOLDER"
HOME_DIR="$BASE/$INSTANCE"
# El nombre del servicio coincide exactamente con el nombre de la carpeta home.
SERVICE_NAME="${INSTANCE}.service"
SERVICE_PATH="/etc/systemd/system/$SERVICE_NAME"
[[ "$HOME_DIR" == /opt/* && "$HOME_DIR" != /opt/ ]] || die 'Ruta incorrecta.'
[[ ! -L "$BASE" ]] || die 'Directorio base simbólico no admitido.'
[[ ! -L "$HOME_DIR" ]] || die 'No se admiten rutas destino simbólicas.'
DB_HOST=127.0.0.1
PG_VERSION=$(ask 'PostgreSQL' 'Versión PostgreSQL para esta instancia (ejemplo: 17). Obligatorio.' '')
DB_PORT=$(ask 'PostgreSQL' 'Puerto de PostgreSQL (ejemplo: 5432). No altera otros clústeres. Obligatorio.' '')
[[ "$PG_VERSION" =~ ^(15|16|17|18)$ && "$DB_PORT" =~ ^[0-9]{4,5}$ ]] || die 'Versión o puerto de PostgreSQL inválido.'
(( 10#$DB_PORT >= 1024 && 10#$DB_PORT <= 65535 )) || die 'Puerto PostgreSQL fuera de rango.'
DB_NAME="$INSTANCE"
# Usar un usuario por instancia evita cambiar roles compartidos.
DB_USER=$(ask 'Rol de la aplicación' 'Usuario PostgreSQL de iDempiere. Normalmente adempiere; un rol distinto puede requerir adaptar los scripts SQL del seed. Obligatorio.' '')
[[ "$DB_USER" =~ ^[a-z_][a-z0-9_]{0,62}$ ]] || die 'Nombre de rol PostgreSQL inválido: usa letras minúsculas, números y guion bajo.'
WEB_PORT=$(ask 'HTTP' 'Puerto HTTP sin privilegios (ejemplo: 8080). Obligatorio.' '')
SSL_PORT=$(ask 'HTTPS' 'Puerto HTTPS sin privilegios (ejemplo: 8443). Obligatorio.' '')
[[ "$WEB_PORT" =~ ^[0-9]{4,5}$ && "$SSL_PORT" =~ ^[0-9]{4,5}$ ]] || die 'Puertos web incorrectos.'
(( 10#$WEB_PORT >= 1024 && 10#$WEB_PORT <= 65535 && 10#$SSL_PORT >= 1024 && 10#$SSL_PORT <= 65535 )) || die 'Puertos web fuera de rango.'
[[ "$WEB_PORT" != "$SSL_PORT" && "$WEB_PORT" != "$DB_PORT" && "$SSL_PORT" != "$DB_PORT" ]] || die 'Los tres puertos deben ser distintos.'
CONSOLE_PORT=$(ask 'Consola OSGi' 'Puerto exclusivo para consola OSGi, solo localhost (ejemplo: 12612). Obligatorio.' '')
[[ "$CONSOLE_PORT" =~ ^[0-9]{4,5}$ ]] || die 'Puerto OSGi incorrecto.'
(( 10#$CONSOLE_PORT >= 1024 && 10#$CONSOLE_PORT <= 65535 )) || die 'Puerto OSGi fuera de rango.'
[[ "$CONSOLE_PORT" != "$DB_PORT" && "$CONSOLE_PORT" != "$WEB_PORT" && "$CONSOLE_PORT" != "$SSL_PORT" ]] || die 'El puerto OSGi debe ser exclusivo.'
# No se puede predecir con certeza qué puertos usará una aplicación detenida; el servicio verifica antes del inicio.

OS_USER=idempiere
OS_PASSWORD_ACTION=keep
if id "$OS_USER" >/dev/null 2>&1; then
  if confirm 'Usuario Linux compartido' "El usuario Linux '$OS_USER' YA EXISTE y puede servir a otras instancias.\n\n¿Quieres CAMBIAR su contraseña de inicio de sesión?\n\nNO = conservarla sin cambios (recomendado)."; then
    OS_PASSWORD_ACTION=set
  fi
else
  OS_PASSWORD_ACTION=set
fi
if [[ "$OS_PASSWORD_ACTION" == set ]]; then OS_PASSWORD=$(ask_password 'usuario Linux idempiere' 'idempiere'); fi

# Elegir credencial actual de postgres (si existente) o cambio explícito.
PG_ADMIN_ACTION=keep
if confirm 'Superusuario PostgreSQL' "¿CAMBIAR la contraseña del rol postgres de PostgreSQL $PG_VERSION?\n\nUn cambio puede afectar otras aplicaciones que utilicen ese rol en el mismo clúster.\n\nNO = usar la contraseña vigente, sin modificarla."; then
  PG_ADMIN_ACTION=set
  PG_ADMIN_PASSWORD=$(ask_password 'postgres (superusuario PostgreSQL)' 'postgres')
else
  PG_ADMIN_PASSWORD=$(secret 'Credencial vigente' 'Introduce la contraseña ACTUAL de postgres (no se modificará).')
  [[ -n "$PG_ADMIN_PASSWORD" ]] || die 'Se necesita la contraseña del administrador para el setup de iDempiere.'
  # La contraseña existente no tiene por qué cumplir la política para contraseñas NUEVAS.
fi
DB_PASSWORD=$(ask_password "rol PostgreSQL $DB_USER" 'adempiere')
KS_PASSWORD=$(ask_password 'keystore TLS' 'myPassword')

msg 'Resumen (sin contraseñas)' "Instancia: $INSTANCE\nDestino: $HOME_DIR\nServicio: $SERVICE_NAME\nPostgreSQL: $PG_VERSION en $DB_HOST:$DB_PORT\nBase: $DB_NAME\nUsuario DB: $DB_USER\nHTTP/HTTPS: $WEB_PORT / $SSL_PORT\nOSGi localhost: $CONSOLE_PORT\nLinux: $OS_USER\nCambio contraseña postgres: $PG_ADMIN_ACTION\n\nNo se borrarán bases, archivos ni clústeres existentes.\nEl destino debe ser nuevo; no se reanuda una instalación parcial."
confirm 'Confirmación final' '¿Continuar con el aprovisionamiento? Se instalarán paquetes si faltan y se crearán los recursos nuevos indicados.' || exit 0

# Esta versión solo hace instalaciones nuevas. No tocar homes parciales.
if [[ -e "$HOME_DIR" || -L "$HOME_DIR" ]]; then
  die "El destino $HOME_DIR ya existe. Para preservar la instalación, renómbralo primero y revisa su contenido."
fi
[[ ! -e "$SERVICE_PATH" ]] || die "Ya existe servicio systemd $SERVICE_NAME."
[[ ! -e "/etc/init.d/$INSTANCE" ]] || die 'Ya existe servicio SysV de esta instancia.'
for p in "$WEB_PORT" "$SSL_PORT" "$CONSOLE_PORT"; do
  if ss -ltnH | awk -v p=":$p" '$4 ~ p"$" {found=1} END {exit !found}'; then
    die "Puerto $p ya está ocupado."
  fi
done

log 'Instalación de dependencias mínimas'
apt-get update -qq
apt-get install -y --no-install-recommends "postgresql-$PG_VERSION" postgresql-client-common openjdk-17-jdk-headless ca-certificates wget unzip fontconfig
command -v pg_lsclusters >/dev/null || die 'Falta postgresql-common.'
[[ -d "/usr/lib/postgresql/$PG_VERSION" ]] || die 'La versión PostgreSQL solicitada no está instalada.'

# No tocar el clúster si ya existe; comprobar puerto configurado sin cambiarlo.
if pg_lsclusters -h | awk -v v="$PG_VERSION" '$1==v && $2=="main" {found=1} END {exit !found}'; then
  EXISTING_PORT=$(pg_lsclusters -h | awk -v v="$PG_VERSION" '$1==v && $2=="main" {print $3}')
  [[ "$EXISTING_PORT" == "$DB_PORT" ]] || die "Cluster $PG_VERSION/main ya existe en puerto $EXISTING_PORT. No se modifica: elige ese puerto o configura uno nuevo manualmente."
else
  if pg_lsclusters -h | awk -v p="$DB_PORT" '$3==p {found=1} END {exit !found}'; then
    die "Ya existe un clúster PostgreSQL usando $DB_PORT."
  fi
  if ss -ltnH | awk -v p=":$DB_PORT" '$4 ~ p"$" {found=1} END {exit !found}'; then
    die "El puerto $DB_PORT está ocupado."
  fi
  log "Creando PostgreSQL $PG_VERSION/main en $DB_PORT"
  pg_createcluster "$PG_VERSION" main --port "$DB_PORT"
fi
if [[ $(pg_lsclusters -h | awk -v v="$PG_VERSION" '$1==v && $2=="main" {print $4}') != online ]]; then
  pg_ctlcluster "$PG_VERSION" main start
fi
pg_isready -q -h "$DB_HOST" -p "$DB_PORT" || die 'PostgreSQL no acepta conexiones TCP.'

# Conservar pg_hba.conf. Insertar reglas específicas ANTES de las generales:
# PostgreSQL usa la primera regla coincidente, por lo que añadir al final no
# garantiza que se apliquen. El bloque administrado es idempotente por instancia.
psql_admin() { runuser -u postgres -- psql -X -v ON_ERROR_STOP=1 -p "$DB_PORT" -d postgres "$@"; }
configure_hba_for_instance() {
  local hba backup marker_start marker_end tmp errors
  hba=$(psql_admin -Atc 'SHOW hba_file;')
  [[ -f "$hba" && ! -L "$hba" ]] || die "Archivo pg_hba.conf inválido o simbólico: $hba"
  [[ "$hba" == "/etc/postgresql/$PG_VERSION/main/pg_hba.conf" ]] ||
    die "Archivo HBA fuera del clúster seleccionado: $hba. Revisar manualmente."

  marker_start="# BEGIN idempiere-provision:$INSTANCE"
  marker_end="# END idempiere-provision:$INSTANCE"
  if grep -Fqx "$marker_start" "$hba"; then
    # Si una ejecución previa insertó el bloque, no lo duplica.
    grep -Fqx "$marker_end" "$hba" || die 'Bloque HBA incompleto; intervención manual requerida.'
    log "Reglas HBA de $INSTANCE ya presentes; no se duplican."
    return 0
  fi
  # No modificar un archivo que ya tenga errores de sintaxis.
  errors=$(psql_admin -Atc "SELECT count(*) FROM pg_hba_file_rules WHERE error IS NOT NULL")
  [[ "$errors" == 0 ]] || die "pg_hba.conf ya presenta $errors errores; revisar antes de modificar."
  backup="${hba}.idempiere-${INSTANCE}.$(date +%Y%m%d%H%M%S).bak"
  cp -p -- "$hba" "$backup"
  tmp=$(mktemp "${hba}.tmp.XXXXXXXX")
  chmod --reference="$hba" "$tmp"
  chown --reference="$hba" "$tmp"
  # Las reglas afectan SOLO al rol específico, por loopback IPv4 y SCRAM.
  # No alteran peer, conexiones remotas, ni roles de otras instancias.
  {
    printf '%s\n' "$marker_start"
    printf 'host    all    %s    127.0.0.1/32    scram-sha-256\n' "$DB_USER"
    printf '%s\n' "$marker_end"
    cat -- "$hba"
  } > "$tmp"
  mv -f -- "$tmp" "$hba"
  errors=$(psql_admin -Atc "SELECT count(*) FROM pg_hba_file_rules WHERE error IS NOT NULL") || errors=1
  if [[ "$errors" != 0 ]]; then
    cp -p -- "$backup" "$hba"
    die "Reglas HBA inválidas: restaurado $hba desde $backup (sin recargar)."
  fi
  if ! pg_ctlcluster "$PG_VERSION" main reload; then
    cp -p -- "$backup" "$hba"
    pg_ctlcluster "$PG_VERSION" main reload || true
    die "Falló recarga HBA: restaurado respaldo $backup"
  fi
  log "HBA actualizado: solo rol $DB_USER, localhost, SCRAM; respaldo: $backup"
}
CURRENT_SQL_PORT=$(psql_admin -Atc 'SHOW port;')
[[ "$CURRENT_SQL_PORT" == "$DB_PORT" ]] || die "Conexión al clúster inesperado: $CURRENT_SQL_PORT"
# Validar primero la contraseña ACTUAL si se va a mantener.
if [[ "$PG_ADMIN_ACTION" == keep ]]; then
  PGPASSWORD="$PG_ADMIN_PASSWORD" psql -X -q -h "$DB_HOST" -p "$DB_PORT" -U postgres -d postgres -v ON_ERROR_STOP=1 -Atc 'SELECT 1' >/dev/null || die 'Contraseña actual de postgres incorrecta o pg_hba.conf incompatible.'
fi
# Preflight: impedir cualquier alteración de roles si la BD ya está creada.
if psql_admin -Atc "SELECT 1 FROM pg_database WHERE datname='$DB_NAME'" | grep -qx 1; then
  die "La base $DB_NAME ya existe en el clúster seleccionado; se rechaza instalación nueva."
fi
if psql_admin -Atc "SELECT 1 FROM pg_roles WHERE rolname='$DB_USER'" | grep -qx 1; then
  die "El rol $DB_USER ya existe en el clúster; elegir otro rol para instalación nueva."
fi
# Crear reglas HBA SOLO después de comprobar que el destino y rol están libres.
configure_hba_for_instance
if [[ "$PG_ADMIN_ACTION" == set ]]; then
  log 'Cambiando contraseña postgres solamente en el clúster seleccionado'
  printf "ALTER ROLE postgres PASSWORD '%s';\n" "$PG_ADMIN_PASSWORD" | psql_admin >/dev/null
fi
# Comprobación de contraseña TCP sin ponerla en la línea de comando.
PGPASSWORD="$PG_ADMIN_PASSWORD" psql -X -q -h "$DB_HOST" -p "$DB_PORT" -U postgres -d postgres -v ON_ERROR_STOP=1 -Atc 'SELECT 1' >/dev/null || die 'Falló la autenticación TCP de postgres. Revisa pg_hba.conf y la contraseña introducida.'

if psql_admin -Atc "SELECT 1 FROM pg_roles WHERE rolname='$DB_USER'" | grep -qx 1; then
  die "El rol PostgreSQL $DB_USER ya existe. Usa un rol único por instancia; no se modifican roles existentes."
else
  printf "CREATE ROLE \"%s\" LOGIN PASSWORD '%s';\n" "$DB_USER" "$DB_PASSWORD" | psql_admin >/dev/null
fi
PGPASSWORD="$DB_PASSWORD" psql -X -q -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d postgres -v ON_ERROR_STOP=1 -Atc 'SELECT 1' >/dev/null || die 'El rol de aplicación no logra autenticarse por TCP.'

if psql_admin -Atc "SELECT 1 FROM pg_database WHERE datname='$DB_NAME'" | grep -qx 1; then
  die "La base '$DB_NAME' ya existe. No se importará ni sobrescribirá automáticamente."
fi

if ! id "$OS_USER" >/dev/null 2>&1; then
  useradd -m -d /home/idempiere -s /bin/bash idempiere
fi
if [[ "$OS_PASSWORD_ACTION" == set ]]; then
  printf '%s:%s\n' "$OS_USER" "$OS_PASSWORD" | chpasswd
fi
# La pertenencia al usuario es por directorio: no cambiar permisos de otros homes.
mkdir -p "$BASE"
[[ ! -L "$BASE" ]] || die 'Directorio base simbólico no admitido.'
# No cambiar dueño o permisos del directorio compartido /opt/$FOLDER.
if [[ -e "$HOME_DIR" ]]; then die 'Destino creado por otro proceso; se detiene.'; fi
mkdir -p "$HOME_DIR"
log 'Descargando artefacto de iDempiere 13'
WORKDIR=$(mktemp -d /tmp/idempiere-provision.XXXXXXXX)
trap '[[ -z "${WORKDIR:-}" ]] || rm -rf -- "$WORKDIR"' EXIT
wget --https-only --max-redirect=10 -O "$WORKDIR/build.zip" 'https://sourceforge.net/projects/idempiere/files/v13/daily-server/idempiereServer13Daily.gtk.linux.x86_64.zip/download'
unzip -tq "$WORKDIR/build.zip" >/dev/null || die 'ZIP incompleto/corrupto. Se aborta.'
(cd "$WORKDIR" && unzip -q build.zip)
SOURCE_DIR="$WORKDIR/idempiere.gtk.linux.x86_64/idempiere-server"
[[ -f "$SOURCE_DIR/silent-setup-alt.sh" ]] || die 'El ZIP no contiene la estructura esperada.'
cp -a "$SOURCE_DIR/." "$HOME_DIR/"
chown -R "$OS_USER:$OS_USER" "$HOME_DIR"
# Nadie salvo el usuario del servicio debe alterar el despliegue; directorios legibles por el propietario.
find "$HOME_DIR" -type d -exec chmod o-rwx {} +
chmod 0750 "$HOME_DIR"

# El template original tiene todas las propiedades usadas por silent-setup.
[[ -f "$HOME_DIR/idempiereEnvTemplate.properties" ]] || die 'No se encontró el template de iDempiere.'
ENV_FILE="$HOME_DIR/idempiereEnv.properties"
cp "$HOME_DIR/idempiereEnvTemplate.properties" "$ENV_FILE"
# Editar claves sin expandir valores arbitrariamente con sed.
set_prop() {
  local k=$1 v=$2 file=$3 tmp
  tmp=$(mktemp "$HOME_DIR/.env.XXXXXXXX")
  awk -v k="$k" -v v="$v" 'BEGIN{found=0} $0 ~ "^[#[:space:]]*"k"=" {if(!found) {print k"="v; found=1}; next} {print} END{if(!found) print k"="v}' "$file" > "$tmp"
  chown "$OS_USER:$OS_USER" "$tmp"
  chmod 0600 "$tmp"
  mv -f "$tmp" "$file"
}
set_prop IDEMPIERE_HOME "$HOME_DIR" "$ENV_FILE"
set_prop JAVA_HOME /usr/lib/jvm/java-17-openjdk-amd64 "$ENV_FILE"
set_prop IDEMPIERE_JAVA_OPTIONS '-Xms512M -Xmx1G' "$ENV_FILE"
set_prop ADEMPIERE_DB_TYPE PostgreSQL "$ENV_FILE"
set_prop ADEMPIERE_DB_PATH postgresql "$ENV_FILE"
set_prop ADEMPIERE_DB_EXISTS N "$ENV_FILE"
set_prop ADEMPIERE_DB_SERVER "$DB_HOST" "$ENV_FILE"
set_prop ADEMPIERE_DB_PORT "$DB_PORT" "$ENV_FILE"
set_prop ADEMPIERE_DB_NAME "$DB_NAME" "$ENV_FILE"
set_prop ADEMPIERE_DB_SYSTEM "$PG_ADMIN_PASSWORD" "$ENV_FILE"
set_prop ADEMPIERE_DB_USER "$DB_USER" "$ENV_FILE"
set_prop ADEMPIERE_DB_PASSWORD "$DB_PASSWORD" "$ENV_FILE"
set_prop ADEMPIERE_APPS_SERVER 0.0.0.0 "$ENV_FILE"
set_prop ADEMPIERE_WEB_ALIAS localhost "$ENV_FILE"
set_prop ADEMPIERE_WEB_PORT "$WEB_PORT" "$ENV_FILE"
set_prop ADEMPIERE_SSL_PORT "$SSL_PORT" "$ENV_FILE"
set_prop ADEMPIERE_KEYSTOREPASS "$KS_PASSWORD" "$ENV_FILE"
# El setup genera el keystore. El template puede traer una ruta inexistente.
set_prop ADEMPIERE_KEYSTORE "$HOME_DIR/keystore/myKeystore" "$ENV_FILE"
chmod 0600 "$ENV_FILE"

run_idempiere() { runuser -u "$OS_USER" -- bash -c 'cd "$1" && shift && exec "$@"' _ "$HOME_DIR" "$@"; }
# Setup e import requieren TTY en varias versiones y deben heredar el entorno configurado.
[[ -x "$HOME_DIR/utils/RUN_ImportIdempiere.sh" || -f "$HOME_DIR/utils/RUN_ImportIdempiere.sh" ]] || die 'Falta RUN_ImportIdempiere.sh.'
[[ -f "$HOME_DIR/utils/RUN_SyncDB.sh" ]] || die 'Falta RUN_SyncDB.sh.'
[[ -f "$HOME_DIR/sign-database-build-alt.sh" ]] || die 'Falta sign-database-build-alt.sh.'

log 'Ejecutando silent-setup como idempiere (NO root)'
run_idempiere /usr/bin/env JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64 sh silent-setup-alt.sh
[[ -s "$HOME_DIR/idempiere.properties" ]] || die 'Silent setup no creó idempiere.properties.'
chmod 0600 "$HOME_DIR/idempiere.properties" "$ENV_FILE"

confirm 'Importación irreversible' "Se importará un seed NUEVO a la base '$DB_NAME' del clúster $PG_VERSION:$DB_PORT.\n\nNo se permite la importación sobre una base preexistente.\n\n¿Continuar?" || die 'Importación cancelada.'
log 'Importando base iDempiere (ejecución con usuario idempiere)'
runuser -u "$OS_USER" -- /usr/bin/env JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64 IDEMPIERE_HOME="$HOME_DIR" bash -c 'cd "$1/utils" || exit 1; exec bash ./RUN_ImportIdempiere.sh' _ "$HOME_DIR"
# Comprobar la creación efectiva; algunos scripts de importación retornan 0 pese a errores internos.
[[ $(psql_admin -Atc "SELECT 1 FROM pg_database WHERE datname='$DB_NAME'") == 1 ]] || die 'La importación no creó la base esperada.'
DB_TABLES=$(PGPASSWORD="$DB_PASSWORD" psql -X -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d "$DB_NAME" -Atc "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='adempiere'" 2>/dev/null) || die 'No puede conectarse al esquema importado con el usuario de aplicación.'
[[ "$DB_TABLES" =~ ^[0-9]+$ ]] && (( DB_TABLES > 0 )) || die 'La BD se creó pero no se detectan tablas en el esquema adempiere.' 
log 'Sincronizando base de datos'
runuser -u "$OS_USER" -- /usr/bin/env JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64 IDEMPIERE_HOME="$HOME_DIR" bash -c 'cd "$1/utils" || exit 1; exec bash ./RUN_SyncDB.sh' _ "$HOME_DIR"
log 'Firmando base'
run_idempiere /usr/bin/env JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64 sh sign-database-build-alt.sh
chmod 0600 "$HOME_DIR/idempiere.properties" "$ENV_FILE"

# Servicio systemd nativo: proceso Java sin privilegios de root.
# SERVICE_NAME y SERVICE_PATH ya fueron fijados antes de modificar el sistema.
[[ ! -e "$SERVICE_PATH" ]] || die "Servicio $SERVICE_NAME ya existe; no se sobreescribe."
[[ -f "$HOME_DIR/idempiere-server.sh" ]] || die "Falta idempiere-server.sh"
SERVICE_GROUP=$(id -gn "$OS_USER")
[[ -x "$HOME_DIR/idempiere-server.sh" ]] || chmod u+x "$HOME_DIR/idempiere-server.sh"
cat > "$SERVICE_PATH" <<EOF
[Unit]
Description=iDempiere 13 - $INSTANCE
After=network-online.target postgresql@${PG_VERSION}-main.service
Wants=network-online.target
Requires=postgresql@${PG_VERSION}-main.service

[Service]
Type=simple
User=$OS_USER
Group=$SERVICE_GROUP
WorkingDirectory=$HOME_DIR
Environment=JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
Environment=IDEMPIERE_HOME=$HOME_DIR
Environment=HOST=localhost
Environment=TELNET_PORT=$CONSOLE_PORT
ExecStartPre=/usr/bin/pg_isready -q -h 127.0.0.1 -p $DB_PORT
ExecStart=/bin/sh $HOME_DIR/idempiere-server.sh
Restart=on-failure
RestartSec=10
UMask=0077
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=full
ProtectHome=read-only
ProtectKernelTunables=true
ProtectControlGroups=true
RestrictSUIDSGID=true
ReadWritePaths=$HOME_DIR
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF
chmod 0644 "$SERVICE_PATH"
if ! systemd-analyze verify "$SERVICE_PATH"; then
  die "Unidad systemd invalida: $SERVICE_PATH. Revisar antes de habilitarla."
fi
systemctl daemon-reload
systemctl enable "$SERVICE_NAME"
if ! systemctl start "$SERVICE_NAME"; then
  echo "Servicio creado, pero NO arrancó. Diagnóstico: journalctl -u $SERVICE_NAME -n 100 --no-pager" >&2
  exit 1
fi
if ! systemctl is-active --quiet "$SERVICE_NAME"; then
  echo "El servicio no permanece activo. Revisar: journalctl -u $SERVICE_NAME -n 100 --no-pager" >&2
  exit 1
fi
log 'Instalación completada (servicio activo; revisar disponibilidad HTTP)' 
echo "Servicio: $SERVICE_NAME"
echo "Instancia: $HOME_DIR"
echo "Web: http://localhost:$WEB_PORT/webui/"
echo "Consulta: systemctl status $SERVICE_NAME --no-pager"
echo 'Seguridad: cambiar también las contraseñas de las cuentas predeterminadas dentro de iDempiere; revisar HTTPS, firewall y backup.'
