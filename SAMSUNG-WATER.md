# Samsung Health y Agua en wger Android

Rama local samsung-water basada en 2.1.2. Prototipo experimental de uso local. No publicar el SDK de Samsung, la APK ni información personal. El SDK de Samsung requiere una licencia independiente y registro para distribuir aplicaciones.

## Compilación y prueba

Usar Flutter 3.47.7 y Android SDK 37.0. Usar JDK 21. Obtener [Samsung Health Data SDK 1.1.0](https://developer.samsung.com/health/data/overview.html) bajo su propia licencia. Extraer `1.1.0/libs/samsung-health-data-api-1.1.0.aar` como `android/app/libs/samsung-health-data.aar` (excluido de Git). Con Flutter en el PATH, ejecutar desde la raíz del proyecto

```sh
flutter pub get
flutter build apk --debug --target-platform android-arm64
```

La compilación genera una app local de prueba llamada wger Agua. Para comprobar solo la lógica de importación usar flutter test test/features/health.

El paquete de depuración de wger tiene el sufijo .debug. Conservar la app oficial y sus datos. Verificar permisos y conexión al servidor desde el dispositivo físico antes de activar la prueba. No activar en paralelo dos importadores de Health Connect sobre la misma cuenta. Samsung exige permisos y autorización de la app. El conector solicita solo lectura de WATER_INTAKE.

En ajustes de sincronización de salud, activar Agua · Samsung Health. Se requiere una categoría personalizada única Agua en ml y Health Connect disponible en Android. Puede dejarse desactivado el interruptor de importación general en el fork si la app oficial ya importa las demás métricas. La primera activación solicita consentimiento. Las siguientes ejecuciones aprovechan la sincronización manual y al abrir o reanudar wger con el intervalo de 15 minutos si hay una sincronización general reciente. No existe un servicio permanente en segundo plano.

El conector consulta el día local y los seis anteriores. Guarda el total por día mediante el repositorio de mediciones y PowerSync. Se usa source=user con extra_data.origin de Samsung y un UUID determinista por categoría y día. Las entradas manuales se respetan. Una lectura vacía, cero o permiso revocado no elimina registros antiguos. Si se borran todas las tomas de un día, revisar ese día manualmente. El resumen de resultados corresponde a escrituras locales, no confirma la llegada al servidor.

## Versiones

Las versiones del fork son etiquetas SemVer con prefijo `v` (por ejemplo `v2.2.0-beta.1`); las etiquetas sin prefijo son de wger. La etiqueta fija el nombre de versión y el número de commits fija el versionCode, sin tocar `pubspec.yaml`.

Al subir la etiqueta, el workflow `wger Agua` analiza, prueba y compila en los runners de GitHub. Si todo pasa, crea la release. No usa secretos: su APK es solo de comprobación, con firma de depuración y sin el SDK de Samsung.

Un equipo propio detecta la release, compila la APK con el SDK, la firma y la sube a una tienda F-Droid privada. El SDK, la clave de firma y el token de la tienda están solo en ese equipo. Esa APK no se adjunta a la release porque contiene el SDK. La versión publicada usa el identificador `de.wger.flutter.agua`.

## Validación física pendiente

Comparar una toma real con el total del reloj, Samsung Health, la vista de mediciones y el API local. Repetir dos sincronizaciones sin cambios, corregir la cantidad en Samsung Health y comprobar que el ID se mantiene. Probar sin red, volver a conectar, revisar la cola PowerSync y verificar que no hay duplicados ni cambios de fecha. Desactivar el interruptor y revocar el permiso para detener futuras lecturas. No eliminar datos ni desinstalar con subidas pendientes.

Documentación oficial en https://developer.samsung.com/health/data/process.html
