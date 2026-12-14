// The `?` sheet of keyboard shortcuts (the "cue sheet" in code) — generated from
// design/cue-sheet.json, the single source of truth.
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/providers.dart';
import '../../theme/house.dart';
import '../../theme/tokens.dart';

class Cue {
  final String id;
  final List<String> keys;
  final String action;
  const Cue(this.id, this.keys, this.action);
}

List<Cue> parseCueSheet(String json) {
  final j = jsonDecode(json) as Map<String, Object?>;
  return [
    for (final c in (j['cues']! as List).cast<Map<String, Object?>>())
      Cue(c['id']! as String, (c['keys']! as List).cast<String>(), c['action']! as String),
  ];
}

final cueSheetDataProvider = FutureProvider<List<Cue>>(
  (ref) async => parseCueSheet(await rootBundle.loadString('design/cue-sheet.json')),
);

// Words, not arrow glyphs: Geist Mono has no arrows (they rendered as boxes).
String prettyKey(String k) => k
    .replaceAll('ArrowLeft', 'Left')
    .replaceAll('ArrowRight', 'Right')
    .replaceAll('ArrowUp', 'Up')
    .replaceAll('ArrowDown', 'Down')
    .replaceAll('MediaPlayPause', 'Media Play')
    .replaceAll('MediaTrackNext', 'Media Next')
    .replaceAll('MediaTrackPrevious', 'Media Prev')
    .replaceAll('PageUp', 'Page Up')
    .replaceAll('PageDown', 'Page Down')
    .replaceAll('Escape', 'Esc');

class CueSheet extends ConsumerWidget {
  const CueSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = House.paletteOf(context);
    final cues = ref.watch(cueSheetDataProvider).value ?? const [];
    return GestureDetector(
      onTap: () => ref.read(cueSheetProvider.notifier).set(false),
      child: ColoredBox(
        color: p.bg.withValues(alpha: 0.9),
        // Scrolls: the cues overflow a phone and the 720×480 minimum window.
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(Tokens.space4),
            child: Container(
              constraints: const BoxConstraints(maxWidth: 640),
              padding: const EdgeInsets.all(Tokens.space6),
              decoration: BoxDecoration(
                color: p.bgElevated,
                border: Border.all(color: p.border),
                borderRadius: BorderRadius.circular(Tokens.radiusMd),
                boxShadow: Tokens.shadow3,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // The words the menu row and the `?` button use for it.
                  Semantics(
                    header: true,
                    child: Text(
                      'Keyboard shortcuts',
                      style: Txt.body(Tokens.textXl, p.ink, weight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(height: Tokens.space4),
                  Wrap(
                    runSpacing: Tokens.space2,
                    children: [
                      for (final c in cues)
                        SizedBox(
                          width: 300,
                          child: Row(
                            children: [
                              SizedBox(
                                width: 124,
                                child: Text(
                                  c.keys.map(prettyKey).join(' / '),
                                  style: Txt.mono(Tokens.textSm, p.accent),
                                ),
                              ),
                              Expanded(
                                child: Text(c.action, style: Txt.body(Tokens.textSm, p.ink)),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
