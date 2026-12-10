# Prueba en real

Lo que las pruebas automáticas no pueden cubrir. Unos 20 minutos.

## Antes

- [ ] `cd signaling && npx wrangler login` (una vez)
- [ ] Apple ID en Xcode → Ajustes → Cuentas (una vez)
- [ ] iPhone por cable, desbloqueado, Modo de desarrollador activado
- [ ] `scripts/deploy.sh` termina con «Hecho»

## En casa, con el Mac delante

1. [ ] **Emparejar.** Menú de Mac Remote → Emparejar iPhone. Escanea el QR. El iPhone muestra un código de 6 cifras y el Mac pide confirmar el mismo código. Pulsa Permitir.
2. [ ] **Rechazar.** En el iPhone, «Olvidar este Mac» en el panel; genera un QR nuevo en el Mac y escanéalo. Esta vez pulsa Rechazar en el Mac: el iPhone debe decir «Se rechazó en el Mac». Ese QR ya no vale: genera otro y empareja bien.
3. [ ] **Permiso para reiniciar.** Ajustes del agente → Permisos → Conceder permiso. Acepta el diálogo de macOS.
4. [ ] **Modo tapa cerrada.** Ajustes del agente → Experimental → actívalo. macOS pide tu contraseña. El texto debe pasar a «Permitido».
5. [ ] **Pantalla.** Ajustes del agente → Permisos → concede «Ver la pantalla» y «Controlar ratón y teclado». Si macOS lo pide, cierra y abre Mac Remote. Los dos deben quedar en «Concedido».
6. [ ] **Abrir al iniciar sesión.** Ajustes del agente → Arranque, actívalo. Sin esto, tras reiniciar no hay agente.

## Fuera de la wifi de casa (datos móviles)

7. [ ] El iPhone conecta y el panel muestra batería, disco y memoria reales.
8. [ ] **Ver pantalla:** aparece la del Mac. En el Mac, el icono del menú es un ojo.
9. [ ] Toca un icono del Dock (clic), mantén pulsado en el escritorio (clic derecho), arrastra una ventana, desplaza con dos dedos una página web, pellizca para hacer zoom.
10. [ ] Teclado: escribe en Notas con acentos; prueba ⌘ + «a» para seleccionar todo.
11. [ ] **Con un monitor externo conectado:** arriba aparece el selector con las dos pantallas; cambia al monitor y comprueba que el clic cae en él.
12. [ ] Viendo la pantalla integrada con el monitor conectado, cierra la tapa: la vista pasa sola al monitor y lo avisa.
13. [ ] En el Mac, menú → **Cortar**: el iPhone avisa de que se dejó de compartir.
14. [ ] «Espacio en disco» y «Procesos que más CPU usan» se ven como ficha y tabla, no como texto de consola. «…» → «Ver texto original» enseña el texto tal cual.
15. [ ] Bloquear pantalla funciona.
16. [ ] Enciende el modo tapa cerrada desde el iPhone, cierra la tapa (sin monitor), espera 2 minutos: el iPhone sigue conectado y «Ver pantalla» explica que no hay pantalla encendida. Apágalo al terminar.
17. [ ] Reiniciar: el iPhone avisa de FileVault. Tras reiniciar, macOS pedirá tu contraseña en el Mac; hasta entonces el iPhone no podrá conectar. Es lo esperado.

## Sonido y llamadas

18. [ ] En el Mac: Ajustes de Mac Remote → Micrófono del iPhone → **Instalar…** (escribe tu contraseña). Debe quedar «Instalado».
19. [ ] En el iPhone, con los AirPods puestos: **Oír el Mac** y pon un vídeo en el Mac. Se oye en los AirPods; bloquea el iPhone: se sigue oyendo.
20. [ ] **Micrófono** (acepta el permiso de micrófono la primera vez). En el Mac abre Notas de voz o Teams → micrófono «Mac Remote (iPhone)» y habla: se oye/graba tu voz.
21. [ ] Una llamada de prueba de Teams desde el Mac, hablando y oyendo solo desde el iPhone.

## Si algo falla

- Log del agente: Consola.app, filtrando por «Mac Remote».
- Log del despliegue: `build/deploy.log`. Del iPhone: `build/iphone-build.log`.
- Para dejar de usar el modo tapa cerrada: Ajustes del agente → Experimental → desactivar (quita el permiso de sudo).
