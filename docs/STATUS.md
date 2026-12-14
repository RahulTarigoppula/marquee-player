# Marquee — implementation status

Written 2026-09-29, at the end of the first build pass. This is the honest ledger: what exists,
what was verified and how, what deviates from the plan and why, and what is still open.
`docs/IMPLEMENTATION-PROMPT.md` stays the normative spec; where this file records a deviation,
the deviation wins until the spec is edited to match.

## 1. What exists

| Tier | State | Verified by |
|---|---|---|
| **Engine** (`lib/engine/`, pure Dart) | moviehash, filename grammar (PTT port + anime), frozen scoring, leader state machine, tickets, timecodes, sync rule, detents, SRT→VTT, bias-light extraction, sentences | `dart test test/engine` — every §6 golden reproduces (A/D/C/B = 1414.09 / 414.71 / 232.96 / 63.61, the 2³² hash vector, the byte-exact CRLF+BOM VTT, the 152 px / 160 px detent pair…). Coverage gates pass: 100 % on hash/scoring/timecode/sync_rule/tickets, 95 % on the rest |
| **API** (`lib/api/`) | OpenSubtitles REST v1 client (sorted params, mandatory headers, 401/406/410/429 → typed failures, one Retry-After retry), Subdl client with an in-memory zip reader (traversal + 2 MB guards, anonymous download) | `dart test test/api` against `MockClient` + the shared fixtures |
| **DB** (`lib/db/`, drift) | the eight tables, hash cache with vanished-sidecar invalidation, resume (finished within 30 s), per-hash sync offsets, 24 h search cache, 180-day artwork sweep, app_state, export/import (merge, newer wins, no secrets) | `dart test test/db` on `NativeDatabase.memory()` |
| **App** (`lib/`) | Riverpod providers + `SessionNotifier` (player + leader + cache + sidecar), Lobby, Threading overlay, Auditorium (film gate, sync rule, folio, keyboard map, bias light, edge dimmers, long-press 2×, double-tap ±10 s, PiP), Booth sheet, Ticket Office (sign-in, languages, bulbs, export/import, licence trail), cue sheet from `design/cue-sheet.json`, frameless Windows window with persisted bounds, drag-and-drop, command-line open, Android "Open with" | `flutter analyze` — **no issues**; structural-law tests (engine purity, widgets never import `lib/api`/`lib/db`, one house tween) |
| **Android native** | manifest per §8.2, PKCS12 env signing, `marquee/content` (Open-with URI, stat, chunk reads for hashing `content://`), `marquee/pip`, adaptive icon, splash | XML parses; Kotlin reviewed by hand (no Android SDK on the build machine) |
| **Worker** (`worker/`) | §7.6 superset + three hardening fixes (see §3) | `npm test` — 104 tests, incl. "the key never leaks" after every case; `tsc`, Biome clean |
| **Lite** (`web/`) | see `web/README.md` | Vitest + build (see that README) |
| **CI/CD** | `ci.yml`, `pages.yml`, `release.yml`, `worker.yml`, `contract.yml`, Dependabot, parity / cue-sheet / secrets / licence / coverage checks | YAML parses; each check script run on this tree |

## 2. What could not be verified on the build machine

The machine that produced this pass has **Windows Smart App Control** enabled and **Developer Mode
off**. That blocks, by design, three things — none of them was worked around:

1. `flutter test` (it runs `impellerc.exe` to compile shaders, which Smart App Control refuses).
   Pure-Dart suites were therefore written against `package:test` and run with `dart test`; the
   three widget tests in `test/widgets/` have only been analysed, not executed. **CI runs all of
   them** with `flutter test`.
2. `flutter build windows` (plugin symlinks need Developer Mode).
3. The Workers test pool (`workerd.exe`) — the Worker suite runs in plain Node with a stubbed
   `fetch` and `caches.default` instead.

There is no Android SDK here either, so the APK is CI-built only (as the plan always intended).
**First action for the owner:** push to GitHub and read the `ci` run; then tag `v0.1.0`.

## 3. Deviations from the plan (all deliberate)

