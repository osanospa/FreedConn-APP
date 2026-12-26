# R1-Plus / Generalplus GPSOCKET & RTSP notes

Notas obtenidas de forma pasiva y de pruebas acotadas con un FreedConn R1‑Plus propio (firmware `20190722 18:36`). No es documentación oficial del fabricante; verificá siempre con tu unidad antes de operaciones destructivas.

## 1. Red

- Intercom AP SSID: `Freedconn` (contraseña en el equipo; no se incluye).
- IP de la cámara: `192.168.25.1`.
- **GPSOCKET**: TCP `8081`.
- **RTSP/streaming**: TCP `8080`, RTP/RTCP por **UDP**.

El Wi‑Fi del intercom no tiene internet. El teléfono debe estar conectado a `Freedconn`; con datos móviles activos se puede mantener internet si el sistema lo permite.

## 2. GPSOCKET

Cada mensaje viaja en TCP con este framing:

| Offset | Bytes | Campo |
| --- | --- | --- |
| 0 | 8 | ASCII `GPSOCKET` |
| 8 | 2 | Modo little-endian: `1` request, `2` reply, `3` error |
| 10 | 1 | Grupo |
| 11 | 1 | Comando |
| 12 | N | Payload (request) |

Reply (modo 2): header de 14 bytes: magic + modo + grupo + comando + `u16 LE length`; luego `length` bytes de payload.

Error (modo 3): header de 12 bytes + `i32 LE` código de error (p. ej. `-5`).

Los strings/valores de ajustes son bytes crudos; los valores visibles provienen de `Menu.xml` (el nombre de opción se mapea a su `<ID>` en hex/dec). No asumas UTF‑8 para valores binarios.

### Comandos usados

| Grupo,Comando | Payload | Respuesta / uso |
| --- | --- | --- |
| `(0,3)` | vacío | Estado del dispositivo. |
| `(0,0)` | `[modo]` | Cambiar modo: `0` grabación, `2` playback, `3` menú. **Siempre restaurar `0`**. |
| `(0,4)` | vacío | Reiniciar streaming tras restaurar modo. |
| `(0,2)` | vacío | `Menu.xml` en paquetes; leer hasta payload vacío. |
| `(3,2)` | vacío | Cantidad de archivos (`u16 LE`). Puede informar 130 cuando hay 129 entradas reales. |
| `(3,3)` | `[0, startLo, startHi]` | Página de listado; `start` es índice 0‑based. |
| `(3,4)` | `u16 LE fileNum` | Miniatura JPEG (1‑based). |
| `(3,5)` | `u16 LE fileNum` | Descarga cruda por chunks (1‑based); fin = payload vacío. |
| `(3,0)` | `u16 LE fileNum` | `StartPlayback` (streaming). Debe enviarse por TCP GPSOCKET **persistente** abierto. |
| `(3,1)` | `[ext]` | Pausa (según SDK). |
| `(3,6)` | `[ext]` | `StopPlayback`. |
| `(3,7)` / `(3,8)` | `u16 LE fileNum` | Borrado de archivo (se intentan ambos; verificar con re‑listado). |
| `(4,0)` | `u32 LE settingID` | Leer ajuste; devuelve bytes del valor. |
| `(4,1)` | `u32 LE settingID + u8 len + valor` | Escribir ajuste. |

`0x206` (Clear Buffer), `0x207` (Format), `0x208` (Default) y `0x300/0x301` (SSID/password) **no se escriben** desde la app. `0x209` (Versión) es solo lectura. El comando de formateo `0x207` con longitud 1 y valor `00` (en modo 3) formatea realmente la microSD a FAT32 vacío (verificado en tarjeta de 64 GB), pero deja la cámara sin responder hasta un power-cycle/reset físico; con longitud 0 también bloquea. Tras enviarlo, la cámara deja de responder mientras formatea/reinicia: esperar sin enviar comandos de modo, sondear `(0,3)` hasta que vuelva, restaurar modo grabación, reiniciar streaming y verificar con listado fresco que quede vacío. La app implementa esta espera; si no vuelve a responder, requiere apagado/encendido físico.

### Listado de la microSD

Al entrar a modo playback (`(0,0,[2])`) se pagina con `(3,3)`:

- Cada página puede tener hasta 16 entradas de **13 bytes**:

| Offset | Bytes | Campo |
| --- | --- | --- |
| 0 | 1 | Tipo (`0x41`/`0` grabación, `0x4A` foto, `0x53` emergencia) |
| 1 | 2 | `fileNum` little-endian (se usa 1‑based para miniaturas/descarga/borrado) |
| 3 | 6 | Año‑2000, mes, día, hora, minuto, segundo |
| 9 | 4 | Tamaño en KB little-endian |

