#!/bin/zsh
# Ejecuta todas las pruebas automáticas, de una en una (en un Mac de 16 GB no conviene
# solapar compilaciones y simuladores).
#
#   scripts/test-all.sh            # todo
#   scripts/test-all.sh server unit e2e ui   # solo lo que digas
#
# Capas:
#   server  servidor de enlace (Node, contra wrangler dev)
#   unit    RemoteKit: protocolo, firmas, invitaciones, cliente de control y WebRTC en local
#   e2e     agente real del Mac (modo de pruebas) + servidor local + iPhone de pruebas en Swift
#   ui      app del iPhone en el simulador contra ese mismo agente
#
# Variables: MACREMOTE_SIMULATOR (por defecto "iPhone 16"), E2E_FILTER y UI_FILTER (una sola prueba).
set -euo pipefail

ROOT=${0:A:h:h}
STEPS=("$@")
(( ${#STEPS} )) || STEPS=(server unit e2e ui)
for step in $STEPS; do
  [[ $step == (server|unit|e2e|ui) ]] || { print "Capa desconocida: $step (usa server, unit, e2e o ui)"; exit 2 }
done
RAN=0
SIMULATOR=${MACREMOTE_SIMULATOR:-iPhone 16}
PORT=8788
SERVER="http://127.0.0.1:$PORT"
WORK=$(mktemp -d -t macremote-tests)
AGENT_HOME="$WORK/agent"
DERIVED="$ROOT/build/DerivedData"
SIGNING=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=)
AGENT_PID=""
WRANGLER_PID=""
FAILED=()

say() { print -P "\n%F{blue}== $1%f" }

cleanup() {
  [[ -n $AGENT_PID ]] && kill $AGENT_PID 2>/dev/null || true
  [[ -n $WRANGLER_PID ]] && kill -- -$WRANGLER_PID 2>/dev/null || true
  pkill -f "sleep 3[12]\.25" 2>/dev/null || true
}
trap cleanup EXIT

wants() { (( ${STEPS[(Ie)$1]} )) }

run_step() {
  local name=$1; shift
  RAN=$((RAN + 1))
  if "$@"; then
    print -P "%F{green}✔ $name%f"
  else
    print -P "%F{red}✘ $name%f"
    FAILED+=$name
  fi
}

start_backend() {
  [[ -n $AGENT_PID ]] && return 0
  say "Compilando el agente del Mac (Debug)"
  (cd "$ROOT" && xcodegen generate --quiet)
  xcodebuild -project "$ROOT/MacRemote.xcodeproj" -scheme MacRemoteAgent -configuration Debug \
    -derivedDataPath "$DERIVED" "${SIGNING[@]}" build -quiet

  say "Arrancando el servidor de enlace en $SERVER"
  (cd "$ROOT/signaling" && exec npx wrangler dev --port $PORT --ip 127.0.0.1 >"$WORK/wrangler.log" 2>&1) &!
  WRANGLER_PID=$!
  for _ in {1..100}; do curl -sf "$SERVER/health" >/dev/null && break; sleep 0.3; done
  curl -sf "$SERVER/health" >/dev/null || { cat "$WORK/wrangler.log"; return 1 }

  say "Arrancando el agente en modo de pruebas ($AGENT_HOME)"
  mkdir -p "$AGENT_HOME"
  MACREMOTE_TEST_HOME="$AGENT_HOME" MACREMOTE_TEST_SERVER="$SERVER" \
    "$DERIVED/Build/Products/Debug/Mac Remote.app/Contents/MacOS/Mac Remote" >"$WORK/agent.log" 2>&1 &
  AGENT_PID=$!
  for _ in {1..50}; do [[ -s "$AGENT_HOME/pairing-link.txt" ]] && break; sleep 0.2; done
  [[ -s "$AGENT_HOME/pairing-link.txt" ]] || { cat "$WORK/agent.log"; return 1 }
}

if wants server; then
  say "Servidor de enlace"
  run_step server zsh -c "cd '$ROOT/signaling' && npm run typecheck --silent && npm test"
fi

if wants unit; then
  say "RemoteKit (unitarias y WebRTC en local)"
  run_step unit zsh -c "cd '$ROOT/Packages/RemoteKit' && swift test --skip EndToEndTests"
  # El micrófono virtual, cargado como lo haría coreaudiod pero sin instalarlo.
  say "Micrófono virtual (controlador de audio)"
  run_step unit zsh -c "
    set -e
    D='$WORK/MacRemoteMic.driver'
    mkdir -p \$D/Contents/MacOS
    (cd '$ROOT' && xcodegen generate --quiet)
    cp '$ROOT/MicDriver/Info.plist' \$D/Contents/Info.plist
    plutil -replace CFBundleExecutable -string MacRemoteMic \$D/Contents/Info.plist
    clang -bundle -Wall -Wextra -Werror -O2 -framework CoreFoundation -framework CoreAudio '$ROOT/MicDriver/MacRemoteMic.c' -o \$D/Contents/MacOS/MacRemoteMic
    clang -Wall -Werror -framework CoreFoundation -framework CoreAudio '$ROOT/MicDriver/Tests/driver_test.c' -o '$WORK/driver_test'
    '$WORK/driver_test' \$D"
fi

if wants e2e; then
  start_backend
  say "De punta a punta contra el agente"
  run_step e2e env MACREMOTE_TEST_SIGNALING="$SERVER" MACREMOTE_TEST_HOME="$AGENT_HOME" \
    zsh -c "cd '$ROOT/Packages/RemoteKit' && swift test --filter \${E2E_FILTER:-EndToEndTests}"
fi

if wants ui; then
  start_backend
  # Por id: con solo el nombre, xcodebuild busca la última versión de iOS y puede no haberla.
  SIM_ID=$(xcrun simctl list devices available | sed -nE "s/^ +${SIMULATOR} \(([0-9A-F-]{36})\).*/\1/p" | head -1)
  [[ -n $SIM_ID ]] || { print "No hay ningún simulador llamado «$SIMULATOR»"; exit 1 }
  say "App del iPhone en el simulador ($SIMULATOR, $SIM_ID)"
  # El permiso de micrófono, concedido de antemano: la alerta de iOS no forma parte de la prueba.
  xcrun simctl boot "$SIM_ID" 2>/dev/null || true
  xcrun simctl privacy "$SIM_ID" grant microphone com.joseojalvo.macremote.ios 2>/dev/null || true
  run_step ui env TEST_RUNNER_MACREMOTE_TEST_HOME="$AGENT_HOME" \
    TEST_RUNNER_MACREMOTE_FILEVAULT="$(/usr/bin/fdesetup isactive 2>/dev/null || true)" \
    xcodebuild -project "$ROOT/MacRemote.xcodeproj" -scheme MacRemote -configuration Debug \
      -destination "platform=iOS Simulator,id=$SIM_ID" -derivedDataPath "$DERIVED" \
      "${SIGNING[@]}" ${UI_FILTER:+-only-testing:MacRemoteUITests/MacRemoteUITests/$UI_FILTER} test -quiet
fi

if [[ -n $AGENT_PID ]]; then
  cp "$WORK/agent.log" "$ROOT/build/last-agent.log" 2>/dev/null || true
fi

if (( RAN == 0 )); then
  print -P "\n%F{red}No se ha ejecutado ninguna prueba.%f"
  exit 1
fi
if (( ${#FAILED} )); then
  print -P "\n%F{red}Fallaron: ${FAILED[*]}%f  (registros en $WORK)"
  exit 1
fi
print -P "\n%F{green}Todo en verde ($RAN capas).%f"
