// What the Lobby can do: open a file, a link or a card; remove a card with an Undo window; the
// "Open link" dialog. Kept apart from the layout so the screen reads as a room, not as plumbing.
// (The menus, a card's among them, are in library_actions.dart.)
import 'dart:async';
import 'dart:io' show File;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../engine/episode.dart';
import '../../engine/models/media.dart';
import '../../platform/files.dart';
import '../../state/library.dart';
import '../../state/notice.dart';
import '../../state/open_flight.dart';
import '../../state/providers.dart';
import '../../state/session.dart';
import '../../state/thumbnails.dart';
import '../../theme/house.dart';
import '../../theme/tokens.dart';
import '../components/kit.dart';
import '../components/primitives.dart';

/// How long a removed card can be brought back before it really leaves the library.
const Duration kUndoWindow = Duration(seconds: 6);

/// A card's display title: the identified title, or the cleaned file name, with the episode
/// the file says it is ("Severance S02E03"), so two episodes of one show can be told apart.
String cardTitle(LobbyCard c) => withEpisodeTag(cardShowTitle(c), c.displayName);

/// The title alone, without the episode: Home's main picture sets it large and says the
/// episode in the small line above it.
String cardShowTitle(LobbyCard c) => c.title ?? cleanFileName(c.displayName);

/// [title] without [tag] at its end (`Severance S02E04` gives `Severance`); unchanged when the
/// tag is not there or is all there is.
String withoutEpisodeTag(String title, String? tag) {
  if (tag == null || !title.toUpperCase().endsWith(tag)) return title;
  final cut = title.substring(0, title.length - tag.length).trimRight();
  return cut.isEmpty ? title : cut;
}

