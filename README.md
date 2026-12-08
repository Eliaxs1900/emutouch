# EmuTouch

**Multitáctil real para el Android Emulator en un Mac con pantalla táctil.**

![EmuTouch: pellizco con dos dedos en la pantalla táctil del Mac sobre el Android Emulator](docs/demo.gif)

<sub>Grabación de la pantalla de un MacBook Pro con pantalla táctil (macOS 27): pellizco con dos dedos sobre la ventana del emulador para acercar y alejar Google Maps. El borde azul es la capa de EmuTouch. Android tiene activada «Ubicación del puntero» (opciones de desarrollador); la barra ampliada arriba marca `P: 2/2` cuando le llegan dos dedos a la vez.</sub>

## El problema

En macOS 27 los toques directos de la pantalla **solo llegan a una app a través de reconocedores de gestos** (`NSGestureRecognizer` con `allowedTouchTypes = [.direct]`); no pasan por `mouseDown` ni `sendEvent`. Si una app no usa esa API, macOS convierte los toques en eventos de ratón de **un único puntero**.

- El **Android Emulator** (ventana independiente) está hecho con Qt.
- El panel **Running Devices** de Android Studio está hecho con Swing (JetBrains Runtime).

Ninguno de los dos usa reconocedores de gestos, así que solo ven un dedo: no hay pellizco, ni rotación, ni gestos con varios dedos. El simulador de iOS sí está adaptado. El emulador no tiene ningún ajuste para esto; lo más parecido es ⌘ + arrastrar, que simula un pellizco con el ratón.

## Qué hace EmuTouch

Es una app de la barra de menús que coloca una capa transparente encima de la pantalla del emulador:

- recibe los toques directos (hasta 9 dedos) con un `NSGestureRecognizer` (`allowedTouchTypes = [.direct]`, `NSIsTouchNative = true`);
- los envía al emulador por su **API gRPC oficial** (`EmulatorController/streamInputEvent` → `TouchEvent`, protocolo multitáctil B de Linux), con el puerto y el token que el propio emulador publica en `~/Library/Caches/TemporaryItems/avd/running/pid_*.ini`;
- también reenvía el ratón o el trackpad (como un toque) y el desplazamiento con dos dedos (como rueda).

No tiene dependencias: incluye un cliente HTTP/2 + gRPC + protobuf mínimo escrito sobre `Network.framework` (`Sources/EmuCore`).

## Prueba

Dos fotogramas de la grabación, acercando (izquierda) y alejando (derecha). Las cruces azules son los dos dedos que recibe Android; los círculos grises de la derecha, los toques que EmuTouch dibuja sobre la pantalla del Mac:

![Dos dedos a la vez en el emulador: P: 2/2](docs/dos-dedos.png)

Y con más dedos: una app de prueba multitáctil en el emulador, tocada con cinco dedos a la vez en la pantalla del Mac (*Fingers: 5*):

<p align="center"><img src="docs/cinco-dedos.gif" alt="Cinco dedos a la vez en una app de prueba multitáctil dentro del emulador" width="320"></p>

Lo que ve el kernel de Android durante uno de esos pellizcos ([registro completo](docs/getevent-dos-dedos.log)): cada dedo entra en su propio slot con su propio `TRACKING_ID`, se mueven a la vez y se levantan con `ffffffff`.

```
[ 845.829244] /dev/input/event1: EV_ABS  ABS_MT_TRACKING_ID  00000000   ← dedo 1 (slot 0)
[ 845.846298] /dev/input/event1: EV_ABS  ABS_MT_SLOT         00000001
[ 845.846298] /dev/input/event1: EV_ABS  ABS_MT_TRACKING_ID  00000001   ← dedo 2 (slot 1), 17 ms después
   ... 160 informes con los dos dedos moviéndose ...
[ 847.288829] /dev/input/event1: EV_ABS  ABS_MT_TRACKING_ID  ffffffff   ← se levanta el dedo 1
[ 847.298113] /dev/input/event1: EV_ABS  ABS_MT_TRACKING_ID  ffffffff   ← se levanta el dedo 2
```