| # | Plan said | Built | Why |
|---|---|---|---|
| D1 | Flutter 3.47.0 | **3.47.5** in `.fvmrc` and every workflow | 3.47.5 is the stable that was actually installed and analysed against |
| D2 | `material_color_utilities ^0.11.0` | `^0.13.0` | Flutter 3.47 pins 0.13.0; 0.11 does not resolve |
| D3 | hash miss ⇒ stall, user taps "filename search" | hash miss ⇒ the **name search runs immediately** (free — search is unlimited), then the numeral stalls with the rows already listed; **no ticket is spent without a tap** | saves one click on every non-hash file while keeping "never download on a guess" |
| D4 | bias light: all-black when kept < 5 % | kept < **4 %** | a 64 × 36 frame cannot hold exactly 5 %, and the spec's own "single lamp" golden (a 5 % highlight) fails at 5 % |
| D5 | Worker listing byte-identical to §7.6 as written | §7.6 and DEPLOYMENT §4.3 **updated** to the hardened listing: streamed 2 MB cap (not just `Content-Length`), every upstream `fetch` failure → 502 `WorkerError {error:'upstream'}`, `Retry-After: 60` on the Worker's own 429 | the original let a chunked body bypass the cap and could return non-JSON errors |
| D6 | `flutter_soloud` sounds, `flutter_acrylic` Mica, `flutter_animate`, `grain.frag` | **not added** | sound is optional polish; Mica is decoration (the plan allows a flat Lobby); grain is a seeded `CustomPainter`. No dependency without a use |
| D7 | `P` = PiP in the Windows cue sheet | PiP is Android-only (a transport mark); the Windows cue sheet omits `P` | there is no desktop PiP; the cue-sheet test forbids listing a key the app ignores |
| D8 | engine tests import `flutter_test` | engine/api/db tests import `package:test` | lets them run under `dart test` too (see §2); `flutter test` runs them unchanged |
| D9 | drift data classes named after tables | `MediaRow`, `HashCacheRow`, `ResumeRow`, … | the default names collide with the engine models (`ResumePoint`, `MediaFile`) |
| D10 | `LobbyCard` in the DB layer | in `lib/engine/models/media.dart` | widgets may not import `lib/db` (structural law) — the test caught it |
| D11 | Subdl download inside the API layer only | `SessionNotifier` writes the extracted bytes through the same sidecar writer | one write path, one `.1` collision rule |
| D12 | Dart and TS engines behave identically | Agreed on auto-pick (first human row), score reasons (`HI ±30`, `downloads +x.xx`), folio dash for unknown/infinite/≤ 0 durations, SRT tag/arrow/trim handling and spoken zero. **Still different, on purpose:** the ticket strip (Dart: VIP with 0 left stays `VIP`, signed-in-unknown reads `SIGNED IN · TICKETS UNKNOWN` and login fills `remaining`; TS: `exhausted` and `20 TICKETS A DAY`, plus reset refill / 406 / user-info in the strip) and threading (Dart: a hash timeout falls through silently to a name search, `retry()` after a failed manual search re-runs the hash/name rung, the sweep loops each second, a download stall offers no filename search; TS: stalls with `timeout`, repeats the typed query, holds the sweep at `SWEEP_HOLD`, offers filename search) | each is listed with a reason in `scripts/parity-allow.json`; `check-parity.mjs --strict` keeps the list honest |

## 4. Still open (next pass, in priority order)

1. Watch the first `ci` / `release` runs and fix whatever the Linux/Windows runners disagree with.
2. `integration_test/` against real libmpv on `windows-latest` (§10.4) and the ffmpeg media
   fixtures (`scripts/make-fixtures.sh`, §10.3) — not started; the release workflow skips the step
   while the folder is absent.
3. Gate thumbnails (second `hwdec=no` player), marquee warm-up from TMDB artwork, TMDB posters,
   sounds (§3.9), MediaStore library scan on Android, SAF sidecar writes beside `content://` files
   (today they fall back to app storage, honestly labelled).
4. `tools/libmpv-windows.sha256` — needs the DLL from the first CI build.
5. Day-1 API spike answers (§9.1 0.2) into RESEARCH.md; the nightly contract run records them.
6. Align Dart and TS engine test names so `node scripts/check-parity.mjs --strict` passes.

## 5. Pass 2 (2026-10-18)

The first pass was green locally but **red on GitHub**: format gate tripped on build_runner output,
the token check ran `dart format` without a package config, Biome failed on UTF-8 mojibake
(PowerShell 5.1 rewrote files as cp1252), Playwright ran without a mocked API base, the Windows
release lacked the MSVC runtime, the APK check mis-read apksigner, and Pages was never enabled.
All fixed; see the commits of 2026-10-18.