- La última página puede ser un único byte `0x00`.
- Parsear defensivamente: entradas inválidas se omiten; no confiar en el conteo inicial.
- **Siempre** restaurar modo grabación al terminar (`(0,0,[0])` con reintentos). El listado puede reintentarse si falla restauración.

### Descarga

1. Entrar a modo playback `(0,0,[2])`.
2. Enviar `(3,5, u16LE(fileNum))` y leer paquetes GPSOCKET hasta payload vacío.
3. Escribir a un archivo temporal; publicar atómicamente recién al completar.
4. Restaurar modo grabación con backoff (la cámara puede tardar en finalizar la escritura en la SD).
5. Guardar en la app y copiar a la galería (iOS Fotos; Android MediaStore `Movies/FreedConn`).

La descarga cruda puede tardar minutos; no usar timeout total de 180 s. En Android se ejecuta en un `ForegroundService`; en iOS está limitada por el tiempo de background que concede el sistema.

### Streaming de reproducción (clave)

Para reproducir una grabación en baja resolución la secuencia verificada es:

1. `(0,0,[2])` + `(0,4)`.
2. Abrir RTSP UDP `rtsp://192.168.25.1:8080/?action=stream` (OPTIONS → DESCRIBE → SETUP UDP → PLAY) y recibir RTP JPEG.
3. Abrir una **conexión TCP GPSOCKET persistente** (8081) y enviar `(3,0, u16LE(fileNum))`; **dejarla abierta**.
4. Leer cuadros RTP JPEG (320×240).
5. Para cerrar: `(3,6)` Stop, cerrar la conexión persistente, `(0,0,[0])` y `(0,4)`.

Si se envía `StartPlayback` antes de abrir RTSP, por HTTP MJPEG o con control TCP efímero, la cámara no entrega cuadros y puede quedar con LED verde fijo.

## 2.1 Sincronización de hora (vendor command)

El SDK oficial de Generalplus (`GoPlusCam_SDK`) expone un comando de proveedor para poner el reloj de la cámara:

- Grupo `0xFF`, comando `0x00`.
- Payload de 17 bytes: ASCII `GPVENDOR` (8 bytes) + 2 bytes reservados `00 00` + `u16 LE year` + `month` + `day` + `hour` + `minute` + `second` (hora local del teléfono).
- La app lo envía automáticamente al conectar/refrescar y después de formatear, antes de listar/descargar. Así el RTC de la cámara queda correcto y las grabaciones de varios días sin Wi‑Fi conservan la fecha/hora.
- Bluetooth del R1‑Plus es sólo audio clásico (HFP/A2DP/AVRCP), sin BLE/SPP/AT público para reloj; la sincronización va por Wi‑Fi GPSOCKET.

## 3. RTSP / RTP JPEG

- Control RTSP por TCP persistente, con `GET_PARAMETER` cada ~4 s como keepalive.
- Transporte **RTP/AVP unicast UDP**; el equipo rechaza TCP interleaved con RTSP `461 Unsupported Transport`.
- SDP: track de video con payload type 26 (JPEG) y `a=control:`.
- RTP RFC 2435: cabecera RTP (12 + CSRC/extensiones) + cabecera JPEG (offset 3 bytes, tipo, quality, width/height en unidades de 8 px) + fragmentos; si el escaneo no trae marcadores JPEG completos, reconstruir DQT/DHT/SOF/SOS (ver `RTPJPEG.swift` en iOS y `RtpJpegAssembler` en Android).
- Timeout por inactividad de ~1.5 s por datagrama; cortar tras varios timeouts para evitar bucles.

## 4. Ajustes de cámara

- El `Menu.xml` real está incluido en `android/app/src/main/assets/CameraMenu.xml` y `ios/R1PlusApp/Resources/CameraMenu.xml` como catálogo de respaldo.
- La app intenta leer el menú vivo por `(0,2)` con timeout corto; si falla, usa el catálogo empaquetado y muestra los valores como no disponibles/error en vez de ocultar toda la UI.
- Cada ajuste se lee con `(4,0)` y timeout acotado. Al aplicar una opción pendiente: leer valor previo, escribir, leer de nuevo; si no coincide, restaurar el valor previo.
- Categorías: Grabación, Foto, Sistema. Las opciones mostradas son las del XML (los bytes enviados a la cámara no se traducen).

## 5. Notas de campo

- El R1‑Plus no expone BLE: no hay Battery Service `180F`; la batería HFP clásica no se publica a apps de terceros en iOS/Android.
- `(1,0)` grabación remota quedó sin verificar (NAK `-5` en pruebas).
- No existe API pública para activar Siri ni rutear su micrófono.
- El estado de conexión Bluetooth se infiere de la ruta de audio (iOS `AVAudioSession`, Android `AudioManager`/perfil A2DP).
- El LED verde fijo aparece cuando la cámara queda en modo playback; recuperar con `(0,0,[0])` + `(0,4)` y evitar dejar conexiones de playback colgadas.
