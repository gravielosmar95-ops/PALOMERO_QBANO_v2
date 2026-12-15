# PALOMERO QBANO

Aplicación Android para administración, registro, seguimiento y control de palomas.

**Plataforma:** Android (Flutter / Dart)  
**Dispositivo objetivo:** Samsung Galaxy A07  
**Idioma:** Español  

## Correcciones aplicadas (diciembre 2026)

### Alarmas con sonido real
- Canal de notificación actualizado a `palomero_health_alarm_clock_v7` (fuerza recreación del canal en Android).
- Se eliminan canales antiguos (v5/v6) al iniciar la app.
- Sonido de alarma regenerado más fuerte y con patrón de bip-bip claro.
- Permisos: `POST_NOTIFICATIONS`, `SCHEDULE_EXACT_ALARM`, `USE_FULL_SCREEN_INTENT`, `WAKE_LOCK`, `VIBRATE`, `RECEIVE_BOOT_COMPLETED`.
- Categoría `alarm` + `AudioAttributesUsage.alarm` + `fullScreenIntent`.

### Importación de copias ZIP
- Lectura del ZIP por ruta de archivo (más fiable que `withData` en archivos grandes).
- Búsqueda flexible de `datos_palomero.json`.
- Remapeo robusto de fotos y vídeos:
  - Por ruta relativa exacta
  - Por coincidencia parcial de ruta
  - Por nombre de archivo
- Mensajes de error más claros si el ZIP no es válido.
- Limpieza de la carpeta de restauración anterior antes de importar.

## Cómo generar la APK

1. Sube estos cambios al repositorio:
   ```
   https://github.com/gravielosmar95-ops/PALOMERO_QBANO
   ```
2. Ve a **Actions** → workflow **Construir APK PALOMERO QBANO**.
3. Ejecuta **Run workflow** (o haz push a `main`).
4. Cuando termine, descarga el artefacto **PALOMERO-QBANO-APK**.
5. Instala el `app-debug.apk` en el Galaxy A07.

### Primera instalación / prueba de alarmas
1. Abre la app y concede **todos** los permisos (notificaciones, alarmas exactas).
2. En Ajustes del teléfono → Aplicaciones → PALOMERO QBANO → Notificaciones:
   - Asegúrate de que el canal **Alarmas del palomar** tenga sonido activado y volumen alto.
3. Crea un recordatorio con fecha/hora 1-2 minutos en el futuro.
4. Bloquea la pantalla y espera. Debe sonar + vibrar + mostrar notificación a pantalla completa.

### Prueba de copia de seguridad
1. Exporta una copia (con al menos 1 paloma y 1 foto si es posible).
2. Borra datos de la app o reinstala.
3. Importa el mismo ZIP.
4. Verifica que las palomas, capturas, fotos y vídeos se recuperan.

## Estructura del proyecto

- `lib/main.dart` — código principal de la aplicación
- `pubspec.yaml` — dependencias
- `.github/workflows/build-apk.yml` — compilación automática de APK
- `android/app/build.gradle.kts` — configuración Android base

## Notas importantes

- Las alarmas dependen de permisos del sistema. En Samsung, revisa también **Ajustes → Batería → No optimizar** para esta app.
- Si el sonido sigue sin oírse: borra los datos de la app, reinstala la nueva APK y vuelve a conceder permisos. El canal v7 se crea limpio.
- La exportación e importación deben ser compatibles entre sí con esta versión.
