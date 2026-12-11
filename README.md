# Mac Remote

Acceso remoto a tu Mac desde el iPhone, gratis y de código abierto. Sin cuentas ni suscripciones: tu Mac y tu iPhone se emparejan entre ellos y hablan cifrados de punta a punta.

- **Pantalla del Mac** en el iPhone, con ratón, teclado, gestos y varias pantallas.
- **Panel de estado**: batería, CPU, memoria y disco, cada uno con su detalle (salud de la batería, temperatura, presión de memoria, volúmenes y papeleras…).
- **Sonido y micrófono**: oye el Mac en el iPhone o los AirPods y usa el micrófono del iPhone como micrófono del Mac, para atender llamadas.
- **Portapapeles compartido**, acciones rápidas propias, bloquear, apagar la pantalla, mantenerlo despierto, modo tapa cerrada y reiniciar.

Licencia [MIT](LICENSE): úsalo, cámbialo y compártelo libremente.

## Piezas

| Carpeta | Qué es |
|---|---|
| `MacAgent/` | App de la barra de menús del Mac (SwiftUI). Empareja iPhones, responde a las órdenes y lee el estado del sistema. |
| `iOSApp/` | App del iPhone (SwiftUI). Escanea el QR, se protege con Face ID y muestra el panel. |
| `Packages/RemoteKit/` | Código compartido. `RemoteKit`: identidad, invitaciones, mensajes firmados y protocolo de control (con tests). `RemoteKitRTC`: cliente del servidor de enlace y conexión WebRTC. |
| `signaling/` | Servidor de enlace en Cloudflare Workers + Durable Objects. Solo pone en contacto a los dos dispositivos. |

## Cómo funciona la seguridad

1. Cada dispositivo tiene un par de claves Ed25519 que no sale de él. Su id es el hash de su clave pública.
2. El Mac muestra un QR con su clave pública y un token de un solo uso que caduca en 5 minutos.
3. El iPhone manda el token firmado. Con el token correcto, el Mac **pide confirmación delante de él** y enseña un código de 6 cifras que el iPhone también muestra (sale de las dos claves y del token). Si alguien ha copiado el enlace, su código no coincide: se rechaza y el enlace deja de valer. Al aceptar, el Mac guarda el iPhone como de confianza y responde firmado; el iPhone solo acepta la respuesta si la firma es la del Mac del QR.
4. En cada conexión, la oferta y la respuesta WebRTC (que llevan la huella DTLS) van firmadas. El servidor de enlace no puede leer ni suplantar a nadie.
5. Al conectarse al servidor de enlace, cada dispositivo firma la sala, su id, su rol y la hora. El servidor comprueba la firma, así que nadie puede hacerse pasar por tu Mac ni por tu iPhone aunque conozca su id.
6. El Mac le dice al servidor qué iPhones tiene emparejados y solo esos entran en su sala. Un iPhone nuevo solo entra mientras hay un emparejamiento abierto, presentando una contraseña de sala que sale del QR vigente (el servidor no ve el token). Conocer el id de tu Mac no basta para llenar su sala y dejarte fuera, y al quitar un iPhone el servidor lo echa en ese momento.
7. Los dispositivos firman y comprueban con la hora del servidor (`/time`), así que un reloj mal puesto no impide conectar. Fiarse de esa hora no da más poder al servidor del que ya tiene: como mucho, dejar de reenviar mensajes.
8. El canal de datos va cifrado de punta a punta (DTLS) y directo entre los dispositivos cuando la red lo permite.
9. El iPhone solo puede pedir operaciones de una lista cerrada; las acciones rápidas se definen en el Mac y el iPhone solo elige cuál lanzar por su id.
10. Un enlace de emparejamiento abierto desde fuera de la app (una web, un mensaje) pide confirmación antes de emparejar.
11. «Olvidar este Mac» en el iPhone también le quita el acceso en el Mac, si el Mac está conectado en ese momento.

## Puesta en marcha

Requisitos: Xcode 27, XcodeGen (`brew install xcodegen`) y Node.

```bash
scripts/fetch-webrtc.sh
```

```bash
xcodegen generate
```

```bash
cd signaling && npm install && npm run dev
```

Abre `MacRemote.xcodeproj` y ejecuta `MacRemoteAgent` (Mac) y `MacRemote` (iPhone). Tu equipo de firma va en `Config/Local.xcconfig` (fuera de git):

```
DEVELOPMENT_TEAM = TU_TEAM_ID
```

Por defecto el agente usa `http://localhost:8787`, que solo sirve con el simulador en el mismo Mac. Para usarlo fuera de casa hay que desplegar el servidor.

## Desplegar y probar en tus dispositivos

