<p align="center">
  <img src="docs/identidad/icono.png" alt="Icono de Prodikeys MIDI" width="140">
</p>

<h1 align="center">Prodikeys MIDI</h1>

<p align="center">
  El piano del <strong>Creative Prodikeys PC-MIDI</strong>, de vuelta en el Mac.<br>
  App de barra de menú para macOS hecha con Swift, CoreMIDI e IOUSBHost.
</p>

El Prodikeys es un teclado de computadora con un piano de 37 teclas debajo. Creative nunca hizo un driver para los
macOS actuales, y al conectarlo solo funcionan las letras. Esta app lee el piano directamente por USB y lo convierte en
un teclado MIDI: suena con un instrumento integrado o dentro de un DAW.

| Piano integrado | DAW |
|---|---|
| ![Panel en claro: suena el piano integrado](docs/img/panel-claro.png) | ![Panel en oscuro: solo envía MIDI al DAW](docs/img/panel-oscuro.png) |

<p align="center"><sub>El panel de la app con notas de muestra.</sub></p>

## Características

<table width="100%">
<tr>
<td valign="top" width="65%">

- **Puerto MIDI virtual**: aparece como «Creative Prodikeys PC-MIDI» en los programas compatibles con CoreMIDI.
- **15 instrumentos integrados** para tocar sin abrir nada más, con el banco de sonidos de macOS.
- **Sin sonido doble**: el piano integrado se pausa solo al abrir un DAW.
- **Escribir y tocar a la vez**: las letras, el volumen y Bloq Mayús siguen funcionando en modo MIDI.
- **Sensible a la fuerza**, con octavas de −2 a +2, sustain y 16 canales MIDI.
- **Sin extensiones del kernel** y sin desactivar la protección del sistema (SIP).

</td>
<td valign="top" align="center" width="35%">
<img src="docs/identidad/icono.png" alt="Icono: teclas de piano con una pulsada" width="200">
<br><sub>El icono: tres teclas del piano, con la del centro pulsada.</sub>
</td>
</tr>
</table>

## Cómo funciona

### Por qué macOS no lo reconoce

<p align="center"><img src="docs/diagramas/paquetes.svg" alt="Al tocar una tecla el teclado manda 3 bytes: el driver de macOS espera 31 y la descarta; el helper lee el paquete crudo y lo convierte en nota MIDI"></p>

El teclado declara que cada mensaje del piano mide 31 bytes, pero al tocar una tecla envía solo 3. El driver de macOS
los toma por errores y los descarta antes de que lleguen a ninguna app.

### De la tecla al DAW

<p align="center"><img src="docs/diagramas/arquitectura.svg" alt="El Prodikeys llega por USB al helper, que pasa los paquetes a la app; la app los reparte entre el puerto CoreMIDI, el sintetizador y el reenvío del teclado normal"></p>

1. El **helper** (`prodikeys-usb-helper`) toma el control del teclado con `IOUSBHost`, el framework de Apple para USB,
   y activa el piano con la orden `06 01 C1`. Es lo único que se ejecuta como administrador.
2. Pasa cada paquete a la **app** por UDP, sin salir del Mac (`127.0.0.1`).
3. La app **decodifica** las notas, la octava y el sustain, y los envía al puerto MIDI y al sintetizador.
4. Como el helper captura el teclado entero, la app **reenvía las letras** a macOS. Para eso necesita el permiso de
   Accesibilidad.

Al apagar el modo MIDI, el helper suelta el teclado y macOS lo vuelve a usar como siempre.

### La orden que activa el piano

El teclado solo atiende la orden que activa el piano si llega por su **endpoint de salida** (`0x03`), que es el camino
que usa macOS. Enviada como petición de control (`SET_REPORT`), la acepta pero no hace nada: los botones funcionan y
las teclas del piano no mandan nada. El helper usa ese endpoint y deja `SET_REPORT` solo como respaldo.

## Puesta en marcha

Necesitas un Mac con macOS 13 o superior (Apple Silicon o Intel) y un Creative Prodikeys PC-MIDI (USB `041E:2801`).

### 1. Instalar