| Area | What changed |
|---|---|
| CI/CD | tracked-file format gate; `--reporter github`; Windows release bundles the MSVC runtime and ships an **Inno Setup per-user installer** (Start menu, "Open with" for 15 video types) beside a portable zip; robust APK signature check with a debug-key note in the release notes; Pages skips with one warning when off; grouped monthly Dependabot |
| Screenshots | `test/screens` renders every room on Linux CI (`screenshots.yml`) to the `screenshots` branch — the review loop for a build machine that cannot run Flutter |
| Playback | ~25 runtime defects from a static audit (Android picker copied whole films to cache, film played under the leader, fullscreen trap, negative seeks, laggy bias light, focus loss, re-entrant open, resume fragility…) and an overlay player with volume/audio/subtitle/speed/picture/chapter/sleep menus, next-in-folder with Up next, thumbnails, single-instance Windows, PiP button |
| Lobby / Settings | thumbnail-led Lobby (hero, Continue watching, grid, Undo remove, Open URL); Settings in plain-language sections; component kit; repaint fixes |
| Lite | see web/README.md |

New deviations:

| # | Plan said | Built | Why |
|---|---|---|---|
| D13 | libass renders all subtitles | On **Android**, text subtitles whose language/script libass's single bundled font cannot draw are rendered by Flutter (`SystemFontSubtitles`, system fonts) with mpv's own subtitles hidden; bitmap subs stay with mpv | libass on Android sees one font file; loading `/system/fonts` would load every font into memory. ASS positioning is lost only for those tracks |
| D14 | bias light on by default | **off** by default, one unlocked JPEG every 3 s when on | the 500 ms full-resolution screenshot held the player lock and made seeks lag |
| D15 | resume "finished" = position 0 | finished stored as position = duration | a film closed at 0 s looked fully watched |
| D16 | zip-only Windows release | installer + portable zip | friends need Start menu and "Open with" |

Still open: C++ single-instance and Kotlin picker/PiP changes are verified only by CI compile
and real devices; Android has no folder-sibling "next episode" (needs a SAF tree grant);
Media Session / SMTC integration; seek-bar thumbnails.

## 6. Pass 3: v2.0 (2026-11-26)

The goal changed from "works" to "the player friends actually keep": a device library, the
controls people expect from VLC / MX Player, and the defects a read-only audit of v1.1 found.

| Area | What changed | Verified by |
|---|---|---|
| Audit | 21 findings from reading v1.1 against the package sources (media_kit, window_manager, file_picker). All 11 major ones are fixed: films waiting on subtitles, by-name auto-download, Booth search blanking the film, no orientation control, no audio focus, Back dead in Settings, dead-URL black screen, Android export, off-screen window restore, `singleTop` second instance, stale sign-in token | unit tests where pure (threading, playback rules); the rest by CI builds and the playback test |
| Library | `lib/engine/library.dart` (pure rules), MediaStore scan + permission + thumbnails through `marquee/content`, Windows folder scan in an isolate, background thumbnailer (one hidden player), Lobby Home / Library tabs | `dart test`, screenshot tests, CI APK + Windows builds |
| Player | picture adjust, sound profiles (`af`), second subtitle, repeat, skip-intro, details overlay, per-film prefs (`file_prefs`, schema 2), keep on top, seek preview, Android gestures / lock / orientation, audio focus (`audio_session`) | engine tests; screenshot tests; **real libmpv playback test on `windows-latest`** |
| Settings | sections split into files; every v2 preference; update check (`lib/api/updates.dart`, opt-in) | `dart test test/api`, screenshot tests |
| CI/CD | `playback.yml` (fixtures from ffmpeg, 6 engine tests + 1 whole-app test), installer smoke test, release gate split from the playback job, friendly asset names | green runs on main |

New deviations:

| # | Plan said | Built | Why |
|---|---|---|---|
| D17 | the leader holds the film until threading resolves | a stalled automatic search starts the film; the Booth carries the search on | subtitles are a convenience, the film is the point; offline and key-less builds stalled on every open |
| D18 | a name search auto-picks the best row | only a fingerprint hit is downloaded without a tap | a guess cost a ticket and wrote `.1.srt` copies |
| D19 | no update check at all | manual check, plus an opt-in daily one | sideloaded builds have no store to update them; default stays "no request" |
| D20 | MediaStore scan "someday" | shipped, with `READ_MEDIA_VIDEO` asked for only on a tap | it is the feature phones are judged by |

Still open: mpv-side behaviour of the new properties (`af` chains, `video-rotate`,
`secondary-sid`) is exercised only on real devices; Android Kotlin is compile-checked by CI, not
instrumented; ~~Media Session / lock-screen controls and background audio~~ (pass 4); casting;
SMB / DLNA.

## 7. Pass 4: v2.1 (2026-11-27)

Lock-screen controls and background sound on Android.

