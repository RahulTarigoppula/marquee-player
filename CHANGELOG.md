# Changelog

All notable changes to Marquee are recorded here. Versions follow [SemVer](https://semver.org);
tags are `vX.Y.Z` and each one produces a GitHub Release (see `.github/workflows/release.yml`).

## [2.3.0] - unreleased (branch `release/v2.3.0`)

Three reviews of 2.2 (speed, visual experience, usability) became 37 issues (#22–#58). This
release is the work on them. Not on `main` until the owner says so.

### Speed
- **The film starts at once.** It no longer waits for the subtitle search: it plays as soon as
  the local lookup has answered, and a subtitle found online joins with one notice. The
  fingerprint and name searches go out together. (#22, #45)
- **Controls answer in the same frame** (they used to trail by 100 ms, a tap by 400 ms), and the
  playhead no longer snaps back after a seek. (#36, #29)
- **Seeking shows a picture straight away**: jumps go to the nearest keyframe, then land exactly;
  dragging the seek bar or swiping scrubs the picture live. (#37, #27)
- **Thumbnails** come four at a time on Android and without fixed waits on Windows. (#39)
- Rooms cut instead of cross-fading over the film's first frames; Home comes back with its
  pictures still there; the old film's last frame is not written before the next starts.
  (#42, #40, #41)
- **Measured**, by timing marks the app logs locally and CI reads on an Android emulator: tap to
  playing 48–55 ms on a warm open, first picture at about 85 ms, back to Home in 22 ms. CI fails
  if a warm open passes 400 ms. (#38)

### Visual experience
- **Home leads with the film's own picture** at full strength, not a sign over a tint. (#47)
- **The tapped card becomes the picture**: its frame flies to where the film will be and holds
  until the first frame is drawn. (#48)
- **A lit seek bar**: a thin amber line with a tungsten head that opens to the film strip under
  the hand. Overlays have entrances and exits. (#52, #53)
- **Picture quality** setting (Fast / Balanced / Best): dithering by default, so 10-bit films no
  longer band; debanding above. Steps down by itself if frames drop. (#49)
- **Android: subtitles drawn at screen resolution** by Flutter with a true outline and italics,
  instead of being stretched with the film. (#50)
- **Android: the screen's refresh rate follows the film** (24 fps on a 120 Hz mode), switchable.
  (#55)
- Sharper 640 px library frames that avoid black frames; folders as mosaics; one card size;
  real Windows caption buttons; a settled day theme. (#51, #56, #58)

### Usability
- **How you watch carries on**: speed, fill, audio and subtitle language are remembered for the
  folder. (#23)
- **Next episode on Home** when the last one is finished; episode numbers everywhere. (#25, #24)
- **Subtitles found online are one tap away** in the Subtitles menu, with a count on the button;
  the subtitle panel opens beside the picture so what is being styled stays visible.
  (#26, #54, #43)
- **Library**: keeps its place after a film; "Not watched yet" / "Started" / "New"; mark as
  watched; folder menu with hide. (#28, #32 in part)
- **Windows keys**: `V` subtitles, `Backspace` normal speed, `PageUp` / `PageDown` chapters,
  `Home` start, Enter on Home; several dropped files play as a queue. (#33)
- Settings and a hardware-decoding switch from inside the player; the can't-play card can retry
  without hardware decoding. (#34)
- All 39 subtitle languages, the phone's own first; a phone's first run offers "Show my
  videos". (#30, #31)
- Controls never hide from a screen reader; text scales to 200 %. (#35)

### Not in this release
- Drawing the picture at screen resolution on Windows (#46): built, switched off. It crashed
  media_kit on the CI runner.
- Multi-select and delete in the Library (#32, the rest); the "waking the disk" screen (#44,
  the rest).

## [2.2.0] - 2026-11-27

Two reviews of 2.1 (looks and ease of use; stability and speed), and the fixes.

### Fixed
- **"Keep playing in the background" did nothing in 2.1.** The video widget paused the film on
  every app pause, whatever the setting said. It works now.
- **"Next" from the lock screen, and the next episode, never started while nothing was on
  screen** (screen off, picture-in-picture, a minimised window). Both do now.
- Sound could play on after Marquee was swiped out of Recents. Closing a picture-in-picture
  window pauses in either order Android reports it. The film no longer restarts when a SIM
  registers or "bold text" is switched.
- On a phone held sideways, the start-of-film notice sat on top of the play button.
- Windows: a sleeping drive or an unreachable network share no longer freezes the Library.

### Changed
- **Plain words.** The subtitle picker, the download allowance and every error say what they
  mean: "Made for this exact file", "Matched by name — timing may be off", "5 subtitle
  downloads a day", "Marquee can't play this file." with Try again / Back to Home.
- **Subtitle timing** has Earlier / Later buttons, a sentence ("Subtitles show 0.35 s later.")
  and a visible Reset, beside the ruler.
- **Phone layouts.** Player menus are a full-height sheet when the phone is sideways (they
  showed three rows). Home shows its button in landscape. The top bar has an Open menu and
  full-width Home | Library tabs. A one-time guide shows the touch gestures (More › Touch
  gestures brings it back).
- **Library.** After a refused permission the button opens Android's app settings. Home no
  longer lists a film three times. Tags read "English subtitles ✓". Watched marks reach past
  the 200 most recent films.
- **Speed.** Sorting 2,000 videos by name: 173 ms → 6.5 ms (measured on the dev laptop);
  search and next/previous likewise. Home builds only the cards on screen. Local files no
  longer get a 128 MiB stream cache.
- **Windows: the database moved** from Documents (often inside OneDrive) to
  `%APPDATA%\com.rahul\marquee`, copied before the old file is removed. An older Marquee
  started afterwards will not see it.
- Export / import carries each film's own choices and (Windows) the library folders.
- The uninstaller closes only the installed copy, and asks it politely first.
- **CI:** the emulator run also presses "next" in the dark and waits for the next film to
  start by itself; the installer run checks where the database lands and that an old one is
  carried over.

## [2.1.0] - 2026-11-27

### Added
- **Lock-screen controls (Android).** While a film is open, play / pause, jump back and
  forward, previous / next and a seek bar are on the lock screen, in the notification shade
  and on headset or Bluetooth buttons. Tapping the card returns to the film.
- **Background sound (Android).** Settings → Playback → *Keep playing in the background*: the
  sound carries on when the screen goes off or another app is in front, and the next episode
  starts by itself. Off by default: leaving the app pauses the film, and the lock screen can
  start it again. Closing a picture-in-picture window always pauses.
- **CI:** the release build now runs the APK on an Android emulator (`scripts/android-smoke.py`):
  it opens a film through "Open with" and checks the media controls, the screen-off pause and
  play-in-the-dark through `dumpsys`.

### Changed
- Android declares `FOREGROUND_SERVICE` and `FOREGROUND_SERVICE_MEDIA_PLAYBACK`. The service is
  in the foreground only while a film plays. Still no notification permission: Marquee never
  asks for it, and its one notification is the media controls.

## [2.0.0] - 2026-11-26

### Added
- **Device library.** A Library tab beside Home: every video on the phone (MediaStore, by
  folder) or in the folders you add on Windows, with search, sort, thumbnails, resume bars,
  details, share / show in folder. Next and previous episode now work on Android too.
- **Picture controls:** rotate, zoom, brightness / contrast / saturation / gamma, deinterlace,
  beside the fit modes. **Sound:** voice / bass / treble / night profiles, loudness evening,
  inline audio delay. **Speed** up to 4× with a fine slider. **Repeat** one / folder.
- **Skip intro / recap / credits** from chapter titles. **Video details** overlay (`I`).
  **Keep on top** (`T`). A second subtitle track. Subtitle colour.
- **Seek preview** frame on the desktop seek bar; **swipe to seek**, pinch to fill, touch lock
  and picture-aware rotation on Android; audio focus (pauses for calls and unplugged
  headphones).
- **Per-film memory:** audio track, subtitle choice, picture adjustments.
- **Updates:** a private, opt-in check against GitHub Releases in Settings → About.
- **CI:** a real libmpv playback test on `windows-latest` (MKV / MP4 / HEVC, tracks, chapters,
  sidecar attach, resume through the real app); installer smoke test; `Marquee-Windows-Setup.exe`
  and `Marquee-Android.apk` on every release.

### Changed
- **A film never waits for subtitles.** When the automatic search stalls (offline, no key, no
  exact match, a timeout) the film starts and one sentence offers the Subtitle booth.
- **By-name search results are listed, not downloaded.** Only an exact fingerprint match is
  fetched without a tap; a typed or filename search shows rows to pick from, in the Booth,
  while the film keeps playing.
- Settings is split into sections with plain-language help; Back and Esc work there.
- The seek buttons and double-tap use the jump size you choose (5 / 10 / 15 / 30 s).

### Fixed
- Dead or unsupported links no longer show a black "playing" screen forever.
- Sidecar subtitles are no longer listed twice; "Play without subtitles" really turns them off.
- Android: "Export library" works; files of unknown size resume; "Open with" reuses the
  running app; "Load subtitle file" no longer shrinks the film into picture-in-picture.
- Windows: the window no longer restores off-screen or forgets it was maximised.
- An expired OpenSubtitles sign-in is dropped instead of stalling every search; signing in
  can no longer hang on "signing in".

## [1.1.0] - 2026-10-18

Playback fixes, overlay player, redesigned Lobby and Settings, installer, screenshot pipeline.
See docs/STATUS.md §5.

## [1.0.0]

### Added
- Flutter app for Windows + Android on media_kit/libmpv: Lobby, Threading leader, Auditorium
  (film gate, sync rule, keyboard cue sheet, bias light, gestures, PiP), Subtitle Booth, Ticket
  Office; zero-click hash-matched subtitles with sidecar + cache so a re-open costs no ticket.
- Pure-Dart engine with the §6 golden tables, OpenSubtitles + Subdl clients, drift database with
  export/import.
- Marquee Lite (`web/`): the same ritual in the browser through the Worker.
- `marquee-proxy` Cloudflare Worker (`worker/`): origin allow-list, server-side `Api-Key`, path
  allow-list, sorted query params, sign-in gate on `/download`, `/api/subtitle-file` with a
  streamed 2 MB cap, optional TMDB route, per-IP soft cap, no logging and no storage.
- CI (`ci.yml`), Pages, release, Worker deploy and nightly API contract workflows; Dependabot.
- Repo checks: Dart↔TS engine test parity report, keyboard cue-sheet generator for the README,
  secrets/telemetry grep, Dart licence allow-list, engine coverage gates.
- MIT `LICENSE` and the third-party licence trail in `LICENSES/` (LGPL-2.1, LGPL-3.0, libass ISC,
  OFL-1.1, Lucide ISC).

## [0.1.0] — planned

First usable release: Windows zip and split-per-ABI Android APKs from one tag, Marquee Lite live on
GitHub Pages behind the Worker. Toolchain pinned to Flutter 3.47.5.
