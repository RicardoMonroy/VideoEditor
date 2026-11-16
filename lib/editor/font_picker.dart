import 'package:flutter/material.dart';

import '../model/project.dart';
import '../services/fonts.dart';
import 'stickers.dart';

/// Lets the user pick an installed font, each name drawn in its own typeface.
/// Returns the family, '' for the app's default font, or null if cancelled.
Future<String?> pickFont(BuildContext context, String? current) => showDialog<String>(
      context: context,
      builder: (context) => _FontDialog(current: current),
    );

class _FontDialog extends StatefulWidget {
  const _FontDialog({required this.current});
  final String? current;

  @override
  State<_FontDialog> createState() => _FontDialogState();
}

class _FontDialogState extends State<_FontDialog> {
  String _q = '';

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Tipografía'),
        contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        content: SizedBox(
          width: 420,
          height: 460,
          child: Column(children: [
            TextField(
              autofocus: true,
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search_rounded), hintText: 'Buscar'),
              onChanged: (v) => setState(() => _q = v.toLowerCase()),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: FutureBuilder<List<String>>(
                future: systemFonts(),
                builder: (context, s) {
                  final all = s.data;
                  if (all == null) return const Center(child: CircularProgressIndicator());
                  final list = [for (final f in all) if (f.toLowerCase().contains(_q)) f];
                  return ListView.builder(
                    itemCount: list.length + 1,
                    itemBuilder: (context, i) {
                      final family = i == 0 ? null : list[i - 1];
                      return ListTile(
                        selected: family == widget.current,
                        title: Text(family ?? 'Predeterminada', style: TextStyle(fontFamily: family, fontSize: 18)),
                        subtitle: family == null ? null : Text('Aa Bb Cc 123 ¡Hola!', style: TextStyle(fontFamily: family)),
                        onTap: () => Navigator.pop(context, family ?? ''),
                      );
                    },
                  );
                },
              ),
            ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar'))],
      );
}

/// Sticker catalog by group; tapping one calls [onPick] with its key.
class StickerGallery extends StatelessWidget {
  const StickerGallery({super.key, required this.onPick});
  final void Function(String key) onPick;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final (group, items) in stickerGroups) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
          child: Text(group, style: Theme.of(context).textTheme.labelLarge),
        ),
        Wrap(spacing: 4, runSpacing: 4, children: [
          for (final MapEntry(key: key, value: def) in items.entries)
            Tooltip(
              message: def.label,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => onPick(key),
                child: Container(
                  width: def.aspect > 1.2 ? 88 : 52,
                  height: 52,
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(10)),
                  // Same painter as the preview/export, so the tile shows the real sticker.
                  child: CustomPaint(
                    painter: _StickerTile(OverlayItem(
                      kind: OverlayKind.sticker,
                      from: Duration.zero,
                      to: Duration.zero,
                      w: 1,
                      h: 1,
                      keys: [Keyframe(Duration.zero, 0, 0)],
                      sticker: key,
                      color: def.color,
                    )),
                  ),
                ),
              ),
            ),
        ]),
      ],
    ]);
  }
}

class _StickerTile extends CustomPainter {
  _StickerTile(this.o);
  final OverlayItem o;

  @override
  void paint(Canvas canvas, Size size) => paintSticker(canvas, size, o);

  @override
  bool shouldRepaint(_StickerTile old) => old.o.sticker != o.sticker;
}