| Area | What changed | Verified by |
|---|---|---|
| Media session | `marquee/media` → `MediaChannel.kt`, `NowPlaying.kt` (one framework `MediaSession` + a `MediaStyle` notification), `PlaybackService.kt` (foreground only while the film plays, CPU wake lock, `stopWithTask`). Dart: `lib/engine/now_playing.dart` (what to send and when), `lib/platform/now_playing.dart`, `lib/state/now_playing.dart` (follows the session, routes the commands) | `dart test test/engine/now_playing_test.dart`; CI APK build; **the emulator smoke test** |
| Background sound | `Settings.backgroundPlay` (off by default); `app.dart` no longer pauses on `onPause` when it is on; a closed PiP window still pauses. media_kit already swaps to `vo=null` when the surface goes, so nothing in the player changed | the emulator smoke test covers the default (pause on screen off, play from a media key in the dark, position moves on) |
| CI | `release.yml` → `android-smoke`: the built x86_64 APK on an API 34 emulator, driven by `scripts/android-smoke.py` with adb only, asserting on `dumpsys media_session` / `dumpsys activity services` | the run itself; advisory for `publish`, like the playback job |

New deviations:

| # | Plan said | Built | Why |
|---|---|---|---|
| D21 | Android manifest: "no notifications" | one media-controls notification, two foreground-service permissions, still **no** `POST_NOTIFICATIONS` | sound behind the lock screen needs a foreground service, and Android requires a notification for one. Android 13+ shows a media session's controls without the permission, so Marquee never asks |
| D22 | a plugin (`audio_service`) for the session | ~450 lines of Kotlin on the framework `MediaSession` | the plugin wants its own cached engine and activity base class; the app already owns its channels (`marquee/pip`, `marquee/content`) and this keeps one engine, one activity |
| D23 | leaving the app pauses, always | a setting, off by default | a film is watched; a concert or a lecture is listened to |

Known limits: the picture is still decoded while only the sound is wanted (battery; `vid=no`
on background is the fix, untested); swiping the app out of Recents ends playback (by design:
the engine dies with the activity); Windows has no System Media Transport Controls card, only
the media keys.

## 8. Pass 5: v2.2 (2026-11-27)

"Is this the best it can be?" Two read-only reviews of 2.1, then the fixes. The answer to the
question was no, and one of the reasons was a defect shipped that morning.

