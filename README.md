<p align="center"><img src="assets/icon/colibri.png" width="128" alt="Colibrí"></p>

# Colibrí

El colibrí es el único pájaro que puede quedarse inmóvil en el aire y moverse con precisión
hacia adelante o hacia atrás: justo lo que hace falta para detenerse en el frame exacto y cortar.

Editor de video sencillo, libre (GPLv3) y multiplataforma: pocas funciones, bien hechas.

<p align="center">
  <img src="docs/screenshots/editor.png" width="74%" alt="Colibrí en escritorio: medios, vista previa, ajustes y línea de tiempo">
  <img src="docs/screenshots/vertical.png" width="22%" alt="Colibrí en vertical, como en el teléfono">
</p>

## Qué hace

- **Cortar y unir al frame exacto.** Divide en el cursor, ajusta inicio y fin con las manijas,
  reordena clips arrastrándolos e inserta tomas nuevas en medio.
- **Imágenes entre tomas.** Una imagen puede ir encima del video o como clip a pantalla completa
  en la línea de tiempo (por ejemplo, una tarjeta de información).
- **Recortar el área.** Quédate solo con una parte del cuadro, útil para videos con la toma
  arriba o abajo y relleno en el resto. Atajos para mitad superior, mitad inferior y cuadrado.
- **Velocidad, rotación y color.** Brillo, contraste, saturación y blanco y negro.
- **Transiciones sencillas.** A negro, a blanco, disolver, deslizar y barrido, entre clips o al final.
- **Audio.** Silenciar o ajustar el sonido original, desfase, pistas extra de música o efectos
  con fundidos, grabación de voz y forma de onda.
- **Textos y tarjetas.** Negrita, cursiva, tamaños y colores dentro del mismo texto,
  fuentes del sistema, fondo con esquinas y sombra, ícono o imagen, y animación de entrada.
- **Stickers e imágenes.** 76 stickers vectoriales (avisos, memes, cómic, flechas, reacciones,
  viaje) que se pueden mover, escalar y girar.
- **Pixelado con seguimiento.** Tapa caras o placas, y Colibrí sigue el objeto automáticamente.
- **Subtítulos.** Importa un `.srt`, edítalos y dales estilo propio.
- **Exportar.** Original, 1080p, 720p, 480p, WhatsApp (ajusta el tamaño) o solo audio MP3,
  además de guardar un cuadro como imagen.
- **Proyectos.** Biblioteca con guardado automático, panel de medios y deshacer/rehacer.

La vista previa muestra lo mismo que sale en la exportación: textos, stickers y subtítulos se
dibujan con el mismo código en ambos casos.

## Descargar

Las versiones están en [Releases](https://github.com/RicardoMonroy/VideoEditor/releases):

| Sistema | Archivo | Notas |
|---|---|---|
| Linux x64 | `colibri-linux-x64.tar.gz` | Necesita `mpv` (libmpv) y `ffmpeg` del sistema |
| Android 7+ | `colibri-android-arm64-v8a.apk` | Casi todos los teléfonos; `armeabi-v7a` para equipos viejos |
| Windows 10+ | `colibri-windows-x64.zip` | Incluye FFmpeg; sin probar a mano |
| macOS 12+ | `colibri-macos.zip` | Sin firmar: la primera vez, clic derecho → Abrir; sin probar a mano |

### Instalar en Linux

Requiere `mpv` y `ffmpeg` (en Arch: `sudo pacman -S mpv ffmpeg`). Para que aparezca en el
lanzador de aplicaciones:

```bash
mkdir -p ~/.local/share/colibri && tar -xzf colibri-linux-x64.tar.gz -C ~/.local/share/colibri
```

```bash
cat > ~/.local/share/applications/dev.rmonroy.colibri.desktop <<EOF
[Desktop Entry]
Type=Application
Name=Colibrí
GenericName=Editor de video
Exec=$HOME/.local/share/colibri/colibri %f
Icon=$HOME/.local/share/colibri/data/flutter_assets/assets/icon/colibri.png
Categories=AudioVideo;Video;AudioVideoEditing;
StartupWMClass=dev.rmonroy.colibri
EOF
```

### Atajos de teclado (escritorio)

| Tecla | Acción |
|---|---|
| Espacio | Reproducir / pausar |
| ← / → | Un cuadro atrás / adelante |
| Shift + ← / → | Un segundo atrás / adelante |
| S | Dividir en el cursor |
| I / O | Recortar el inicio / el final del clip hasta el cursor |
| Supr | Borrar lo seleccionado |
| Ctrl + Z / Ctrl + Y | Deshacer / rehacer |
| R | Grabar voz |
| Ctrl + rueda | Acercar o alejar la línea de tiempo |

## Plataformas

| Sistema | Estado | FFmpeg |
|---|---|---|
| Linux | Principal, probado (Arch, Hyprland) | El del sistema (`ffmpeg`, `ffprobe`) |
| Android 7+ | Probado (Lenovo Tab, Pixel) | Incluido (`ffmpeg_kit_flutter_new`) |
| Windows 10+ | Se compila en CI, sin probar a mano | `ffmpeg.exe`/`ffprobe.exe` junto al ejecutable |
| macOS 12+ | Se compila en CI, sin probar a mano | Incluido (`ffmpeg_kit_flutter_new`) |

## Desarrollo (Linux)

Hecho con Flutter. La vista previa usa [media_kit](https://pub.dev/packages/media_kit) (libmpv) y
todo el procesamiento, FFmpeg. Plan y fases: [docs/PLAN.md](docs/PLAN.md).

Requiere **Flutter 3.47.8**, la versión fijada en [mise.toml](mise.toml) y en CI. Con Flutter 3.50
la vista previa queda en negro en Linux: el motor nuevo deja a media_kit sin contexto EGL.
En Arch:

```bash
sudo pacman -S --needed clang cmake ninja pkgconf gtk3 mpv ffmpeg
```

Ejecutar y probar:

```bash
flutter run -d linux
```

```bash
flutter test
```

Android, con el teléfono o la tablet conectados por USB:

```bash
flutter run -d android
```

## Publicar una versión

El workflow [.github/workflows/build.yml](.github/workflows/build.yml) compila Linux, Android,
Windows y macOS en las máquinas de GitHub. Corre solo al subir una etiqueta `v*`, o a mano desde
la pestaña *Actions*, para no gastar minutos en cada push.

1. Sube la versión en `pubspec.yaml` (por ejemplo `version: 0.2.0+2`) y haz commit.
2. Crea y sube la etiqueta: `git tag v0.2.0 && git push origin main v0.2.0`.
3. Al terminar los cuatro builds, el job `release` crea el Release con los archivos y notas
   generadas a partir de los commits.

Los artefactos de cada ejecución se borran a los 3 días, para no llenar el almacenamiento de
Actions; los archivos se quedan en el Release.

## Licencia

GPLv3 (ver [LICENSE](LICENSE)). Las builds incluyen FFmpeg compilado con componentes GPL (x264, etc.).
