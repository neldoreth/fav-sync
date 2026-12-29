# FavSync

Sincroniza marcadores de Chrome, Edge y Firefox (macOS) con una web autoalojada. Uso e instalación en `README.md`.
Se trabaja en español (interfaz, comentarios y documentación). El repositorio es público: nada de IPs,
usuarios, correos ni claves; lo particular de cada instalación va en `CLAUDE.local.md` (ignorado por git).

## Arquitectura

- `mac/Sources/FavSyncCore/Engine.swift`: fusión a tres bandas. Cada réplica (perfil o servidor) guarda `base`
  (lo que tenía) y `sent` (lo que se le pidió); solo es cambio del usuario un valor distinto de ambos.
- `Hub.swift`: coordina grupos, extensiones y servidor. `Bridge.swift`: WebSocket en `127.0.0.1:47613`.
- `Browsers.swift`: lee los perfiles. La app **nunca** escribe en ellos; solo la extensión, por la API de marcadores.
- `extension/`: cliente mínimo. Manda el árbol y aplica órdenes. Un manifiesto para Chromium y otro para Firefox.
- `server/`: FastAPI. No fusiona; guarda cada grupo con número de revisión (409 si está atrasado). La web es JS sin
  dependencias (CSP `default-src 'self'`). `/api/icon` solo pide sitios que ya están en los marcadores.

## Comandos

    swift test --package-path mac          # FAVSYNC_LOCAL=1 lee además los perfiles reales (sin escribir)
    ./scripts/build-app.sh [--install]
    cd server && python -m pytest
    PYTHON=… NODE_PATH=… node e2e/run.mjs  # necesita la app cerrada (usa el puerto 47613)

- Interfaz: macOS 26 con Liquid Glass (`Theme.swift`, `Views.swift`). Icono por capas en `assets/AppIcon.icon`.

## Publicar

- `scripts/make-release.sh` genera `FavSync.dmg` (universal), `favsync-servidor.zip` y sumas en `build/release`.
  Toda versión debe llevar esos ficheros y `favsync-firefox.xpi` con esos nombres: la app y la landing (`docs/`,
  GitHub Pages) enlazan a `releases/latest/download/…`.
- Sin certificado «Developer ID Application» no se notariza y el usuario debe pulsar «Abrir igualmente».

## Invariantes que no hay que romper

- La primera sincronización de una réplica solo suma.
- Borrados masivos (>25 % y >10) se retienen hasta que el usuario decide.
- Las órdenes van numeradas (`seq`/`ack`): una foto anterior a la última tanda se ignora, o se duplicarían marcadores.
- Un estado ilegible no se sustituye por uno vacío.

## Trampas conocidas

- macOS bloquea la lectura de perfiles sin Acceso total al disco (la terminal puede tenerlo y la app no).
- `build-app.sh` firma con el certificado `FavSync` del llavero si existe. Sin él la firma es ad-hoc y al recompilar
  se pierde el permiso (hay que quitar la app de la lista y volver a añadirla).
- Mozilla no firma dos veces la misma versión: subir `version` en `manifest.firefox.json`.
- La app descarga el `.xpi` de la última versión de GitHub: al cambiar la extensión hay que firmarla y publicar una
  versión nueva con el fichero llamado exactamente `favsync-firefox.xpi` (toda versión posterior debe incluirlo).

## Sin probar o pendiente

- Extensión en Firefox y Edge con navegadores reales (la prueba e2e usa Chromium).
- Revisar en pantalla el modo oscuro y las secciones Copias y Perfiles de la ventana principal.
