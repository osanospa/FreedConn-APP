# Seguridad y privacidad

## Qué guarda la app

- **Contraseña Wi‑Fi**: solo si el usuario decide guardarla. En iOS se almacena en Keychain con `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`; en Android en `SharedPreferences` privadas de la app. Nunca se escribe en logs, informes ni notificaciones.
- **Capturas y grabaciones**: se guardan en el almacenamiento local de la app y, al descargar, se copia una versión a la galería del sistema (Fotos / MediaStore).
- **Metadatos**: listado remoto y miniaturas se cachean localmente para uso sin conexión.
- **Diagnóstico**: sólo consulta los endpoints locales conocidos; no escanea la red.

## Qué no hace

- No flashea firmware ni modifica binarios del intercom.
- No usa APIs privadas de iOS/Android ni jailbreak/root.
- No envía datos a servidores externos; todo el procesamiento es local.
- No incluye credenciales, identificadores de dispositivos ni capturas personales en este repositorio.

## Reportar una vulnerabilidad

Abrí un [security advisory privado](https://github.com/osanospa/freedconn-r1plus-ride-console/security/advisories/new) en GitHub o contactá a [@osanospa](https://github.com/osanospa) sin publicar datos sensibles en un issue público. Incluí versión de la app, plataforma, pasos de reproducción y el impacto; no adjuntes contraseñas Wi‑Fi reales, capturas con datos personales ni logs sin sanitizar.
