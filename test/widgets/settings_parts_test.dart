// Settings' own pieces: the language picker that offers every language the app can name, the
// picture rows in Playback, the list of hidden folders, and a card's dress by day.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/engine/models/settings.dart';
import 'package:marquee/engine/sentences.dart';
import 'package:marquee/state/library.dart';
import 'package:marquee/state/providers.dart';
import 'package:marquee/theme/house.dart';
import 'package:marquee/theme/tokens.dart';
import 'package:marquee/ui/ticket_office/library_section.dart';
import 'package:marquee/ui/ticket_office/parts.dart';
import 'package:marquee/ui/ticket_office/playback_section.dart';

/// Settings as a value that changes when it is edited: no database.
class _Settings extends SettingsNotifier {
  final Settings initial;
  _Settings([this.initial = const Settings()]);
  @override
  Future<Settings> build() async => initial;
  @override
  Future<void> save(Settings s) async => state = AsyncData(s);
}

Widget _room(
  Widget child, {
  Settings settings = const Settings(),
  List<String> device = const ['en-US'],
  List<Override> extra = const [],
  bool matinee = false,
}) => ProviderScope(
  overrides: [
    settingsProvider.overrideWith(() => _Settings(settings)),
    deviceLanguagesProvider.overrideWithValue(device),
    ...extra,
  ],
  child: MaterialApp(
    home: House(
      palette: matinee ? Tokens.matinee : Tokens.auditorium,
      matinee: matinee,
      house: const AlwaysStoppedAnimation(1),
      reducedMotion: true,
      child: Scaffold(
        body: SingleChildScrollView(
          child: Center(child: SizedBox(width: 600, child: child)),
        ),
      ),
    ),
  ),
);

/// The subtitle-language picker bound to the settings, as Settings › Subtitles binds it.
class _SubtitleLanguages extends ConsumerWidget {
  const _SubtitleLanguages();

  @override
  Widget build(BuildContext context, WidgetRef ref) => LanguagePicker(
    selected: ref.watch(settingsValueProvider).languages,
    allowEmpty: false,
    semanticPrefix: 'Subtitle language',
    onChanged: (l) => editSettings(ref, (s) => s.copyWith(languages: l)),
  );
}

Settings _settingsOf(WidgetTester t, Type under) =>
    ProviderScope.containerOf(t.element(find.byType(under))).read(settingsValueProvider);

