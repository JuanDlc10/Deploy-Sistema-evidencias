#!/bin/bash

set -e

# ==========================================================
# CONFIGURACIÓN DEL PROYECTO
# ==========================================================

REPO_URL="https://github.com/ezekingzote/sistema-evidencias.git"
BRANCH="CambiosEvidencias"

APP_NAME="sistema-evidencias"
APP_DIR="/var/www/sistema-evidencias"

DEFAULT_APP_URL="http://localhost"
DEFAULT_DB_DATABASE="sistema_evidencias"
DEFAULT_DB_USERNAME="root"
DEFAULT_DB_PASSWORD=""

# ==========================================================
# CONFIGURACIÓN LAMP / APACHE
# ==========================================================

APACHE_SERVICE="apache2"
WEB_USER="www-data"
WEB_GROUP="www-data"

PHP_BIN="php"
COMPOSER_BIN="composer"

# Primera clonación
RUN_MIGRATIONS_FIRST_CLONE=true
RUN_SEEDERS_FIRST_CLONE=true

# Actualizaciones por commits
RUN_MIGRATIONS_ON_DB_CHANGES=true
RUN_SEEDERS_ON_DB_CHANGES=true

# ==========================================================
# MODO FORCE
# ==========================================================

FORCE_DEPLOY=false

if [ "$1" = "--force" ]; then
    FORCE_DEPLOY=true
fi

# ==========================================================
# USUARIO QUE EJECUTA EL DEPLOY
# ==========================================================

DEPLOY_USER="${SUDO_USER:-$USER}"
DEPLOY_GROUP="$(id -gn "$DEPLOY_USER")"

export COMPOSER_ALLOW_SUPERUSER=1

# ==========================================================
# FUNCIONES GENERALES
# ==========================================================

log() {
    echo ""
    echo "=========================================================="
    echo "$1"
    echo "=========================================================="
}

fail() {
    echo ""
    echo "ERROR: $1"
    echo ""
    exit 1
}

check_command() {
    command -v "$1" >/dev/null 2>&1 || fail "No se encontró el comando: $1"
}

# ==========================================================
# APACHE
# ==========================================================

detect_apache_service() {
    if systemctl list-unit-files | grep -q "^$APACHE_SERVICE.service"; then
        return
    fi

    if systemctl list-unit-files | grep -q "^apache2.service"; then
        APACHE_SERVICE="apache2"
        WEB_USER="www-data"
        WEB_GROUP="www-data"
        return
    fi

    if systemctl list-unit-files | grep -q "^httpd.service"; then
        APACHE_SERVICE="httpd"
        WEB_USER="http"
        WEB_GROUP="http"
        return
    fi

    fail "No se encontró Apache. Revisa si tu servicio es apache2 o httpd."
}

apache_config_test() {
    if command -v apache2ctl >/dev/null 2>&1; then
        sudo apache2ctl configtest
    elif command -v apachectl >/dev/null 2>&1; then
        sudo apachectl configtest
    else
        echo "Aviso: no se encontró apachectl/apache2ctl para validar Apache."
    fi
}

restart_apache() {
    log "Levantando/Reiniciando Apache"

    detect_apache_service
    apache_config_test

    sudo systemctl restart "$APACHE_SERVICE"
    sudo systemctl enable "$APACHE_SERVICE" >/dev/null 2>&1 || true

    echo "Apache reiniciado correctamente: $APACHE_SERVICE"
}

# ==========================================================
# MANEJO DE .env
# ==========================================================

strip_env_quotes() {
    local value="$1"

    value="${value%\"}"
    value="${value#\"}"
    value="${value%\'}"
    value="${value#\'}"

    echo "$value"
}

get_env_value() {
    local key="$1"

    if [ -f ".env" ] && grep -q "^${key}=" .env; then
        local value
        value=$(grep "^${key}=" .env | head -n 1 | cut -d '=' -f2-)
        strip_env_quotes "$value"
    else
        echo ""
    fi
}

quote_env_value() {
    local value="$1"

    value="${value//\\/\\\\}"
    value="${value//\"/\\\"}"

    echo "\"$value\""
}

set_env_value() {
    local key="$1"
    local value="$2"

    if grep -q "^${key}=" .env; then
        awk -v key="$key" -v value="$value" '
            BEGIN { FS="=" }
            $1 == key { print key "=" value; next }
            { print }
        ' .env > .env.tmp && mv .env.tmp .env
    else
        echo "${key}=${value}" >> .env
    fi
}