Necesitas una cuenta de Cloudflare. El plan gratuito de Workers sobra para uso personal: 100.000 peticiones al día, y los Durable Objects con SQLite (los que usa) están incluidos. El Mac conectado todo el día gasta unos cientos de peticiones; los ping de mantenimiento los contesta Cloudflare sin despertar al servidor.

Dos cosas que solo puedes hacer tú, una vez:

1. Iniciar sesión en Cloudflare:

```bash
cd signaling && npx wrangler login
```

2. Añadir tu Apple ID en **Xcode → Ajustes → Cuentas** (vale la cuenta gratuita) y conectar el iPhone por cable, desbloqueado y con «Confiar en este ordenador» aceptado. El iPhone necesita el **Modo de desarrollador** activado (Ajustes → Privacidad y seguridad).

Después, todo lo demás lo hace un script:

```bash
scripts/deploy.sh
```

- Despliega el servidor y le pasa las mismas pruebas que en local, ya en Cloudflare. La primera vez wrangler te pide elegir un subdominio `workers.dev`.
- Compila el agente apuntando a ese servidor, lo instala en `/Applications/Mac Remote.app` y lo abre.
- Compila la app del iPhone y la instala. La primera vez, en el iPhone: Ajustes → General → VPN y gestión de dispositivos → tu Apple ID → Confiar.

Cada paso se puede lanzar por separado: `scripts/deploy.sh server`, `mac` o `iphone`. Con la cuenta gratuita de Apple la app del iPhone caduca a los 7 días: vuelve a lanzar `scripts/deploy.sh iphone`.

## Ver y controlar la pantalla

En el iPhone, **Ver pantalla**. El Mac manda su pantalla principal como vídeo por la misma conexión cifrada (hasta 1920 px de lado, 30 fps, 6 Mbps como mucho; si la red no da, baja los fps antes que la nitidez).

| Gesto | En el Mac |
|---|---|
| Tocar | Clic |
| Tocar dos veces | Doble clic |
| Mantener pulsado | Clic derecho |
| Arrastrar con un dedo | Arrastrar (seleccionar, mover ventanas) |
| Dos dedos | Desplazar |
| Pellizcar | Zoom en el iPhone (para leer o atinar) |

El botón del teclado abre el teclado del iPhone y una barra con esc, ⇥, flechas y los modificadores ⌘ ⌥ ⌃ ⇧ (valen para la siguiente tecla: ⌘ y luego «c» es ⌘C). El texto se manda tal cual, con acentos y emojis, sea cual sea la distribución de teclado del Mac.

Hace falta conceder dos permisos delante del Mac, en **Ajustes… → Permisos**:

- **Grabación de pantalla**, para ver. macOS puede pedir que reabras Mac Remote después.
- **Accesibilidad**, para controlar. Sin él se ve la pantalla, pero el iPhone avisa de que solo puede mirar.

**Varias pantallas.** Si el Mac tiene más de una (integrada y monitor externo), arriba aparece un selector con el nombre de cada una; el ratón y el teclado van a la que estás viendo. Cada iPhone puede mirar una distinta.

**Tapa cerrada.** Al cerrar la tapa, macOS apaga la pantalla integrada. Si estabas viéndola y hay un monitor conectado, la vista pasa sola al monitor y lo avisa. Sin monitor no queda nada que ver: la vista se cierra explicándolo, y lo demás (estado, acciones, reiniciar) sigue funcionando. Para ver el Mac con la tapa cerrada y sin monitor hace falta un adaptador HDMI de pantalla virtual (unos 10 €).

Mientras alguien mira, el icono de la barra de menús cambia a un ojo y el menú dice qué iPhone está mirando, con un botón **Cortar**. macOS también enseña su propio aviso de grabación. Solo el iPhone que está viendo la pantalla puede mover el ratón o escribir, y el Mac deja de compartir en cuanto se cierra la vista o se corta la conexión.

## Portapapeles compartido

Mientras ves la pantalla del Mac:

- Lo que copias en el Mac (⌘C) llega solo al portapapeles del iPhone; abajo sale «Copiado del Mac».
- El botón **Pegar** de la barra de arriba manda lo copiado en el iPhone al Mac y lo pega donde esté el cursor.

Solo texto, hasta 64 KB. Lo que los gestores de contraseñas marcan como oculto no sale del Mac. Al cerrar la pantalla deja de compartirse.

## Tarjetas de estado y acciones rápidas

Cada tarjeta del panel abre su detalle:

- **Batería**: estado, carga, salud (capacidad frente a la original, como en Ajustes del Sistema), ciclos, capacidad en mAh, consumo del Mac en vatios, corriente que entra o sale, voltaje, temperatura y potencia del cargador.
- **CPU**: procesador, uso total (de apps y del sistema), carga media, núcleos de rendimiento y de eficiencia, temperatura (media y máxima de los sensores del chip), estado térmico, número de procesos y los que más gastan.
- **Memoria**: presión de memoria (lo que de verdad indica si falta), desglose como el Monitor de Actividad (apps, fija, comprimida, caché, libre), swap y las apps que más memoria usan.
- **Disco**: un bloque por volumen (el de arranque primero, luego los externos), cada uno con capacidad, usado y ocupación, libre y lo que macOS puede liberar solo, papelera, formato, tipo y estado SMART; el de arranque, también la temperatura del SSD. Debajo, vaciar la papelera.

Las acciones rápidas son solo las tuyas: añádelas en el Mac (Editar acciones rápidas…) y aparecen en el iPhone.

## Sonido y micrófono (para atender una llamada del Mac)

En el panel del iPhone:

- **Oír el Mac**: lo que suena en el Mac (todas las apps, Teams incluido) llega al iPhone y sale por donde tenga el audio: altavoz, auriculares o **AirPods**. Usa el permiso de Grabación de pantalla del Mac. Opus a 96 kbps, unos 100 ms de retraso.
- **Micrófono**: el micrófono del iPhone (o el de los AirPods) hace de micrófono del Mac. En la app de la llamada elige **«Mac Remote (iPhone)»** como micrófono. Con el micrófono encendido, el iPhone pasa a modo llamada: cancela el eco.

Mientras oyes o hablas, la conexión sigue aunque bloquees el iPhone o cambies de app (la app sí se bloquea y pide Face ID al volver). En el Mac, el menú dice quién está oyendo o hablando, con **Cortar**.

El micrófono «Mac Remote (iPhone)» es un controlador de audio del Mac (como los de Zoom o Loopback). Se instala una vez desde **Ajustes… → Micrófono del iPhone → Instalar** (macOS pide la contraseña) y se quita desde el mismo sitio. Es un dispositivo con salida y entrada unidas: Mac Remote reproduce la voz del iPhone en la salida y las apps la oyen por la entrada. La salida no se puede elegir como altavoz, así que no aparece en Ajustes → Sonido → Salida.

**Cámara:** con una cuenta de Apple gratuita macOS no deja crear cámaras virtuales (hace falta una extensión del sistema, que exige el programa de desarrolladores de pago). Para usar la cámara del iPhone en el Mac está la **Cámara de Continuidad** de Apple, sin instalar nada, con el iPhone cerca del Mac.

## Acciones rápidas

Están en `~/Library/Application Support/MacRemote/actions.json` (menú del agente → «Editar acciones rápidas…»). Cada acción:

```json
{ "id": "disk", "title": "Espacio en disco", "symbol": "internaldrive", "command": "df -h /System/Volumes/Data | awk 'NR==2 {print \"Usado: \" $3; print \"Libre: \" $4}'", "confirm": false, "timeout": 60 }
```

- `symbol`: nombre de un SF Symbol.
- La salida se enseña formateada en el iPhone: una línea es un mensaje, líneas `Clave: valor` son una ficha de datos (los `%` llevan barra), las columnas tipo `df` o `ps` son una tabla y el JSON se ordena. El texto original está en el menú «…» del resultado, junto a «Copiar».
- `command`: se ejecuta con `zsh -lc` (tu PATH de siempre), con un máximo de 60 s y 16 KB de salida.
- `confirm`: si es `true`, el iPhone pide confirmación antes.

Los cambios se aplican sin reiniciar el agente.

## Para que el Mac esté disponible fuera de casa

- Activa «Mantener el Mac despierto» (en el agente o desde el iPhone).
- Déjalo **enchufado y con la tapa abierta**. «Mantener despierto» evita que se duerma por inactividad, pero al cerrar la tapa macOS lo duerme siempre, salvo que tenga una pantalla externa conectada.
- Si necesitas la tapa cerrada, usa el **modo tapa cerrada (experimental)**. Se activa una vez delante del Mac, en Ajustes → Experimental: macOS pide la contraseña de administrador e instala una regla de sudo (`/private/etc/sudoers.d/macremote-lidclosed`) que solo permite `pmset -a disablesleep 1` y `0`. Luego se enciende y apaga desde el iPhone.
  - Con el modo encendido el Mac no se duerme nunca: no lo guardes en una funda o mochila.
  - Se apaga solo si la batería baja del 20 % sin cargador, y también al salir del agente. Vuelve a encenderse cuando el agente arranca, por ejemplo tras reiniciar.
  - Quitar el permiso en Ajustes borra la regla y deja el reposo como estaba.