## Requisitos

- Mac con pantalla táctil y macOS 27 para el multitáctil directo (la app arranca desde macOS 14, y el ratón y el trackpad funcionan en cualquier Mac).
- **Probado en un MacBook Pro con pantalla táctil PROLED XDR** (Apple M5 Pro, macOS 27.3).
- Android Emulator con gRPC activo (lo está por defecto en las versiones recientes). Probado con el emulador 37.2.13.0 y un AVD *Medium Phone API 37.0*.
- Para compilar: Swift 6 (Xcode 16 o las Command Line Tools).

## Instalación

### Descargar

En [Releases](../../releases) está `EmuTouch.app` compilada para Apple Silicon junto con `emutouch-cli`. Está firmada *ad hoc* (sin notarizar), así que la primera vez macOS la bloqueará: ábrela con clic derecho → **Abrir**, o quita la cuarentena:

```bash
xattr -dr com.apple.quarantine EmuTouch.app
```

### Compilar

```bash
./scripts/build_app.sh
open dist/EmuTouch.app
```

## Uso, paso a paso

Antes de nada, abre el emulador (en Android Studio o en ventana independiente).

### 1. Abre EmuTouch

Aparece un icono de mano en la barra de menús y, la primera vez, un recuadro verde de calibración con el nombre y la resolución del AVD que ha encontrado.

<p align="center"><img src="docs/paso-1-abrir.png" alt="Recuadro verde de calibración de EmuTouch junto a la ventana del emulador" width="600"></p>

### 2. Pon el recuadro encima de la pantalla del emulador

Arrástralo y redimensiónalo hasta que tape **exactamente** la pantalla del emulador: el 100 % del área de Android, sin la barra de título ni la barra lateral de botones. La proporción del recuadro queda fija a la del AVD, así que solo hay que ajustar posición y tamaño.

Con el emulador en ventana independiente puedes ahorrártelo: menú de la mano → **Encajar en la ventana del emulador independiente** (una vez) o **Seguir la ventana del emulador independiente** (se recoloca solo si mueves la ventana).

<p align="center"><img src="docs/paso-2-encima.png" alt="Recuadro verde de EmuTouch tapando por completo la pantalla del emulador" width="352"></p>

### 3. Activa el multitáctil

Menú de la mano → **Activar multitáctil**, o **⌃⌥⌘T**. El recuadro verde desaparece y queda un borde azul fino (si «Mostrar borde del área táctil» está marcado): desde ese momento los dedos que pongas sobre la pantalla del emulador llegan a Android, todos a la vez. El mismo atajo lo desactiva para volver a usar Android Studio con normalidad.

<p align="center"><img src="docs/paso-3-activar.png" alt="Menú de EmuTouch en la barra de menús con la opción Activar multitáctil" width="419"></p>

El área se guarda para cada AVD, así que la próxima vez basta con el paso 3. Si mueves o cambias el tamaño del panel de Android Studio, vuelve a calibrar (menú → **Calibrar área sobre la pantalla del emulador…**). Si giras el dispositivo, cambia **Orientación del dispositivo** en el menú.

<sub>En las capturas, el contenido de Android está pixelado: no hace falta para seguir los pasos.</sub>

### Teclado

Con el multitáctil activo puedes escribir de las dos formas:

- **Teclado virtual de Android**, tocándolo con el dedo o con un clic: llega como cualquier otro toque.
- **Teclado del Mac**: al terminar un toque sobre la capa (nunca a mitad de un gesto, para no cortarlo), EmuTouch le pasa el foco a lo que hay debajo:
  - **emulador en ventana independiente:** el foco vuelve a su ventana y el teclado funciona exactamente igual que sin EmuTouch;
  - **Android Studio:** activarlo podría mandar las teclas al editor de código, así que la capa recoge el teclado y lo reenvía por gRPC (texto ASCII, Intro, borrar, tabulador, Esc, flechas, ⌃ + tecla y ⌘V para pegar).