ask_env_values_for_new_env() {
    echo ""
    echo "Configura los datos iniciales del .env."
    echo "Puedes presionar ENTER para usar el valor por defecto."
    echo ""

    read -rp "APP_URL [$DEFAULT_APP_URL]: " INPUT_APP_URL
    ENV_APP_URL="${INPUT_APP_URL:-$DEFAULT_APP_URL}"

    read -rp "DB_DATABASE [$DEFAULT_DB_DATABASE]: " INPUT_DB_DATABASE
    ENV_DB_DATABASE="${INPUT_DB_DATABASE:-$DEFAULT_DB_DATABASE}"

    read -rp "DB_USERNAME [$DEFAULT_DB_USERNAME]: " INPUT_DB_USERNAME
    ENV_DB_USERNAME="${INPUT_DB_USERNAME:-$DEFAULT_DB_USERNAME}"

    read -rsp "DB_PASSWORD [puede quedar vacío]: " INPUT_DB_PASSWORD
    echo ""
    ENV_DB_PASSWORD="${INPUT_DB_PASSWORD:-$DEFAULT_DB_PASSWORD}"
}

ask_env_values_for_existing_env() {
    local CURRENT_APP_URL
    local CURRENT_DB_DATABASE
    local CURRENT_DB_USERNAME
    local CURRENT_DB_PASSWORD

    CURRENT_APP_URL=$(get_env_value "APP_URL")
    CURRENT_DB_DATABASE=$(get_env_value "DB_DATABASE")
    CURRENT_DB_USERNAME=$(get_env_value "DB_USERNAME")
    CURRENT_DB_PASSWORD=$(get_env_value "DB_PASSWORD")

    CURRENT_APP_URL="${CURRENT_APP_URL:-$DEFAULT_APP_URL}"
    CURRENT_DB_DATABASE="${CURRENT_DB_DATABASE:-$DEFAULT_DB_DATABASE}"
    CURRENT_DB_USERNAME="${CURRENT_DB_USERNAME:-$DEFAULT_DB_USERNAME}"

    echo ""
    echo "El archivo .env ya existe."
    read -rp "¿Quieres actualizar APP_URL y datos de base de datos? [s/N]: " UPDATE_ENV

    case "$UPDATE_ENV" in
        s|S|si|SI|sí|SÍ)
            echo ""
            echo "Presiona ENTER para conservar el valor actual."
            echo ""

            read -rp "APP_URL [$CURRENT_APP_URL]: " INPUT_APP_URL
            ENV_APP_URL="${INPUT_APP_URL:-$CURRENT_APP_URL}"

            read -rp "DB_DATABASE [$CURRENT_DB_DATABASE]: " INPUT_DB_DATABASE
            ENV_DB_DATABASE="${INPUT_DB_DATABASE:-$CURRENT_DB_DATABASE}"

            read -rp "DB_USERNAME [$CURRENT_DB_USERNAME]: " INPUT_DB_USERNAME
            ENV_DB_USERNAME="${INPUT_DB_USERNAME:-$CURRENT_DB_USERNAME}"

            read -rsp "DB_PASSWORD [ENTER para conservar la actual]: " INPUT_DB_PASSWORD
            echo ""

            if [ -z "$INPUT_DB_PASSWORD" ]; then
                ENV_DB_PASSWORD="$CURRENT_DB_PASSWORD"
            else
                ENV_DB_PASSWORD="$INPUT_DB_PASSWORD"
            fi

            APPLY_ENV_UPDATE=true
            ;;
        *)
            APPLY_ENV_UPDATE=false
            ;;
    esac
}

apply_env_values() {
    set_env_value "APP_NAME" "$(quote_env_value "$APP_NAME")"
    set_env_value "APP_ENV" "production"
    set_env_value "APP_DEBUG" "false"
    set_env_value "APP_URL" "$(quote_env_value "$ENV_APP_URL")"

    set_env_value "DB_CONNECTION" "mysql"
    set_env_value "DB_HOST" "127.0.0.1"
    set_env_value "DB_PORT" "3306"
    set_env_value "DB_DATABASE" "$(quote_env_value "$ENV_DB_DATABASE")"
    set_env_value "DB_USERNAME" "$(quote_env_value "$ENV_DB_USERNAME")"
    set_env_value "DB_PASSWORD" "$(quote_env_value "$ENV_DB_PASSWORD")"

    echo ""
    echo "Datos aplicados en .env:"
    echo "APP_URL=$ENV_APP_URL"
    echo "DB_DATABASE=$ENV_DB_DATABASE"
    echo "DB_USERNAME=$ENV_DB_USERNAME"
    echo "DB_PASSWORD=********"
}

prepare_env() {
    log "Preparando archivo .env"

    cd "$APP_DIR"

    if [ ! -f ".env" ]; then
        if [ -f ".env.example" ]; then
            cp .env.example .env

            ask_env_values_for_new_env
            apply_env_values

            echo "Archivo .env creado desde .env.example."
        else
            fail "No existe .env ni .env.example."
        fi
    else
        APPLY_ENV_UPDATE=false
        ask_env_values_for_existing_env

        if [ "$APPLY_ENV_UPDATE" = true ]; then
            apply_env_values
        else
            echo "No se modificó el archivo .env."
        fi
    fi
}

