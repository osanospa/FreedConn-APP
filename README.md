# FreedConn APP — Android & iOS

Aplicación nativa para aprovechar tu **FreedConn R1‑Plus** desde el teléfono: vista previa de la cámara, biblioteca de la microSD, reproducción en streaming, descarga de grabaciones a la galería, ajustes del menú de la cámara, diagnóstico y estado de conexión Wi‑Fi/Bluetooth, además de control de música.

Este repositorio contiene **dos implementaciones nativas** del mismo producto:

- **`android/`** — Kotlin + Jetpack Compose (Material 3). Probada y compilada en un Huawei Android 12 con ADB.
- **`ios/`** — SwiftUI + AVFoundation + MediaPlayer + Vision (iOS 17+). Incluye las pruebas unitarias del proyecto.

> Proyecto comunitario, sin afiliación con FreedConn ni Generalplus. No flashea firmware, no usa APIs privadas y no explota vulnerabilidades. Usalo sólo con dispositivos que te pertenezcan o que tengas autorización para controlar. El protocolo fue documentado mediante observación pasiva y pruebas acotadas sobre un dispositivo propio; puede variar entre firmware.

## Capturas (Android)

| Ruta | Biblioteca | Dispositivo | Más |
| --- | --- | --- | --- |
| ![Ruta](docs/screenshots/android-ride.png) | ![Biblioteca](docs/screenshots/android-library.png) | ![Dispositivo](docs/screenshots/android-device.png) | ![Más](docs/screenshots/android-more.png) |

La interfaz sigue el sistema visual de iOS también en Android: fondo agrupado negro, tarjetas con radios nativos (16/18/22), tipografía jerárquica, barra inferior flotante con cápsula de selección, íconos propios, estados en cápsula y formularios agrupados.

## Funciones

| Función | Android | iOS |
| --- | --- | --- |
| Estado de conexión Wi‑Fi/BT (verde/azul, mixto en diagonal) | ✅ | ✅ |
| Sincronización automática del reloj de la cámara por Wi‑Fi (`GPVENDOR`) | ✅ | ✅ |
| Vista previa RTSP UDP en vivo | ✅ | ✅ |
| Biblioteca local + grabaciones de la microSD (listado paginado) | ✅ | ✅ |
| Miniaturas reales con caché en disco | ✅ | ✅ |
| Streaming de reproducción 320×240 con pausa, DVR y ±10 s | ✅ | ✅ |
| Captura de fotograma desde el reproductor | ✅ | ✅ |
| Descarga con progreso, cancelación y cola secuencial | ✅ | ✅ |
| Guardado en la app **y en la Galería** (MediaStore / Fotos) | ✅ | ✅ |
| Borrado individual (verifica firmware) | ⚠️ firmware no borra | ⚠️ firmware no borra |
| Reproductor local nativo | VideoView | AVPlayer |
| Ajustes del `Menu.xml` real (19 entradas, 18 editables) | ✅ | ✅ |
| Lectura/escritura con readback, rollback y cola offline | ✅ | ✅ |
| Capacidad de referencia microSD 2 GB–2 TB + alerta 95% | ✅ | ✅ |
| Diagnóstico de puertos locales | ✅ | ✅ |
| Formatear SD real (`0x207`, con espera/reconexión) | ✅ | ✅ |
| Exportar informe sanitizado | ✅ | ✅ |
| Control de música (Apple Music / MediaSession) | ✅ MediaSession | ✅ Apple Music |
| Descarga en segundo plano real (servicio en primer plano) | ✅ | limitado por iOS |
| Solicitud directa de red Wi‑Fi `Freedconn` | ✅ `WifiNetworkSpecifier` | manual |

### Limitaciones conocidas

- **Batería del intercom**: el R1‑Plus no expone BLE Battery Service (`180F/2A19`) y ni iOS ni Android publican la batería HFP clásica a apps de terceros. La app no inventa un porcentaje.
- **Streaming de reproducción**: la cámara entrega video sólo si se abre primero el RTSP UDP `?action=stream` y luego se envía `StartPlayback` por una conexión TCP GPSOCKET persistente que queda abierta. Es la combinación verificada; otras variantes (StartPlayback antes, HTTP MJPEG, TCP interleaved) no entregan cuadros y pueden dejar el LED verde fijo.
- **Siempre restaurar modo grabación**: toda operación de playback (listar, miniaturas, descargar, borrar, reproducir) debe volver a modo grabación (`(0,0,0)`); si se corta, la cámara queda trabada.
- **iOS en segundo plano**: `beginBackgroundTask` da pocos segundos extra; para descargas largas hay que dejar la app abierta. Android usa un servicio en primer plano y sigue con pantalla apagada.
- **Apple Music**: el controlador iOS sólo controla Apple Music (`systemMusicPlayer`), no otras apps. En Android se controla la sesión de medios activa mediante `MediaSession` y requiere acceso a notificaciones.
- **“Formatear SD” / borrado remoto**: en el firmware probado `20190722 18:36`, `(3,7)` responde ACK (`00 00`) pero el listado fresco sigue mostrando los archivos y `(3,8)` no responde. El formateo de menú `0x207` (con modo 3 y valor de 1 byte `00`) sí vacía la tarjeta (verificado: FAT32 de 64 GB quedó con 59 GB libres y sin archivos), pero deja la cámara sin responder hasta apagarla y encenderla. La app no envía ese comando en producción para no dejar el intercom colgado; verifica el borrado con listado fresco y avisa. Para formatear: menú físico de la cámara o lector, o usar el comando bajo tu propio riesgo con posterior power-cycle.
- **Firmware verificado**: `20190722 18:36` (R1‑Plus propio). Otros firmware pueden cambiar direcciones, respuestas o códigos de error.

