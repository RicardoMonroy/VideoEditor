# VideoEditor — Plan

Editor de video simple, libre (GPLv3) y multiplataforma. Pocas funciones, bien hechas.
Prioridad: Linux (Arch) y Android. Windows y Mac al final. Sin iOS.

## Stack

- UI: Flutter.
- Vista previa: `media_kit` (libmpv).
- Procesamiento/exportación: FFmpeg detrás de una sola función `runFfmpeg(args)`.
  - Linux/Windows: binario `ffmpeg` del sistema (`Process`).
  - Android/macOS: `ffmpeg_kit_flutter_new` (build GPL completa).
- Proyecto: archivo JSON `.vproj` con rutas a los medios (no copia los archivos).

## Modelo de línea de tiempo

- 1 pista de video principal, magnética (sin huecos). Cada clip = fuente + entrada/salida + velocidad + rotación + volumen/mute del audio original.
- Overlays sin límite (texto, sticker/imagen, pixelado, subtítulo): inicio, fin, capa, keyframes de posición/tamaño.
- Audio extra sin límite (música, efectos, voz): posición en la línea, recorte, volumen, fades. Carriles automáticos.

## Vista previa = exportación

- Texto y stickers: Flutter los rasteriza a PNG; FFmpeg los compone con `overlay` + `enable='between(t,a,b)'`.
- Pixelado: shader en vista previa; `crop`+`scale`+`overlay` con posición interpolada al exportar.

## Fases

0. Base: app Flutter Linux + Android, backend FFmpeg, modelo de proyecto (guardar/abrir).
1. Recorte y unión: importar, reproductor con avance por frame, manijas con lupa, dividir, borrar fragmento, unir, exportar MP4.
2. Audio: mute original, volumen, importar/recortar audio, desfase, grabar voz, forma de onda.
3. Overlays: texto, stickers/imágenes, pixelado con keyframes.
4. Velocidad, rotación, transiciones (`xfade`), filtros básicos, títulos.
5. Subtítulos (SRT + editor), exportar frame como imagen, presets de exportación.
6. Seguimiento automático de pixelado (OpenCV CSRT genera keyframes).
7. Builds Windows y Mac.