# ==========================================================
# PERMISOS
# ==========================================================

fix_permissions() {
    log "Asignando permisos"

    sudo chown -R "$DEPLOY_USER:$DEPLOY_GROUP" "$APP_DIR"

    sudo chown -R "$WEB_USER:$WEB_GROUP" "$APP_DIR/storage"
    sudo chown -R "$WEB_USER:$WEB_GROUP" "$APP_DIR/bootstrap/cache"

    sudo chmod -R 775 "$APP_DIR/storage"
    sudo chmod -R 775 "$APP_DIR/bootstrap/cache"

    echo "Permisos aplicados correctamente."
}

# ==========================================================
# DEPENDENCIAS PHP
# ==========================================================

install_dependencies() {
    log "Instalando dependencias PHP con Composer"

    cd "$APP_DIR"

    echo "Instalando dependencias Composer..."
    $COMPOSER_BIN install --no-dev --prefer-dist --optimize-autoloader

    echo "No se ejecuta npm install."
    echo "No se ejecuta npm run build."
    echo "Vite está omitido en este deploy."
}

# ==========================================================
# DETECTAR CAMBIOS EN BASE DE DATOS
# ==========================================================

detect_database_changes() {
    local FROM_COMMIT="$1"
    local TO_COMMIT="$2"

    MIGRATIONS_CHANGED=false
    SEEDERS_CHANGED=false
    DATABASE_CHANGED=false

    CHANGED_FILES=$(git diff --name-only "$FROM_COMMIT" "$TO_COMMIT")

    echo ""
    echo "Archivos modificados entre commits:"
    echo "----------------------------------------------------------"

    if [ -z "$CHANGED_FILES" ]; then
        echo "No se detectaron archivos modificados."
    else
        echo "$CHANGED_FILES"
    fi

    echo "----------------------------------------------------------"

    if echo "$CHANGED_FILES" | grep -qE '^database/migrations/'; then
        MIGRATIONS_CHANGED=true
        DATABASE_CHANGED=true
    fi

    if echo "$CHANGED_FILES" | grep -qE '^database/seeders/'; then
        SEEDERS_CHANGED=true
        DATABASE_CHANGED=true
    fi

    if echo "$CHANGED_FILES" | grep -qE '^database/'; then
        DATABASE_CHANGED=true
    fi

    echo ""
    echo "Cambios de base de datos detectados:"
    echo "DATABASE_CHANGED=$DATABASE_CHANGED"
    echo "MIGRATIONS_CHANGED=$MIGRATIONS_CHANGED"
    echo "SEEDERS_CHANGED=$SEEDERS_CHANGED"
}

# ==========================================================
# COMANDOS LARAVEL
# ==========================================================

run_laravel_commands() {
    local RUN_MIGRATIONS_NOW="$1"
    local RUN_SEEDERS_NOW="$2"

    log "Ejecutando comandos Laravel"

    cd "$APP_DIR"

    if [ ! -f ".env" ]; then
        fail "No existe archivo .env."
    fi

    APP_KEY_VALUE=$(grep '^APP_KEY=' .env | cut -d '=' -f2-)

    if [ -z "$APP_KEY_VALUE" ]; then
        echo "Generando APP_KEY..."
        $PHP_BIN artisan key:generate --force
    else
        echo "APP_KEY ya existe."
    fi

    echo "Limpiando cachés anteriores..."
    $PHP_BIN artisan config:clear || true
    $PHP_BIN artisan view:clear || true
    $PHP_BIN artisan cache:clear || true

    if [ "$RUN_MIGRATIONS_NOW" = true ]; then
        echo "Ejecutando migraciones porque hubo cambios en database/migrations o es primera instalación..."
        $PHP_BIN artisan migrate --force
    else
        echo "Migraciones omitidas. No hubo cambios en database/migrations."
    fi

    if [ "$RUN_SEEDERS_NOW" = true ]; then
        echo "Ejecutando seeders porque hubo cambios en database/seeders o es primera instalación..."
        $PHP_BIN artisan db:seed --force
    else
        echo "Seeders omitidos. No hubo cambios en database/seeders."
    fi

    echo "Creando enlace simbólico de storage..."
    $PHP_BIN artisan storage:link || true

    echo "Cacheando configuración..."
    $PHP_BIN artisan config:cache

    echo "Cacheando vistas..."
    $PHP_BIN artisan view:cache

    # No se ejecuta route:cache ni optimize
    # para evitar problemas si existen rutas con Closure.
}