| Area | What changed | Verified by |
|---|---|---|
| Background play | **2.1's setting did nothing**: media_kit's `Video` pauses on every app pause by default. `pauseUponEnteringBackgroundMode: false`; `HouseLights._paused` is the only pauser and handles a PiP close in either callback order | emulator: screen-off pause (now the shell's doing), play in the dark |
| Opening unseen | `VideoController` waits for a post-frame callback and Flutter draws none while paused, so lock-screen "next" and "Up next" hung for ever: `scheduleWarmUpFrame()` in `PlayerEngine`. The countdown moved from the card into `SessionNotifier` (`FilmSession.upNextAt`); the lock screen reads "loading" through it so the service never steps back | **emulator: "next" in the dark opens film 2; film 3 starts by itself when film 2 ends, screen still off** |
| Service | detach token, no stop before the pending start answers, wake lock renewal, kill the process when the activity dies under a playing film, audio-focus retry (Android 15), coalesced position updates, a 20 s limit on "loading", more `configChanges` | APK build; emulator run |
| Words and layouts | 18 findings from the looks review: plain sentences (`sentences.dart`, `tickets.dart`, the picker, the Booth), landscape menu sheet, touch guide, Earlier / Later, phone top bar, landscape Home, app-settings button, card tags and menus, segmented controls, light-theme seams | 149 screenshots (54 new), read after the run; widget tests |
| Speed | `naturalKey` (tokenise once), cached search folds, memoised titles; library cache through `Isolate.run`; lazy Home grid; cloud-file check off the UI isolate; `cache=auto` for local files; Beam ticker stops in the light theme; image cache cleared on entering the player | order proven identical on generated names; timings from scratch scripts on the dev laptop |
| Data | Windows database to `%APPDATA%` with WAL (`lib/db/location.dart`, `open.dart`); export / import of `file_prefs` and folders; watched marks past 200; thumbnail failure marks expire; `scale` filter probed, with a circuit breaker | 11 unit tests for the move; **installer run on a Windows runner: created under %APPDATA%, an old file carried over** |

New deviations:

| # | Plan said | Built | Why |
|---|---|---|---|
| D24 | cinema vocabulary everywhere ("print", "ticket office", "threading") | kept on the sign and in the code; every sentence a person reads is plain | the theme is charm on the marquee and an obstacle in an error message |
| D25 | database where drift_flutter puts it | Windows: `%APPDATA%\com.rahul\marquee\marquee.sqlite`, moved once | Documents is OneDrive on most Windows 11 PCs: the file was re-uploaded every five seconds of a film |

Still open (found by the reviews, not done):
- The picture is decoded while only sound is wanted (`vid=no` unseen). Needs a device: the
  emulator cannot show the picture at all (its GL refuses mpv's context), so nothing can prove
  the picture comes back.
- Neighbours are still computed once at load: an "Open with" at a cold start, before the first
  library scan, has no next episode until it is reopened (REVIEW #12 / #13, audit #20).
- Thumbnails are decoded at 640 px even for small list rows (`thumbnailImage(width:)` exists;
  its call sites and the screenshot harness do not use it yet).
- The Library does not re-check the video permission when the app returns while a film is open.
- Subtitles are drawn under the bottom bar while the timing rule is open.
- Windows System Media Transport Controls; casting; SMB / DLNA.
- **The picture on Android has never been seen by CI.** Every emulator screenshot shows the
  controls over a black picture. The video output code is unchanged since 1.1, which played on
  the owner's phone; that, not a test, is the evidence.

## 9. Pass 6: v2.3 (2026-12, branch `release/v2.3.0`, not on `main`)

The owner's verdict on 2.2 was "good, not great", with a target of twice as good in speed,
visual experience and usability. Three read-only reviews produced 37 GitHub issues (#22–#58,
milestone v2.3.0); nine implementers built them in two waves on disjoint files; an adversarial
review of the finished branch found one major and eight minor defects, fixed before close.

Branches (each a prefix of the next): `improve/playback-core`, `improve/library-engine`,
`improve/shell-and-settings`, `improve/home-and-library`, `improve/player`, then
`release/v2.3.0`. Pull request #59 carries the release branch; nothing is merged.

| Field | What changed | Verified by |
|---|---|---|
| Speed | the film starts when the LOCAL lookup answers (not the network); leading-edge state and optimistic seeks; keyframe-first jumps and live scrubbing; parallel subtitle searches; thumbnails four at a time; rooms cut; no closing JPEG before the next film | unit tests with fake ports and fake time; **timing marks read from the emulator's logcat: tap → play 46–56 ms warm, first picture ≈ 85 ms, Home back ≈ 30 ms; CI fails above 400 ms** |
| Visual | picture-led Home hero; the card-to-picture flight; a lit seek bar; `Appear` entrances and exits; picture-quality profiles with a frame-drop step-down; Flutter-drawn subtitles on Android; refresh-rate matching; 640 px frames, mosaics, caption buttons, day theme | 260 screenshots over picture-like fake frames, read after each run; real-Android screenshots from the emulator; mpv properties asserted on the Windows runner |
| Usability | carried speed / fit / languages per folder; next episode on Home; found subtitles in the menu; the subtitle panel beside the picture; library filters, kept scroll place, mark watched, hide folder; more Windows keys and a queue; Settings from the player; 39 languages; large text and screen readers | widget tests (about 890), screenshots at 130 % and 200 % text |

New deviations:

| # | Plan said | Built | Why |
|---|---|---|---|
| D26 | "the subtitles are there before the first frame" (the leader holds the film) | the film waits only for what is on the device; an online subtitle joins a second later | measured: the engine needs about 60 ms, the network 0.3–0.7 s per request and two or three requests in a row |
| D27 | libass draws every subtitle | on Android, plain-text subtitles are drawn by Flutter at screen resolution | media_kit ties the surface to the film's size, so libass text was stretched with a 480p or 720p picture |
| D28 | the 56 px film strip is the seek bar | a 6 px lit line that opens to the strip under the hand | the strip was the heaviest object on the picture |
| D29 | the sign is Home's hero | the film's own picture is; the sign keeps the empty state | nobody saw a picture on the screen people open most |

Still open after 2.3:
- **#46** drawing at screen resolution on Windows: written, off (`PlayerEngine.screenSizeOutput`).
  It crashed media_kit's native resize on the CI runner.
- #32's multi-select and delete; #44's "waking the disk" screen; #26's opt-in "same for this
  folder" download.
- Decoding the picture while only sound is wanted; Windows SMTC; casting; SMB / DLNA.
- **Nothing here has been seen on a real phone or a PC with a GPU.** The emulator draws the
  interface and proves state and timing; it still cannot draw the film's picture. Picture
  quality, the refresh-rate switch, keyframe scrubbing and the motion all need the device
  checklist in TESTING §17 (rows 21 on).