**Descarga la app ya compilada**, sin instalar nada más:

1. Baja `ProdikeysMIDI.zip` de la [última versión](https://github.com/marcelopcx/prodikeys-midi/releases/latest).
2. Descomprímelo y arrastra **ProdikeysMIDI** a la carpeta **Aplicaciones**.
3. Ábrela. La app no está firmada por Apple, así que la primera vez macOS la bloquea: ve a
   **Ajustes del Sistema → Privacidad y seguridad**, baja hasta el aviso de ProdikeysMIDI y pulsa **Abrir igualmente**.

**O compílala tú**, con las herramientas de línea de comandos de Xcode (`xcode-select --install`):

```bash
git clone https://github.com/marcelopcx/prodikeys-midi.git
cd prodikeys-midi
zsh build.sh
ditto build/ProdikeysMIDI.app /Applications/ProdikeysMIDI.app
open /Applications/ProdikeysMIDI.app
```

`build.sh` genera una app universal (Apple Silicon e Intel) que abre desde macOS 13. La app vive en la barra de menú,
con un icono de piano. No aparece en el Dock.

### 2. Encender el piano

1. Conecta el Prodikeys y abre el panel desde la barra de menú.
2. Pulsa **Encender teclado MIDI** y escribe la contraseña de administrador.
3. Toca: las teclas se iluminan en el panel y suena el piano integrado.

### 3. Escribir mientras tocas

Activa **ProdikeysMIDI** en **Ajustes del Sistema → Privacidad y seguridad → Accesibilidad**. Sin ese permiso, las letras
del Prodikeys no escriben mientras el modo MIDI está encendido.

### 4. Usarlo con un DAW

Abre el programa con el piano encendido y toca en una pista de **instrumento de software**. Si pide elegir la entrada, es
«Creative Prodikeys PC-MIDI». En **Opciones avanzadas** se cambia el canal y se puede duplicar la salida a otro destino
MIDI.

## Si algo falla

| Qué pasa | Qué hacer |
|---|---|
| El panel no muestra las teclas que tocas | Apaga el modo MIDI, desconecta el teclado 10 segundos y vuelve a encenderlo |
| Las teclas se iluminan, pero no suena | Elige «Piano integrado» y revisa si hay un DAW abierto: lo pausa |
| Las letras no escriben | Quita y vuelve a añadir la app en Accesibilidad; hace falta después de recompilarla |
| Una nota se queda sonando | Pulsa **Silenciar** |

Hay dos registros: `~/.local/state/prodikeys-midi.log` (la app, con las notas tocadas) y
`/tmp/prodikeys-usb-helper.log` (el USB, con los primeros 20 paquetes del piano). No guardan lo que se escribe con
las letras, salvo que la app se abra con `--debug`: ese modo anota todos los paquetes, incluidas las pulsaciones.

## Estructura del proyecto

```
Sources/
  USBHelper.m                 helper de administrador: captura el teclado y lee el USB
  USBBridgeClient.swift       recibe los paquetes del helper y le envía órdenes
  ProdikeysHID.swift          decodifica notas, octava, sustain y botones
  MIDIBridge.swift            puerto CoreMIDI virtual
  BuiltInSynth.swift          los 15 instrumentos integrados
  QWERTYForwarder.swift       reenvía las letras y las teclas multimedia a macOS
  ProdikeysViewModel.swift    estado de la app y detección de DAW
  ProdikeysPopoverView.swift  el panel (SwiftUI)
  AppDelegate.swift           barra de menú
  main.swift                  arranque
Resources/                    icono y el script que lo dibuja
docs/                         identidad, diagramas y capturas
build.sh                      compila, empaqueta y firma la app
```

## Licencia

[GNU AGPL v3](LICENSE). Puedes usarlo, modificarlo y compartirlo; si distribuyes una versión modificada o la ofreces
como servicio, debes publicar también tus cambios.

Creative y Prodikeys son marcas de Creative Technology Ltd. Este proyecto no está afiliado a Creative.

---

<p align="center"><em>Dedicated to Javier Pérez (<a href="https://github.com/kaucrow">@kaucrow</a>)</em></p>