# ==========================================================
# DEPLOY GENERAL
# ==========================================================

deploy_laravel() {
    local RUN_MIGRATIONS_NOW="$1"
    local RUN_SEEDERS_NOW="$2"

    prepare_env
    install_dependencies
    run_laravel_commands "$RUN_MIGRATIONS_NOW" "$RUN_SEEDERS_NOW"
    fix_permissions
    restart_apache

    echo ""
    echo "Deploy terminado correctamente."
}

# ==========================================================
# VALIDACIONES INICIALES
# ==========================================================

log "Validando herramientas necesarias"

check_command git
check_command "$PHP_BIN"
check_command "$COMPOSER_BIN"

detect_apache_service

echo "Git encontrado."
echo "PHP encontrado."
echo "Composer encontrado."
echo "Apache detectado: $APACHE_SERVICE"
echo "Usuario web: $WEB_USER:$WEB_GROUP"

if [ "$FORCE_DEPLOY" = true ]; then
    echo "Modo forzado activo."
    echo "Se ejecutará deploy sin migraciones ni seeders."
fi

# ==========================================================
# PRIMERA EJECUCIÓN: CLONAR REPOSITORIO
# ==========================================================

if [ -d "$APP_DIR" ] && [ ! -d "$APP_DIR/.git" ]; then
    log "La carpeta del proyecto existe, pero no es un repositorio Git"

    BACKUP_DIR="${APP_DIR}.backup.$(date +%Y%m%d%H%M%S)"

    echo "Se moverá la carpeta actual a:"
    echo "$BACKUP_DIR"

    sudo mv "$APP_DIR" "$BACKUP_DIR"
fi

if [ ! -d "$APP_DIR" ]; then
    log "Primera ejecución: clonando repositorio"

    sudo mkdir -p "$(dirname "$APP_DIR")"
    sudo chown -R "$DEPLOY_USER:$DEPLOY_GROUP" "$(dirname "$APP_DIR")"

    git clone -b "$BRANCH" "$REPO_URL" "$APP_DIR"

    git config --global --add safe.directory "$APP_DIR" || true

    deploy_laravel "$RUN_MIGRATIONS_FIRST_CLONE" "$RUN_SEEDERS_FIRST_CLONE"

    exit 0
fi

if [ ! -d "$APP_DIR/.git" ]; then
    fail "La carpeta $APP_DIR ya existe, pero no es un repositorio Git."
fi

# ==========================================================
# SIGUIENTES EJECUCIONES: VERIFICAR COMMITS
# ==========================================================

log "Verificando cambios en GitHub"

cd "$APP_DIR"

git config --global --add safe.directory "$APP_DIR" || true

git fetch --prune origin "$BRANCH"

if git show-ref --verify --quiet "refs/heads/$BRANCH"; then
    git checkout "$BRANCH"
else
    git checkout -B "$BRANCH" "origin/$BRANCH"
fi

LOCAL_COMMIT=$(git rev-parse HEAD)
REMOTE_COMMIT=$(git rev-parse "origin/$BRANCH")

echo "Rama usada:    $BRANCH"
echo "Commit local:  $LOCAL_COMMIT"
echo "Commit remoto: $REMOTE_COMMIT"

if [ "$LOCAL_COMMIT" = "$REMOTE_COMMIT" ]; then
    log "No hay commits nuevos"

    if [ "$FORCE_DEPLOY" = true ]; then
        echo "No hay commits nuevos, pero --force está activo."
        echo "Se ejecutará Composer, cachés, permisos y reinicio de Apache."
        echo "No se ejecutarán migraciones ni seeders."
        deploy_laravel false false
        exit 0
    fi

    echo "No se descargaron cambios."
    restart_apache

    echo ""
    echo "Servidor levantado/reiniciado correctamente."
    exit 0
fi

# ==========================================================
# HAY CAMBIOS: DETECTAR CAMBIOS Y DESPLEGAR
# ==========================================================

log "Hay commits nuevos. Analizando archivos modificados"

detect_database_changes "$LOCAL_COMMIT" "$REMOTE_COMMIT"

RUN_MIGRATIONS_NOW=false
RUN_SEEDERS_NOW=false

if [ "$RUN_MIGRATIONS_ON_DB_CHANGES" = true ] && [ "$MIGRATIONS_CHANGED" = true ]; then
    RUN_MIGRATIONS_NOW=true
fi

if [ "$RUN_SEEDERS_ON_DB_CHANGES" = true ] && [ "$SEEDERS_CHANGED" = true ]; then
    RUN_SEEDERS_NOW=true
fi

log "Actualizando proyecto"

git reset --hard "origin/$BRANCH"

deploy_laravel "$RUN_MIGRATIONS_NOW" "$RUN_SEEDERS_NOW"
