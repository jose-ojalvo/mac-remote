#!/bin/bash
# Deja Mac Remote listo para probar de verdad:
#   1. Despliega el servidor de enlace en Cloudflare (plan gratuito) y lo prueba ya desplegado.
#   2. Compila el agente apuntando a ese servidor, lo instala en /Applications y lo abre.
#   3. Compila la app del iPhone y la instala en el iPhone conectado.
#
# Se puede repetir sin miedo. Pasos sueltos: scripts/deploy.sh server | mac | iphone
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
LOCAL=Config/Local.xcconfig
AGENT_ID=com.joseojalvo.macremote.agent
APP_DEST="/Applications/Mac Remote.app"
STEP=${1:-all}

say()  { printf '\n\033[1m▸ %s\033[0m\n' "$*"; }
fail() { printf '\n\033[31m✗ %s\033[0m\n' "$*" >&2; exit 1; }

# Ajuste de Local.xcconfig (fuera de git): cambia o añade una línea CLAVE = valor.
set_local() {
    touch "$LOCAL"
    grep -v "^$1 *=" "$LOCAL" > "$LOCAL.tmp" || true
    echo "$1 = $2" >> "$LOCAL.tmp"
    mv "$LOCAL.tmp" "$LOCAL"
}

server_host() { sed -n 's/^MACREMOTE_SERVER_HOST *= *//p' "$LOCAL" 2>/dev/null | tail -1; }

deploy_server() {
    say "Servidor de enlace (Cloudflare)"
    cd signaling
    [ -d node_modules ] || npm install --silent
    if ! npx wrangler whoami 2>&1 | grep -q "associated with the email\|You are logged in"; then
        fail "No has iniciado sesión en Cloudflare. Ejecuta una vez:  cd signaling && npx wrangler login   y vuelve a lanzar este script."
    fi
    npm run --silent typecheck
    # Con terminal de verdad (script) por si wrangler pregunta algo, p. ej. el subdominio
    # workers.dev la primera vez; la salida queda también en el log para sacar la URL.
    local log="$ROOT/build/deploy.log"
    mkdir -p "$ROOT/build"
    script -q "$log" npx wrangler deploy || fail "El despliegue falló (detalle en build/deploy.log)."
    local url
    url=$(tr -d '\r' < "$log" | grep -oE 'https://[a-z0-9.-]+\.workers\.dev' | head -1)
    [ -n "$url" ] || fail "No encontré la URL *.workers.dev en la salida de wrangler."
    cd "$ROOT"
    set_local MACREMOTE_SERVER_HOST "${url#https://}"
    say "Probando el servidor desplegado: $url"
    (cd signaling && SIGNALING_URL="$url" npm test 2>&1 | tail -12)
}

install_mac() {
    local host; host=$(server_host)
    [ -n "$host" ] || fail "Falta el servidor. Ejecuta primero: scripts/deploy.sh server"
    say "Agente del Mac → https://$host"
    xcodegen generate --quiet
    # Firma con el equipo de Local.xcconfig: con runtime endurecido, macOS solo carga
    # WebRTC.framework si va firmado por el mismo equipo que la app (con firma ad hoc no arranca).
    local log=build/mac-build.log
    if ! xcodebuild -project MacRemote.xcodeproj -scheme MacRemoteAgent -configuration Release \
        -derivedDataPath build/release -allowProvisioningUpdates build >"$log" 2>&1; then
        grep -E "error:" "$log" | head -5
        fail "No compiló el agente (detalle en $log). ¿Tiene Xcode tu Apple ID en Ajustes → Cuentas?"
    fi
    local built="build/release/Build/Products/Release/Mac Remote.app"
    [ -d "$built" ] || fail "No encuentro $built"
    osascript -e "tell application id \"$AGENT_ID\" to quit" 2>/dev/null || true
    pkill -f "Mac Remote.app/Contents/MacOS" 2>/dev/null || true
    sleep 1
    rm -rf "$APP_DEST"
    cp -R "$built" "$APP_DEST"
    # Si quedó guardado otro servidor en ajustes (pruebas locales), manda el desplegado.
    defaults write "$AGENT_ID" signalingServer "https://$host"
    codesign --verify --deep --strict "$APP_DEST" || fail "La firma del agente no es válida."
    open "$APP_DEST"
    sleep 3
    pgrep -f "Mac Remote.app/Contents/MacOS" >/dev/null \
        || fail "El agente se cerró al arrancar. Mira ~/Library/Logs/DiagnosticReports/Mac Remote-*.ips"
    echo "Instalado en $APP_DEST y en marcha (icono en la barra de menús)."
}

install_iphone() {
    say "App del iPhone"
    local device
    device=$(xcrun devicectl list devices 2>/dev/null | awk '/physical/ && /available|connected/ {for(i=1;i<=NF;i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{16}$/) print $i}' | head -1)
    [ -n "$device" ] || fail "No veo ningún iPhone. Conéctalo por cable (o en la misma wifi), desbloquéalo y acepta «Confiar»."
    xcodegen generate --quiet
    local log=build/iphone-build.log
    if ! xcodebuild -project MacRemote.xcodeproj -scheme MacRemote -configuration Release \
        -destination "id=$device" -derivedDataPath build/device -allowProvisioningUpdates build >"$log" 2>&1; then
        if grep -q "No Accounts" "$log"; then
            fail "Xcode no tiene tu Apple ID. Abre Xcode → Ajustes → Cuentas → «+» → Apple ID, y vuelve a lanzar: scripts/deploy.sh iphone"
        fi
        grep -E "error:" "$log" | head -5
        fail "No compiló la app del iPhone (detalle en $log)."
    fi
    local app="build/device/Build/Products/Release-iphoneos/Mac Remote.app"
    xcrun devicectl device install app --device "$device" "$app" >/dev/null
    echo "Instalada en el iPhone."
    if ! xcrun devicectl device process launch --device "$device" com.joseojalvo.macremote.ios >/dev/null 2>&1; then
        echo "No pude abrirla: en el iPhone ve a Ajustes → General → VPN y gestión de dispositivos → tu Apple ID → Confiar, y ábrela a mano."
    fi
    echo "Con la cuenta gratuita de Apple la app caduca a los 7 días: vuelve a lanzar «scripts/deploy.sh iphone»."
}

case "$STEP" in
    server) deploy_server ;;
    mac)    install_mac ;;
    iphone) install_iphone ;;
    all)    deploy_server; install_mac; install_iphone ;;
    *)      fail "Uso: scripts/deploy.sh [server|mac|iphone]" ;;
esac
say "Hecho"
