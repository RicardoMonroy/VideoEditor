<p align="center"><img src="assets/icon/colibri.png" width="128" alt="Colibrí"></p>

# Colibrí

El colibrí es el único pájaro que puede quedarse inmóvil en el aire y moverse con precisión
hacia adelante o hacia atrás: justo lo que hace falta para detenerse en el frame exacto y cortar.

Editor de video sencillo, libre (GPLv3) y multiplataforma: pocas funciones, bien hechas.
Recorte y unión precisos al frame, audio, textos, stickers, pixelado con seguimiento automático,
velocidad, rotación, color, fundidos, subtítulos y exportación con presets.

Hecho con Flutter; la vista previa usa [media_kit](https://pub.dev/packages/media_kit) (libmpv)
y todo el procesamiento, FFmpeg. Plan y fases: [docs/PLAN.md](docs/PLAN.md).

## Plataformas

| Sistema | Estado | FFmpeg |
|---|---|---|
| Linux | Principal, probado (Arch) | El del sistema (`ffmpeg`, `ffprobe`) |
| Android 7+ | Probado (Lenovo Tab, Android 11) | Incluido (`ffmpeg_kit_flutter_new`) |
| Windows 10+ | Se compila en CI, sin probar a mano | `ffmpeg.exe`/`ffprobe.exe` junto al ejecutable |
| macOS 12+ | Se compila en CI, sin probar a mano | Incluido (`ffmpeg_kit_flutter_new`) |

## Desarrollo (Linux)

Requiere el SDK de Flutter 3.47 y, en Arch:

```bash
sudo pacman -S --needed clang cmake ninja pkgconf gtk3 mpv ffmpeg
```

Ejecutar y probar:

```bash
flutter run -d linux
flutter test
```

Android (con el teléfono o tablet conectado por USB):

```bash
flutter run -d android
```

## Compilar para todos los sistemas

Desde Linux no se pueden compilar binarios de Windows ni de macOS. El workflow
[.github/workflows/build.yml](.github/workflows/build.yml) los compila en las máquinas de GitHub
solo al crear una etiqueta `v*` (p. ej. `git tag v0.2.0 && git push --tags`) o a mano desde la pestaña *Actions*,
para no gastar minutos en cada push;
y deja cada build como artefacto descargable:

- `colibri-linux-x64.tar.gz`
- `colibri-android` (APKs por arquitectura, firmados con la clave de depuración)
- `colibri-windows-x64.zip` (incluye FFmpeg GPL de [BtbN](https://github.com/BtbN/FFmpeg-Builds))
- `colibri-macos.zip` (sin firmar: la primera vez, clic derecho → Abrir)

## Licencia

GPLv3 (ver [LICENSE](LICENSE)). Las builds incluyen FFmpeg compilado con componentes GPL (x264, etc.).