String cleanFileName(String name) {
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  return stem.replaceAll(RegExp(r'[._]+'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// `1h 44m` / `48m`.
String runtimeText(int ms) {
  final m = (ms / 60000).round();
  if (m < 60) return '${m}m';
  return '${m ~/ 60}h ${(m % 60).toString().padLeft(2, '0')}m';
}

/// A play position as people say it: `42:10`, `1:02:10`.
String clockText(int ms) {
  final s = ms ~/ 1000;
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final sec = (s % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$sec' : '$m:$sec';
}

/// `MKV` from libmpv's `matroska,webm`, `MP4` from `mov,mp4,m4a,…` (for Details).
String? containerText(LobbyCard c) {
  final raw = c.container;
  if (raw == null || raw.isEmpty) return null;
  if (raw.startsWith('matroska')) return 'MKV';
  if (raw.contains('mp4')) return 'MP4';
  final ext = c.displayName.contains('.') ? c.displayName.split('.').last : '';
  if (ext.isNotEmpty && ext.length <= 4) return ext.toUpperCase();
  return raw.split(',').first.toUpperCase();
}

/// Part-way through: the same rule the session resumes by, so "Resume" always resumes.
bool isInProgress(LobbyCard c) => c.inProgress;

/// The resume position of [c], when it will resume.
int? resumeMs(LobbyCard c) => c.inProgress ? c.positionMs : null;

/// Removals wait out the Undo window before they touch the history, so "Remove" is never one
/// slip of a finger: the card hides at once and a notice offers Undo.
class PendingRemovals extends Notifier<Set<int>> {
  final _timers = <int, Timer>{};

  @override
  Set<int> build() {
    ref.onDispose(() {
      for (final t in _timers.values) {
        t.cancel();
      }
    });
    return const {};
  }

  /// [said] replaces the usual sentence where the menu line that led here used other words
  /// (the Library's "Forget where I stopped").
  void remove(LobbyCard card, {String? said}) {
    _timers[card.id]?.cancel();
    state = {...state, card.id};
    _timers[card.id] = Timer(kUndoWindow, () => unawaited(_commit(card.id)));
    ref
        .read(noticeProvider.notifier)
        .show(
          said ?? 'Removed ${cardTitle(card)} from your history.',
          actionLabel: 'Undo',
          onAction: () => undo(card.id),
          duration: kUndoWindow,
        );
  }

  void undo(int id) {
    _timers.remove(id)?.cancel();
    state = {...state}..remove(id);
  }

  Future<void> _commit(int id) async {
    _timers.remove(id);
    try {
      await ref.read(libraryActionsProvider).remove(id);
      await deleteThumbnail(ref, id);
    } on Object {
      // The row is already gone (or the database is closing): nothing to undo either way.
    }
    state = {...state}..remove(id);
  }
}

final pendingRemovalsProvider = NotifierProvider<PendingRemovals, Set<int>>(PendingRemovals.new);

Future<void> openPickedFile(WidgetRef ref) async {
  final session = ref.read(sessionProvider.notifier);
  final OpenedFile? f;
  try {
    f = await pickVideo();
  } on Object {
    ref.read(noticeProvider.notifier).show("The file picker couldn't open.");
    return;
  }
  if (f != null) await session.open(f);
}

/// Opens a Lobby card. [fromStart] forgets where it stopped first. A file that has moved gets
/// a plain sentence and a way to tidy up.
Future<void> openCard(WidgetRef ref, LobbyCard card, {bool fromStart = false}) async {
  final session = ref.read(sessionProvider.notifier);
  final notice = ref.read(noticeProvider.notifier);
  final pending = ref.read(pendingRemovalsProvider.notifier);
  final library = ref.read(deviceLibraryProvider.notifier);
  final remote = remoteSchemes.any((s) => card.locator.toLowerCase().startsWith('$s://'));
  OpenedFile? f;
  try {
    f = remote ? openedFromUrl(card.locator) : await fileFromPath(card.locator);
  } on Object {
    f = null;
  }
  if (f == null) {
    notice.show(
      'That file has moved or been deleted.',
      actionLabel: 'Remove',
      onAction: () => pending.remove(card),
    );
    return;
  }
  if (fromStart) {
    try {
      await library.forgetResume(card);
    } on Object {
      // It resumes instead: the "Start over" notice is still one tap away.
    }
  }
  // The file was looked at a moment ago ([fileFromPath]): the session need not look again.
  await session.open(f, verified: !remote);
}

/// The picture's place on screen, for the opening flight: the global rectangle of whatever
/// [key] is on. Null when it is not laid out (scrolled away, or not built yet).
Rect? globalRectOf(GlobalKey key) {
  final box = key.currentContext?.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return null;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// Announces the opening flight just before a film is opened from Home's main picture or a
/// card: the picture at [from] travels to where the film will be drawn. Without a [frame] or a
/// rectangle nothing flies, and the film opens as it does from the keyboard.
void startOpenFlight(WidgetRef ref, {required Rect? from, required File? frame, double? aspect}) {
  ref
      .read(openFlightProvider.notifier)
      .start(
        from: from ?? Rect.zero,
        frame: from == null ? null : frame,
        aspect: aspect == null || !aspect.isFinite || aspect <= 0 ? 16 / 9 : aspect,
      );
}

/// The shape (width / height) of the film behind [locator], when the device library has
/// measured it; null otherwise (the flight then takes 16:9).
double? filmAspect(WidgetRef ref, String locator) {
  final key = historyKey(locator);
  for (final i in ref.read(deviceLibraryProvider).value?.items ?? const <LibraryItem>[]) {
    if (historyKey(i.locator) != key) continue;
    final w = i.width, h = i.height;
    return w == null || h == null || w <= 0 || h <= 0 ? null : w / h;
  }
  return null;
}

/// Ctrl+F was pressed on Home: the Library tab is coming to the front and its search field
/// should take the keyboard once it exists. The Library takes the request ([take]) when its
/// field is on screen; nothing else reads it.
class SearchFocusRequest extends Notifier<bool> {
  @override
  bool build() => false;

  void ask() => state = true;

  /// True once per request. Never from inside a build.
  bool take() {
    if (!state) return false;
    state = false;
    return true;
  }
}

final searchFocusRequestProvider = NotifierProvider<SearchFocusRequest, bool>(
  SearchFocusRequest.new,
);

/// Asks for a video link and opens it.
Future<void> openUrl(BuildContext context, WidgetRef ref) async {
  final session = ref.read(sessionProvider.notifier);
  final house = House.of(context);
  final file = await showDialog<OpenedFile>(
    context: context,
    barrierColor: const Color(0xB3000000),
    builder: (_) => house.carry(const OpenUrlDialog()),
  );
  if (file != null) await session.open(file);
}

class OpenUrlDialog extends StatefulWidget {
  /// Pre-filled text (screenshots).
  final String? initialText;
  final bool showErrorInitially;
  const OpenUrlDialog({super.key, this.initialText, this.showErrorInitially = false});

  @override
  State<OpenUrlDialog> createState() => _OpenUrlDialogState();
}

class _OpenUrlDialogState extends State<OpenUrlDialog> {
  late final _text = TextEditingController(text: widget.initialText);
  String? _error;

  static const _invalid =
      "That doesn't look like a video link. It should start with http:// or https://.";

  @override
  void initState() {
    super.initState();
    if (widget.showErrorInitially && openedFromUrl(_text.text) == null) _error = _invalid;
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    final f = openedFromUrl(_text.text);
    if (f == null) {
      setState(() => _error = _text.text.trim().isEmpty ? 'Paste a link first.' : _invalid);
      return;
    }
    Navigator.of(context).pop(f);
  }

  @override
  Widget build(BuildContext context) {
    final p = House.paletteOf(context);
    return Dialog(
      insetPadding: const EdgeInsets.all(Tokens.space5),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.all(Tokens.space6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  LucideIcon('link', color: p.accent, size: 22),
                  const SizedBox(width: Tokens.space3),
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        'Open a link',
                        style: Txt.body(Tokens.textXl, p.ink, weight: FontWeight.w600),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: Tokens.space2),
              Text(
                'Play a video straight from the internet or your home server.',
                style: Txt.body(Tokens.textBase, p.inkMuted),
              ),
              const SizedBox(height: Tokens.space5),
              HouseField(
                controller: _text,
                label: 'Video link',
                hint: 'https://example.com/video.mp4',
                autofocus: true,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.go,
                error: _error,
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: Tokens.space6),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: Tokens.space3,
                runSpacing: Tokens.space3,
                children: [
                  HouseButton(
                    label: 'Cancel',
                    kind: ButtonKind.ghost,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  HouseButton(
                    key: const ValueKey('url-play'),
                    label: 'Play',
                    icon: 'play',
                    kind: ButtonKind.primary,
                    onPressed: _submit,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