void main() {
  group('the language picker', () {
    testWidgets('offers every language the app can name', (t) async {
      await t.pumpWidget(_room(const _SubtitleLanguages()));
      await t.pump();
      for (final name in kLanguageNames.values) {
        expect(find.text(name), findsOneWidget, reason: name);
      }
      // The eighteen that could not be chosen before 2.3 are among them.
      for (final name in ['Greek', 'Hebrew', 'Thai', 'Vietnamese', 'Ukrainian', 'Punjabi']) {
        expect(find.text(name), findsOneWidget);
      }
    });

    testWidgets("puts the chosen ones first, then the device's, then the rest by name", (t) async {
      await t.pumpWidget(
        _room(
          const _SubtitleLanguages(),
          settings: const Settings(languages: ['ta', 'en']),
          device: const ['hi-IN', 'en-IN'],
        ),
      );
      await t.pump();
      Offset at(String name) => t.getTopLeft(find.text(name));
      // One row holds the first few: left to right is the order.
      expect(at('Tamil').dy, at('English').dy);
      expect(at('English').dy, at('Hindi').dy);
      expect(at('Tamil').dx, lessThan(at('English').dx));
      expect(at('English').dx, lessThan(at('Hindi').dx));
      // Then by name: Arabic before Bengali before Chinese, wherever the rows break.
      bool before(String a, String b) =>
          at(a).dy < at(b).dy || (at(a).dy == at(b).dy && at(a).dx < at(b).dx);
      expect(before('Hindi', 'Arabic'), isTrue);
      expect(before('Arabic', 'Bengali'), isTrue);
      expect(before('Bengali', 'Chinese'), isTrue);
      expect(before('Urdu', 'Vietnamese'), isTrue);
    });

    testWidgets('a tapped language is chosen where it stands: nothing jumps under the finger', (
      t,
    ) async {
      final handle = t.ensureSemantics();
      await t.pumpWidget(_room(const _SubtitleLanguages()));
      await t.pump();
      final greek = t.getTopLeft(find.bySemanticsLabel('Subtitle language Greek'));
      final first = t.getTopLeft(find.bySemanticsLabel('Subtitle language English, 1st choice'));

      await t.tap(find.text('Greek'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(_settingsOf(t, _SubtitleLanguages).languages, ['en', 'el']);
      expect(t.getTopLeft(find.bySemanticsLabel('Subtitle language Greek, 2nd choice')), greek);
      expect(t.getTopLeft(find.bySemanticsLabel('Subtitle language English, 1st choice')), first);

      // Tapped again it is removed; the last language cannot be.
      await t.tap(find.text('Greek'));
      await t.pump();
      await t.tap(find.text('English'));
      await t.pump();
      expect(_settingsOf(t, _SubtitleLanguages).languages, ['en']);
      handle.dispose();
    });
  });

  group('Settings › Playback › Picture', () {
    Future<void> open(WidgetTester t) async {
      await t.pumpWidget(_room(const PlaybackSection()));
      await t.pump();
      await t.ensureVisible(find.text('Picture quality'));
      await t.pump();
    }

    /// Scrolls [label] into view, taps it and lets the control settle.
    Future<void> choose(WidgetTester t, String label) async {
      await t.ensureVisible(find.text(label));
      await t.pump();
      await t.tap(find.text(label));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
    }

    testWidgets('offers Fast, Balanced and Best above Hardware decoding', (t) async {
      await open(t);
      for (final label in ['Fast', 'Balanced', 'Best']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(
        t.getTopLeft(find.text('Picture quality')).dy,
        lessThan(t.getTopLeft(find.text('Hardware decoding')).dy),
      );
      // Balanced is the default, and says in a sentence what it is for.
      expect(_settingsOf(t, PlaybackSection).pictureQuality, PictureQuality.balanced);
      expect(find.textContaining('Right for most devices'), findsOneWidget);

      await choose(t, 'Best');
      expect(_settingsOf(t, PlaybackSection).pictureQuality, PictureQuality.best);
      expect(find.textContaining('Step down to Balanced'), findsOneWidget);

      await choose(t, 'Fast');
      expect(_settingsOf(t, PlaybackSection).pictureQuality, PictureQuality.fast);
      expect(find.textContaining('The least work for your device'), findsOneWidget);
    });

    testWidgets('a phone can stop the screen matching the video', (t) async {
      await open(t);
      expect(_settingsOf(t, PlaybackSection).matchRefreshRate, isTrue);
      await choose(t, 'Match the screen to the video');
      expect(_settingsOf(t, PlaybackSection).matchRefreshRate, isFalse);
    });

    testWidgets('a PC is not offered a switch for its screen', (t) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await open(t);
        expect(find.text('Picture quality'), findsOneWidget);
        expect(find.text('Match the screen to the video'), findsNothing);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  group('hidden folders', () {
    testWidgets('are listed by name with a way back', (t) async {
      final handle = t.ensureSemantics();
      await t.pumpWidget(
        _room(
          const HiddenFoldersGroup(),
          extra: [
            hiddenFolderPathsProvider.overrideWithValue(const [r'D:\Shows\Severance', 'Download']),
          ],
        ),
      );
      expect(find.text('Hidden folders'), findsOneWidget);
      expect(find.text('Severance'), findsOneWidget);
      expect(find.text(r'D:\Shows\Severance'), findsOneWidget);
      // A folder whose name is its whole path is written once.
      expect(find.text('Download'), findsOneWidget);
      expect(find.text('Show again'), findsNWidgets(2));
      expect(find.bySemanticsLabel('Show Severance in the Library again'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('take no room while nothing is hidden', (t) async {
      await t.pumpWidget(_room(const HiddenFoldersGroup()));
      expect(find.text('Hidden folders'), findsNothing);
      expect(t.getSize(find.byType(HiddenFoldersGroup)).height, 0);
    });
  });

  testWidgets('by day a group of settings is a lighter card with a shadow', (t) async {
    await t.pumpWidget(
      _room(const SettingsGroup(title: 'Picture', children: [SizedBox(height: 20)]), matinee: true),
    );
    final card =
        t
                .widget<Container>(
                  find
                      .descendant(of: find.byType(SettingsGroup), matching: find.byType(Container))
                      .first,
                )
                .decoration!
            as BoxDecoration;
    expect(card.color, Tokens.matinee.bgElevated);
    expect(card.boxShadow, isNotEmpty);
  });
}