Al desactivar la capa, el foco vuelve a la app de debajo.

## CLI de pruebas

`emutouch-cli` valida el puente gRPC sin pantalla táctil (usa el primer emulador que encuentre):

```bash
dist/emutouch-cli list                            # emuladores, puerto gRPC y resolución
dist/emutouch-cli ping                            # comprueba conexión y token
dist/emutouch-cli tap 540 1200
dist/emutouch-cli swipe 540 1800 540 600 300      # x1 y1 x2 y2 [ms]
dist/emutouch-cli pinch 540 1200 100 400 400      # cx cy r_inicio r_fin [ms], dos dedos a la vez
dist/emutouch-cli text "Puerta del Sol"           # escribe texto
dist/emutouch-cli key 51                          # tecla por código de macOS (51 = borrar, 36 = Intro)
```

## Cómo está hecho

| Fichero | Qué hace |
| --- | --- |
| `Sources/EmuTouch/DirectTouchRecognizer.swift` | Reconocedor que no reconoce ningún gesto: solo recibe los toques directos. |
| `Sources/EmuTouch/TouchView.swift` | Asigna un slot a cada dedo, convierte coordenadas (con orientación) y reenvía ratón, rueda y teclado. |
| `Sources/EmuTouch/main.swift` | Barra de menús, calibración, atajo global, selección de emulador y foco del teclado. |
| `Sources/EmuCore/EmulatorDiscovery.swift` | Descubre emuladores en marcha (puerto, token, resolución del AVD). |
| `Sources/EmuCore/EmulatorInputClient.swift` | Cliente HTTP/2 + gRPC mínimo con un stream persistente para baja latencia. |
| `Sources/EmuCore/Proto.swift` | Codificación protobuf de `Touch`, `TouchEvent`, `WheelEvent`, `KeyboardEvent` e `InputEvent`. |

## Limitaciones

- En el panel Running Devices de Android Studio la calibración es manual: si el panel se mueve, hay que recalibrar.
- Solo se usa la pantalla principal del dispositivo (`display 0`).
- Mientras el multitáctil está activo, la capa tapa el emulador; desactívala con ⌃⌥⌘T para usar los botones de Android Studio.
- Con el emulador incrustado en Android Studio, el teclado del Mac pasa por gRPC y el emulador solo acepta ahí caracteres ASCII: la `ñ` y las letras con tilde no llegan. Con el emulador en ventana independiente no pasa por ahí: escribe él mismo, como sin EmuTouch.

## Hacia una solución oficial

EmuTouch es un rodeo. Para que funcione de serie haría falta:

- **Running Devices (Android Studio):** que JetBrains Runtime registre toques directos en su vista Cocoa y los exponga a Swing, y que `EmulatorView` los mande por gRPC como hace EmuTouch.
- **Emulador en ventana independiente:** que el plugin Cocoa de Qt (`QNSView`) traduzca los toques directos de macOS 27 a `QTouchEvent`, que el emulador ya sabe procesar en Windows.

## Licencia

[MIT](LICENSE)

---

### English

EmuTouch brings real multi-touch to the Android Emulator on touchscreen Macs. On macOS 27, direct touches only reach apps through gesture recognizers; the emulator (Qt) and Android Studio's Running Devices panel (Swing) don't use them, so they only ever see a single mouse pointer. EmuTouch is a menu bar app that puts a transparent overlay on top of the emulator screen, collects up to 9 direct touches with an `NSGestureRecognizer`, and forwards them through the emulator's official gRPC API (`streamInputEvent`). No dependencies. Build with `./scripts/build_app.sh`, calibrate the green box over the emulator screen, and toggle with ⌃⌥⌘T. Tested on a MacBook Pro with the PROLED XDR touchscreen (Apple M5 Pro, macOS 27.3). While the overlay is on, taps on Android's on-screen keyboard work as touches, and the Mac keyboard goes back to the emulator window when a touch ends (or is forwarded over gRPC when the emulator is embedded in Android Studio).
