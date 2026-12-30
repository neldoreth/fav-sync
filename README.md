# FavSync

Sincroniza los marcadores de Chrome, Edge y Firefox en macOS, con una web en tu propio servidor.

```
Chrome / Edge / Firefox  ──extensión──►  FavSync.app (Mac, 127.0.0.1:47613)  ──►  web (tu-servidor:8710)
```

- **App de Mac** (`mac/`): combina los cambios. Vive en la barra de menús.
- **Extensión** (`extension/`): lee y escribe los marcadores del navegador abierto. La app nunca escribe en los perfiles.
- **Servidor** (`server/`): copia de cada grupo y web para verlos y editarlos.

**Descarga e instrucciones paso a paso: https://neldoreth.github.io/fav-sync/**

Para publicar una versión: `./scripts/make-release.sh` y subir `build/release/*` más `favsync-firefox.xpi`
a una versión de GitHub (la landing enlaza siempre a la última).

## Requisitos

- macOS 26 (Tahoe) o posterior y Xcode 26 o posterior.
- Para la web, opcional: un equipo con Docker y Docker Compose.
- Solo para modificar la extensión de Firefox: Node.js y una cuenta de addons.mozilla.org.

## Instalar la app

    ./scripts/build-app.sh --install

**Permiso necesario:** activa FavSync en Ajustes → Privacidad y seguridad → Acceso total al disco y vuelve a abrirla;
sin él macOS no deja leer los perfiles. Con firma local, al recompilar macOS retira el permiso. Para evitarlo, crea en Acceso a Llaveros un certificado
autofirmado de «Firma de código» llamado `FavSync` (Asistente para Certificados → Crear un certificado);
`build-app.sh` lo usa si existe.

El asistente guía por: grupos y perfiles → copia de seguridad → servidor → extensiones → inicio automático.

### Chrome y Edge
En cada perfil: `chrome://extensions` (o `edge://extensions`) → Modo de desarrollador → Cargar descomprimida →
`~/Library/Application Support/FavSync/Extensiones/chromium`. Abre la extensión y pega el código de ese perfil.

### Firefox
En la app, «Extensiones» → **Descargar extensión de Firefox** (o desde la
[última versión](https://github.com/neldoreth/fav-sync/releases/latest)). En cada perfil: `about:addons` → ⚙ →
Instalar complemento desde archivo, y pega el código del perfil.

Solo si modificas la extensión tienes que firmarla tú:

    ./scripts/firmar-firefox.sh        # pide tus claves de addons.mozilla.org

Mozilla no permite usar un identificador registrado por otra cuenta: usa el tuyo con `FIREFOX_EXT_ID=favsync@tu-nombre`
y cambia la dirección de descarga en `FirefoxExtension.swift`.

## Cómo se comporta

- La primera vez **suma** los marcadores de todos los perfiles del grupo; no borra nada.
- Después se propagan altas, cambios, movimientos y borrados.
- Un navegador cerrado se pone al día al abrirse.
- Si de golpe desaparece más del 25 % (y más de 10 elementos), no se propaga hasta que lo confirmes.
- Copias en `~/Library/Application Support/FavSync/Copias`: diaria, antes de cada borrado (se guardan 100) y manuales.
- Sin servidor accesible, los navegadores siguen sincronizando entre sí.

No se sincronizan: separadores, carpetas inteligentes de Firefox (`place:`) ni los «marcadores móviles».
El «Menú de marcadores» de Firefox aparece en Chrome y Edge como una carpeta con ese nombre dentro de «Otros marcadores».

## Servidor

    rsync -a --exclude data --exclude tests --exclude __pycache__ server/ usuario@tu-servidor:fav-sync/
    ssh usuario@tu-servidor 'cd fav-sync && mkdir -p data && docker compose up -d --build'

La web tiene colecciones en árbol, vistas de lista, tarjetas y compacta, búsqueda (`/`) y arrastrar y soltar para
mover o reordenar. Los iconos los descarga el propio servidor de cada sitio guardado (sin servicios de terceros)
y los cachea en `data/icons`.

**Buscar enlaces muertos** comprueba desde el servidor los marcadores del grupo y deja elegir cuáles borrar. Vienen
marcados los que no admiten dudas (404, 410 o dominio inexistente); los que solo fallan desde el servidor (red local,
VPN, certificado, caída temporal) salen como «dudosos», sin marcar.

Datos en `fav-sync/data`; guarda las 50 versiones anteriores de cada grupo en `data/history`.
Va por HTTP y está pensado solo para la red local o la VPN: no lo publiques en internet tal cual.
Si olvidas la contraseña, borra `data/auth.json`, vuelve a crear el usuario y reconecta la app.

La web usa por defecto el usuario 1000 (`server/docker-compose.yml`); la carpeta `data` debe ser suya.
El primer usuario que se crea es el único: hazlo nada más arrancar.

## Pruebas

    swift test --package-path mac
    cd server && pip install -r requirements-dev.txt && python -m pytest
    PYTHON=/ruta/venv/bin/python NODE_PATH=/ruta/node_modules node e2e/run.mjs   # con la app cerrada

## Licencia

[MIT](LICENSE)