## Estructura del repositorio

```
android/                     App Android nativa (Kotlin + Compose)
  app/src/main/java/...       Protocolo GPSOCKET, RTSP/RTP JPEG, estado, UI, servicios
  app/src/main/assets/        CameraMenu.xml de referencia
  app/src/test/               Pruebas JVM del códec, parser y ensamblador JPEG
ios/                         App iOS nativa (SwiftUI, iOS 17+)
  R1PlusApp/                  Vistas, protocolo, RTSP, reproductores, localización
  R1PlusAppTests/             Pruebas unitarias e integración
  project.yml                 Especificación XcodeGen
docs/PROTOCOL.md             Protocolo GPSOCKET, RTSP/RTP y notas de campo
docs/ARCHITECTURE.md         Arquitectura, concurrencia y decisiones de diseño
SECURITY.md                  Privacidad, contraseñas y reporte responsable
CONTRIBUTING.md              Cómo contribuir y qué no subir
```

## Compilar y probar Android

Requisitos: JDK 17, Android SDK 34 (`ANDROID_HOME` o `android/local.properties`), Gradle wrapper incluido (8.7).

```bash
cd android
./gradlew testDebugUnitTest
./gradlew assembleDebug
# APK: app/build/outputs/apk/debug/app-debug.apk
adb install -r app/build/outputs/apk/debug/app-debug.apk
adb shell am start -n com.gentleai.r1plus.android/.MainActivity
```

Permisos que pide la app: ubicación cercana / dispositivos cercanos y Bluetooth (estado y solicitud Wi‑Fi en Android 12+), notificaciones (servicio de descargas en segundo plano), y acceso a notificaciones si querés controlar la sesión de música.

1. Conectá el teléfono a la red Wi‑Fi del intercom (`Freedconn`) desde **Más > Conexión** o desde Ajustes > Wi‑Fi.
2. Tocá **Actualizar** en Dispositivo o **Conectar** en la conexión.
3. La primera vez que descargues un video, concedé el permiso de Fotos/Almacenamiento cuando corresponda; el archivo se guarda en Biblioteca y en `Movies/FreedConn` (Galería).

## Compilar y probar iOS

Requisitos: macOS, Xcode 15+, [XcodeGen](https://github.com/yonaskolb/XcodeGen), iOS 17+.

```bash
cd ios
xcodegen generate
xcodebuild test -project R1PlusApp.xcodeproj -scheme R1PlusApp \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro' \
  -testLanguage en CODE_SIGNING_ALLOWED=NO
# Abrí R1PlusApp.xcodeproj, elegí tu Team y ejecutá en tu iPhone
```

Las pruebas físicas están marcadas como omitidas si no hay dispositivo/cámara; están pensadas para correr con el R1‑Plus encendido y el teléfono en su red Wi‑Fi.

## Protocolo y detalles técnicos

Para adaptar la app a otro firmware o a otro intercom de la familia Generalplus, leé [`docs/PROTOCOL.md`](docs/PROTOCOL.md). Allí están:

- Framing GPSOCKET y puertos.
- Comandos de estado, menú, lectura/escritura de ajustes, listado, miniaturas, descarga, borrado y playback.
- Secuencia exacta para streaming en baja resolución y DVR.
- Formato de entradas de la microSD y consideraciones de 1‑based `fileNum`.
- Cómo restaurar modo grabación y evitar el LED verde fijo.
- Notas de Android (servicio en primer plano, MediaStore, MediaSession) e iOS (Keychain, Fotos, límites públicos).

## Seguridad y privacidad

- La contraseña Wi‑Fi se guarda sólo si el usuario lo pide: Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) en iOS y almacenamiento privado en Android; nunca se registra en logs ni se anuncia.
- No se incluyen credenciales, dispositivos, tokens ni capturas personales en este repositorio.
- No se usa firmware modificado, no se extraen/desencriptan binarios de terceros ni se usan APIs privadas.
- Para reportar un problema de seguridad, seguí [`SECURITY.md`](SECURITY.md).

## Contribuciones

Las mejoras son bienvenidas: soporte para más firmware, pruebas con dispositivos reales, traducciones, accesibilidad, optimización de descarga y documentación de nuevas respuestas del equipo. Leé [`CONTRIBUTING.md`](CONTRIBUTING.md) antes de abrir un PR. Evitá adjuntar `Menu.xml` con contraseña Wi‑Fi, capturas con datos personales, logs con IPs/SSID o binarios de firmware.

## Licencia

MIT — ver [`LICENSE`](LICENSE). Hecho con cariño por [@osanospa](https://github.com/osanospa) para que otros puedan adaptarlo a sus propios dispositivos y necesidades.
