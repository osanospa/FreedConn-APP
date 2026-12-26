# Arquitectura

## Visión general

Ambas apps son nativas y comparten el mismo modelo de protocolo y flujo de estados:

```
UI (Compose / SwiftUI)
        │  StateFlow / @Published
Controlador de aplicación (R1App / AppModel)
        │
        ├── R1Client / GPSocketClient + RTSP (UDP + TCP persistente)
        ├── Almacenamiento local (media + caché de miniaturas/listado)
        ├── Cola de operaciones de cámara (mutex/actor)
        ├── Servicio de descargas (Android foreground service / iOS background task acotada)
        └── Monitores: ruta de audio Bluetooth, sesión de música, red
```

## Android

- `Protocol.kt`: framing GPSOCKET, parser de `Menu.xml` (DOM), política de ajustes y ensamblador RTP JPEG.
- `R1Client.kt`: cliente TCP GPSOCKET (peticiones, streamed, download), conexión TCP persistente para `StartPlayback` y sesión RTSP/RTP.
- `R1App.kt`: singleton de aplicación con `StateFlow`s, operaciones de cámara serializadas con `Mutex`, cola de descargas, guardado en MediaStore, monitor de audio Bluetooth, solicitud Wi‑Fi con `WifiNetworkSpecifier` y control de `MediaSession`.
- `DownloadService.kt`: servicio en primer plano con notificación; procesa la cola de descargas aunque la app no esté en primer plano.
- `MainActivity.kt`: UI Jetpack Compose que replica el sistema visual de la app iOS (tarjetas, tipografías, radios, barra flotante, hojas de configuración, reproductor).
- `CoreTest.kt`: pruebas JVM de framing/error GPSOCKET, parser del `CameraMenu.xml` real y ensamblador RTP JPEG.

### Coordinación de descargas

- Mientras hay descargas activas no se inicia vista previa, no se listan miniaturas, no se permite playback/borrado/formateo/refresh/diagnóstico y se pausan lotes de miniaturas.
- La lista y el refresco se difieren al finalizar las descargas.
- El servicio mantiene la cola secuencial; cada descarga entra en modo playback y restaura modo grabación con backoff.
- Los archivos se escriben en `.partial`, se mueven atómicamente y se copian a `MediaStore` (`Movies/FreedConn` o `Pictures/FreedConn`).
- `isIdleTimerDisabled`/servicio en primer plano cubren pantalla apagada y cambio de app.

## iOS

- `Core/`: `GPSocketCodec`, `NetworkGPSocketTransport`, `PersistentGPSocketConnection`, `RTSP`, `RTPJPEG`, `MenuParser`, `DeviceConfiguration`, `Media/AtomicMediaStore`.
- `Features/Integration/`: `AppModel` (estado global, cola/serialización, descargas, recuperación, ciclo de vida), `AppStateMapper`, `ConnectionSetupSheet`.
- `Features/Ride/`, `Features/Library/`, `Features/DeviceUI/`, `Features/Settings/`, `Features/Player/`: vistas SwiftUI.
- `Features/Library/IntercomStreamingPlayback.swift`: reproducción en streaming con buffer de 10 s por adelantado, pausa, ±10 s y caché de cuadros.
- `Features/Player/AppleMusicPlayerModel.swift`: controlador puro de `MPMusicPlayerController.systemMusicPlayer`; lecturas fuera del hilo principal, comandos en el principal.
- `Features/Automation/`: App Intents y flujos asistidos.
- `R1PlusAppTests/`: pruebas unitarias e integración; las pruebas físicas se omiten si no hay dispositivo/red.

### Decisiones clave

- **Modo playback temporal** para listar/descargar/borrar con restauración garantizada a modo grabación.
- **Streaming RTSP-first + `StartPlayback` en TCP persistente**; cualquier otra combinación no entrega video y puede trabar el intercom.
- **DVR 10 s por adelantado** para que +10 s sea instantáneo; el video va ~10 s detrás del vivo.
- **Buffer completo al pausar** hasta que termina el stream; caché de cuadros para reabrir sin tocar la cámara.
- **Descargas atómicas y create-only**: se publica únicamente un archivo completo; la galería recibe una copia.
- **Sin afirmaciones falsas**: la app no afirma leer batería del intercom, controlar grabación remota ni activar Siri.

## Cómo adaptar a otro firmware

1. Empezá por `docs/PROTOCOL.md`; capturá tráfico de tu unidad en una red aislada y con dispositivo propio.
2. Ajustá timeouts/backoff de restauración y verificación de respuestas; no elimines la restauración de modo grabación.
3. Conservá la lista de IDs de ajustes excluidos y la validación contra `Menu.xml`.
4. Agregá pruebas para cualquier comando nuevo usando clientes simulados; no uses el dispositivo real en tests automáticos destructivos.
