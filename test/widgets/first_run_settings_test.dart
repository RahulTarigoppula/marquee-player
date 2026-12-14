// The settings a new install starts with: the device's language for subtitles, chosen once and
// saved; an install that already has settings keeps them whatever the device says.
// (The rule itself is pure and tested in test/engine/first_run_test.dart; this is the wiring.)
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:marquee/db/database.dart';
import 'package:marquee/engine/models/settings.dart';
import 'package:marquee/state/providers.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late MarqueeDatabase db;
  setUp(() => db = MarqueeDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  /// The app's providers over [db], on a device set to [device] (best language first).
  ProviderContainer on(List<String> device) {
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        deviceLanguagesProvider.overrideWithValue(device),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  test("a new install starts in the device's language and saves it at once", () async {
    final settings = await on(['hi-IN', 'en-IN']).read(settingsProvider.future);
    expect(settings.languages, ['hi', 'en']);
    expect((await db.readSettings()).languages, ['hi', 'en']);
    // Nothing else differs from the defaults.
    expect(settings.copyWith(languages: const ['en']), const Settings());
  });

  test('an English device starts in English alone', () async {
    expect((await on(['en-GB']).read(settingsProvider.future)).languages, ['en']);
  });

  test('the choice is made once: a later change of the device language leaves it alone', () async {
    await on(['hi-IN']).read(settingsProvider.future);
    final later = await on(['fr-FR']).read(settingsProvider.future);
    expect(later.languages, ['hi', 'en']);
  });

  test('an existing install keeps its saved list', () async {
    await db.writeSettings(const Settings(languages: ['ta'], seekStepSeconds: 15));
    final settings = await on(['hi-IN']).read(settingsProvider.future);
    expect(settings.languages, ['ta']);
    expect(settings.seekStepSeconds, 15);
  });

  test(
    'a change made before the stored settings arrive is made to them, not to defaults',
    () async {
      await db.writeSettings(const Settings(languages: ['ta'], seekStepSeconds: 15));
      final container = on(['hi-IN']);
      await container.read(settingsProvider.notifier).edit((s) => s.copyWith(beam: false));
      final stored = await db.readSettings();
      expect(stored.languages, ['ta']);
      expect(stored.seekStepSeconds, 15);
      expect(stored.beam, isFalse);
      expect(container.read(settingsProvider).value, stored);
    },
  );
}