- Puedes apagar la pantalla desde el iPhone para que no se quede encendida.
- Con FileVault activado, tras un reinicio o un corte de luz el Mac se queda en la pantalla de desbloqueo hasta que alguien escribe la contraseña delante: Mac Remote no estará disponible. Es una protección de macOS, no se puede saltar en remoto. El agente detecta si FileVault está activado y el iPhone te lo advierte antes de reiniciar. Reinicia solo si vas a volver o tienes a alguien en casa.
- Activa «Abrir Mac Remote al iniciar sesión» en Ajustes.
- Pulsa «Conceder permiso» en Ajustes → Permisos para poder reiniciar desde el iPhone: macOS lo pide una vez y tienes que estar delante.

## Pruebas

Todas, de una en una (tarda unos 8 minutos):

```bash
scripts/test-all.sh
```

O solo algunas capas: `scripts/test-all.sh server unit e2e ui`.

| Capa | Qué prueba |
|---|---|
| `server` | Servidor de enlace en local: rutas, hora del servidor, firma al conectar, presencia, reenvío, mensajes inválidos, quién puede entrar en cada sala (lista del Mac, contraseña del QR, caducidad, expulsiones) y reconexiones. |
| `unit` | RemoteKit: identidad, invitaciones, mensajes firmados, protocolo de control, cliente de control y dos conexiones WebRTC unidas en local. |
| `e2e` | El agente real del Mac en modo de pruebas, el servidor local y un iPhone de pruebas escrito con el mismo código que la app: emparejar (confirmar, rechazar o no contestar en el Mac, mismo código en los dos), extraños fuera de la sala, reloj desajustado 10 minutos, todas las órdenes, acciones (errores, plazos, salida grande, procesos en segundo plano), mantener despierto, modo tapa cerrada, FileVault y reconexiones. |
| `ui` | La app del iPhone en el simulador contra ese agente: emparejar pegando el enlace o abriéndolo desde fuera, código en pantalla, rechazo en el Mac, enlaces malos o caducados, acciones, confirmaciones, controles del Mac (con el aviso de FileVault), modo tapa cerrada, olvidar el Mac y volver de segundo plano. |

El **modo de pruebas** del agente solo existe en Debug y se activa con `MACREMOTE_TEST_HOME`: usa esa carpeta en lugar de la tuya, tiene siempre una invitación abierta (en `pairing-link.txt`), publica cada solicitud de emparejamiento en `pairing-request.json` y espera «allow» o «deny» en `pairing-decision`. En vez de bloquear, apagar la pantalla, reiniciar o cambiar el modo tapa cerrada, lo apunta en `power.log`; ese modo solo está «permitido» si existe el fichero `lid-closed-available`. Nunca toca tus emparejamientos ni tus ajustes de verdad.

En Debug, el agente escribe el enlace de emparejamiento en stderr (`PAIRING_LINK …`) y la app del iPhone acepta `MACREMOTE_PAIR_LINK` al arrancar, para emparejar el simulador sin cámara:

```bash
SIMCTL_CHILD_MACREMOTE_PAIR_LINK="macremote://pair?d=…" xcrun simctl launch booted com.joseojalvo.macremote.ios
```

## Hacer tu propia versión (fork)

1. Haz un fork y sigue «Puesta en marcha».
2. Cambia el prefijo de los identificadores (`com.joseojalvo.macremote`) por uno tuyo, por ejemplo con buscar y reemplazar en todo el proyecto. Con una cuenta gratuita de Apple cada identificador tiene que ser único.
3. Despliega tu propio servidor de enlace (`scripts/deploy.sh server`, necesita una cuenta gratuita de Cloudflare) y pon su dirección en `Config/Local.xcconfig`:

```
MACREMOTE_SERVER_HOST = tu-servidor.tu-cuenta.workers.dev
```

El servidor de enlace solo pone en contacto a los dispositivos: no ve la pantalla, el sonido ni las órdenes, y no puede hacerse pasar por ninguno de ellos (ver «Cómo funciona la seguridad»).

## Contribuir

Las propuestas y arreglos son bienvenidos: abre un issue o un pull request. Antes de mandarlo, pasa las pruebas (`scripts/test-all.sh`) y explica qué cambia y por qué. Los cambios que toquen el emparejamiento o el protocolo necesitan pruebas que lo cubran.

## Pendiente

- Cámara del iPhone como cámara del Mac en remoto (necesita cuenta de desarrollador de pago).
- **Fase 3:** archivos, notificaciones del Mac y relé TURN propio para redes que bloquean la conexión directa (4G con CGNAT, redes de empresa).
- Clave del Mac en el llavero cuando el agente se firme con Developer ID (hoy va en un fichero 0600).
