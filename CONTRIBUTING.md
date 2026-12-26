# Contribuir

¡Gracias por querer mejorar este proyecto! Está pensado para que otras personas lo adapten a sus propios intercoms y necesidades.

## Buenas prácticas

- Usá issues para reportar bugs o proponer funciones; incluí plataforma (Android/iOS), versión, firmware del intercom y pasos claros.
- Antes de enviar un PR, corré las pruebas:
  - Android: `cd android && ./gradlew testDebugUnitTest && ./gradlew assembleDebug`
  - iOS: `cd ios && xcodegen generate && xcodebuild test ... -testLanguage en CODE_SIGNING_ALLOWED=NO`
- Mantené el estilo existente (español principal en UI; nombres de código en inglés).
- Los cambios de protocolo deben documentarse en `docs/PROTOCOL.md` y cubrirse con pruebas sin dispositivo real cuando sea posible.
- Las pruebas físicas deben ser opt-in y nunca destructivas por defecto.

## Qué NO subir

- Contraseñas Wi‑Fi reales, tokens, capturas de Keychain, logs con SSID/IP/MAC personales o datos de dispositivos propios.
- Binarios de firmware, APKs de terceros, `Menu.xml` con valores Wi‑Fi sin redactar o material propietario que no puedas redistribuir.
- Credenciales de Apple Developer/Google, `local.properties`, `xcuserdata`, builds (`build/`, `.gradle/`, `DerivedData/`).

## Alcance y seguridad

- No agregues APIs privadas, jailbreak/root, explotación de vulnerabilidades ni flasheo de firmware.
- Cualquier operación destructiva sobre la microSD debe requerir confirmación explícita y no debe ejecutarse durante descargas o reproducción.
- Conservá siempre la restauración a modo grabación (`(0,0,[0])`) después de operaciones de playback.
- Si encontrás una vulnerabilidad, seguí `SECURITY.md` en lugar de abrir un issue público con detalles explotables.

## Licencia

Al contribuir aceptás que tus aportes se publiquen bajo la licencia MIT del repositorio.
