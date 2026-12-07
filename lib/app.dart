// The app shell: one room at a time, ONE AnimationController for the house lights, and the
// opening flight (the tapped card's picture becoming the film) drawn above the rooms.
import 'dart:async';
import 'dart:io' show FileSystemEntity, Platform;

import 'package:clock/clock.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'engine/filename.dart';
import 'engine/models/settings.dart';
import 'platform/files.dart';
import 'platform/marks.dart';
import 'platform/pip.dart';
import 'platform/window.dart';
import 'state/display_mode.dart';
import 'state/library.dart';
import 'state/notice.dart';
import 'state/now_playing.dart';
import 'state/open_flight.dart';
import 'state/providers.dart';
import 'state/session.dart';
import 'state/thumbnails.dart';
import 'state/updates.dart';
import 'theme/house.dart';
import 'theme/tokens.dart';
import 'ui/auditorium/auditorium_screen.dart';
import 'ui/components/room.dart';
import 'ui/lobby/lobby_screen.dart';
import 'ui/ticket_office/ticket_office_screen.dart';

/// The most decoded pictures Home may keep on a phone (Flutter's own limit is 100 MB). A
/// card's picture is a fraction of a megabyte, so the whole first screen stays decoded while
/// a film plays and Home comes back complete; next to a video decoder's several hundred
/// megabytes this is small.
const int kAndroidImageCacheBytes = 48 << 20;

/// How long the room being left takes to fade away above the player's.
const Duration kRoomToFilm = Duration(milliseconds: 160);

class MarqueeApp extends ConsumerWidget {
  const MarqueeApp({super.key});

  /// Two themes exist; each is built once, so a rebuild never hands MaterialApp a "new" one
  /// (which would animate every themed widget for 200 ms).
  static final _themes = <bool, ThemeData>{};
  static ThemeData _theme(bool matinee) => _themes[matinee] ??= marqueeTheme(
    matinee ? Tokens.matinee : Tokens.auditorium,
    matinee: matinee,
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // ONLY what decides the light: a volume save or a subtitle setting never rebuilds the app.
    final lobbyTheme = ref.watch(settingsValueProvider.select((s) => s.lobbyTheme));
    final inAuditorium = ref.watch(roomProvider.select((r) => r == Room.auditorium));
    final platformDark = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    final matinee =
        !inAuditorium &&
        switch (lobbyTheme) {
          LobbyTheme.matinee => true,
          LobbyTheme.auditorium => false,
          LobbyTheme.auto => !platformDark && skyPhaseAt(clock.now()) == SkyPhase.day,
        };
    return MaterialApp(
      title: 'Marquee',
      debugShowCheckedModeBanner: false,
      theme: _theme(matinee),
      home: HouseLights(palette: matinee ? Tokens.matinee : Tokens.auditorium, matinee: matinee),
    );
  }
}

class HouseLights extends ConsumerStatefulWidget {
  final HousePalette palette;
  final bool matinee;
  const HouseLights({super.key, required this.palette, required this.matinee});

  @override
  ConsumerState<HouseLights> createState() => _HouseLightsState();
}

class _HouseLightsState extends ConsumerState<HouseLights> with SingleTickerProviderStateMixin {
  // THE one tween: --house 1 → 0 over 900 ms on --ease-house. Everything lit reads it.
  late final AnimationController houseController = AnimationController(
    vsync: this,
    duration: Tokens.durHouse,
    value: 1,
  );
  late final Animation<double> _house = CurvedAnimation(
    parent: houseController,
    curve: Tokens.easeHouse,
  );
  bool _dragOver = false;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_globalKeys);
    // Backgrounded (Home, the app switcher, a call) or hidden: keep the resume point honest.
    // The device library notes when the app left, and looks for new videos after a while away.
    _lifecycle = AppLifecycleListener(
      onPause: _paused,
      onHide: () {
        _saveResume();
        _away();
      },
      onInactive: () {
        if (Platform.isAndroid) _saveResume();
        _away();
      },
      onResume: () => ref.read(deviceLibraryProvider.notifier).cameBack(),
    );
    onWindowClosing = () => ref.read(sessionProvider.notifier).close(toLobby: false);
    // The library's start-up scan begins once the Lobby's first frame is on screen, whichever
    // tab is open (the player asks it for the next episode too).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(deviceLibraryProvider);
    });
    // The once-a-day update check (opt-in, off by default) only exists once this is read.
    ref.read(autoUpdateCheckProvider);
    // Android: the lock screen, the notification shade and headset buttons follow the film.
    ref.read(nowPlayingProvider);
    // Android: the screen's refresh rate follows the film too. Listened to, not just read: a
    // provider that something watched and then let go would stop following the session.
    ref.listenManual(displayModeProvider, (_, _) {});
    // A PiP window that closes is followed at once by the app stopping: remember when, so
    // [_paused] can tell "the viewer closed the film" from "the screen went off".
    ref.listenManual(pipProvider, (was, now) {
      if (!(was ?? false) || now) return;
      _pipEndedAt = clock.now();
      // Android may stop the app BEFORE it says the window has gone: [_paused] then saw a PiP
      // window and left the film alone. A window that goes while the app is already unseen
      // was closed (going back to full screen makes the app visible first).
      final life = WidgetsBinding.instance.lifecycleState;
      if (life == AppLifecycleState.paused || life == AppLifecycleState.hidden) {
        ref.read(sessionProvider.notifier).pauseUnseen();
      }
    });
    // Home's pictures stay decoded behind a film, so Home comes back whole instead of card by
    // card. A phone gets a bound, set once; a PC has the memory and keeps Flutter's own.
    if (Platform.isAndroid) {
      PaintingBinding.instance.imageCache.maximumSizeBytes = kAndroidImageCacheBytes;
    }
    ref.listenManual(roomProvider, (was, room) {
      if (was == Room.auditorium && room == Room.lobby) {
        // Home arrives through a fade that starts from nothing: its first frame builds it and
        // lays it out, the one after is the first that draws it. Marked after that one.
        final frames = WidgetsBinding.instance;
        frames.addPostFrameCallback((_) {
          frames.addPostFrameCallback((_) => mark(Mark.lobbyFrame));
        });
      }
      _homeReady();
    });
    _homeWatch
      ..add(ref.listenManual(lobbyViewProvider, (_, _) => _homeReady()))
      ..add(ref.listenManual(libraryProvider, (_, _) => _homeReady()));
    _homeReady();
  }

  DateTime? _pipEndedAt;

  bool _homeMarked = false;
  final _homeWatch = <ProviderSubscription<Object?>>[];

  /// Marks the first time Home shows its content after start-up: the same "not loading" the
  /// Lobby itself goes by (lobby_screen.dart), noted after the frame that draws it.
  void _homeReady() {
    if (_homeMarked || ref.read(roomProvider) != Room.lobby) return;
    final view = ref.read(lobbyViewProvider);
    final library = ref.read(libraryProvider);
    final onLibrary = view.value?.tab == LobbyTab.library;
    final loading =
        (!view.hasValue && !view.hasError) ||
        (!onLibrary && !library.hasValue && !library.hasError);
    if (loading) return;
    _homeMarked = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => mark(Mark.homeReady));
    // Not from inside their own callback: the two listeners are let go a moment later.
    scheduleMicrotask(_stopHomeWatch);
  }

  void _stopHomeWatch() {
    for (final sub in _homeWatch) {
      sub.close();
    }
    _homeWatch.clear();
  }

  void _away() => ref.read(deviceLibraryProvider.notifier).wentAway();

  /// Android: stopped (Home without PiP, the screen off, a closed PiP window) means unseen, so
  /// the film pauses, unless Settings says its sound carries on. A PiP window on screen only
  /// makes the app inactive, never paused; closing that window is always "stop", whatever the
  /// setting. This is the ONLY place a film is paused for being unseen: the Video widget's own
  /// pause-in-background is switched off (PictureLayer), or the setting could never work.
  void _paused() {
    _saveResume();
    _away();
    if (!Platform.isAndroid) return;
    final ended = _pipEndedAt;
    final pipClosed = ended != null && clock.now().difference(ended) < const Duration(seconds: 2);
    if (pipClosed || !ref.read(settingsValueProvider).backgroundPlay) {
      ref.read(sessionProvider.notifier).pauseUnseen();
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_globalKeys);
    _stopHomeWatch();
    _lifecycle.dispose();
    onWindowClosing = null;
    houseController.dispose();
    super.dispose();
  }

  void _saveResume() => unawaited(ref.read(sessionProvider.notifier).saveResumeNow());

  /// Ctrl+O opens a film from any room (and replaces the one playing).
  bool _globalKeys(KeyEvent e) {
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.keyO) return false;
    if (!HardwareKeyboard.instance.isControlPressed) return false;
    unawaited(() async {
      final f = await ref.read(pipProvider.notifier).withoutAutoEnter(pickVideo);
      if (f != null) await ref.read(sessionProvider.notifier).open(f);
    }());
    return true;
  }

  void _applyHouse(bool down, bool reduced) {
    houseController.duration = reduced ? const Duration(milliseconds: 240) : Tokens.durHouse;
    if (down) {
      unawaited(houseController.reverse());
    } else {
      unawaited(houseController.forward());
    }
  }

  Future<void> _drop(DropDoneDetails d) async {
    setState(() => _dragOver = false);
    final paths = [
      for (final f in d.files)
        if (f.path.isNotEmpty) f.path,
    ];
    if (paths.isEmpty) return;
    unawaited(focusWindow());
    final session = ref.read(sessionProvider.notifier);
    final videos = [
      for (final path in paths)
        if (!isSubtitleFile(path)) path,
    ];
    if (videos.isEmpty) {
      // A subtitle dropped on the picture attaches to the film; anywhere else it is no film.
      if (ref.read(sessionProvider) != null) {
        await session.loadSubtitleFile(paths.first);
      } else {
        ref.read(noticeProvider.notifier).show('Drop a video first, then its subtitles.');
      }
      return;
    }
    // One video opens as it always has. Several, or a folder, play in the order they were
    // dropped (a folder: its videos by name), with Next and Previous moving through them.
    if (videos.length == 1 && !await FileSystemEntity.isDirectory(videos.single)) {
      await session.openLocator(videos.single);
    } else {
      await session.openQueue(videos);
    }
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final room = ref.watch(roomProvider);
    ref.listen(houseDownProvider, (_, down) {
      _applyHouse(down, reduced);
      // Keep-awake belongs to the Video widget: it holds the wakelock only WHILE PLAYING.
      if (Platform.isAndroid) {
        unawaited(
          SystemChrome.setEnabledSystemUIMode(
            down ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
          ),
        );
      }
      if (!down) unawaited(ref.read(pipProvider.notifier).setAutoEnter(enabled: false));
    });
    ref.listen(fullscreenProvider, (_, full) => unawaited(setFullscreen(full)));

    final inAuditorium = room == Room.auditorium;
    final palette = inAuditorium ? Tokens.auditorium : widget.palette;
    SystemChrome.setSystemUIOverlayStyle(
      (widget.matinee && !inAuditorium ? SystemUiOverlayStyle.dark : SystemUiOverlayStyle.light)
          .copyWith(
            statusBarColor: const Color(0x00000000),
            systemNavigationBarColor: const Color(0x00000000),
          ),
    );

    // Android Back: the Lobby lets the app close, once it has stepped out of a library search
    // or folder; the Auditorium (overlays, then the film) and the Ticket Office (a section,
    // then the room) each handle their own.
    final lobbyStep = ref.watch(lobbyCanGoBackProvider);
    return PopScope(
      canPop: room == Room.lobby && !lobbyStep,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && ref.read(roomProvider) == Room.lobby) {
          ref.read(libraryBrowseProvider.notifier).back();
        }
      },
      child: House(
        palette: palette,
        matinee: widget.matinee && !inAuditorium,
        house: _house,
        reducedMotion: reduced,
        // Every InkWell/InkResponse/TextField needs a Material ancestor; there is no Scaffold.
        child: Material(
          type: MaterialType.transparency,
          child: ColoredBox(
            color: palette.bg,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Column(
                  children: [
                    if (Platform.isWindows && !ref.watch(fullscreenProvider))
                      WindowBar(
                        // The strip names the video while the player has the room.
                        title: inAuditorium
                            ? ref.watch(sessionProvider.select((s) => s?.displayTitle))
                            : null,
                      ),
                    Expanded(
                      child: DropTarget(
                        onDragEntered: (_) => setState(() => _dragOver = true),
                        onDragExited: (_) => setState(() => _dragOver = false),
                        onDragDone: (d) => unawaited(_drop(d)),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            RoomSwitcher(room: room, dragOver: _dragOver),
                            // Above the rooms, never in their way: it takes no touch.
                            const FlightLayer(),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                NoticePill(raised: inAuditorium),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One room at a time, and how one gives way to the next.
///
/// Into the player: the film's room is there at once, whole, underneath. The room being left
/// fades away above it in [kRoomToFilm], with its own animations stopped, and is dropped
/// sooner if the film draws its first picture first. So the film's first frames are drawn
/// alone, never through a fade, and never over a second room that is still animating.
///
/// Everywhere else (back to Home, to Settings and back) the new room fades in above the old
/// one in 240 ms, and the old one leaves the tree when it has.
class RoomSwitcher extends ConsumerStatefulWidget {
  final Room room;

  /// A file is being dragged over the window (the Lobby widens its beam).
  final bool dragOver;
  const RoomSwitcher({super.key, required this.room, this.dragOver = false});

  @override
  ConsumerState<RoomSwitcher> createState() => _RoomSwitcherState();
}

class _RoomSwitcherState extends ConsumerState<RoomSwitcher> with SingleTickerProviderStateMixin {
  late final AnimationController _turn = AnimationController(vsync: this, value: 1);
  late final Animation<double> _in = CurvedAnimation(parent: _turn, curve: Tokens.easeOut);
  late final Animation<double> _out = ReverseAnimation(_in);

  /// The room on its way out, while it still is.
  Room? _leaving;

  @override
  void initState() {
    super.initState();
    _turn.addStatusListener((status) {
      if (status == AnimationStatus.completed && _leaving != null && mounted) {
        setState(() => _leaving = null);
      }
    });
  }

  @override
  void didUpdateWidget(RoomSwitcher old) {
    super.didUpdateWidget(old);
    if (old.room == widget.room) return;
    // A third room asked for mid-change: the oldest one is simply gone.
    _leaving = old.room;
    _turn.duration = widget.room == Room.auditorium ? kRoomToFilm : Tokens.durBase;
    unawaited(_turn.forward(from: 0));
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  Widget _slot(Room room, {required bool current, Animation<double>? opacity}) => _RoomSlot(
    key: ValueKey(room),
    current: current,
    opacity: opacity ?? kAlwaysCompleteAnimation,
    child: switch (room) {
      Room.lobby => LobbyScreen(key: const ValueKey('lobby'), dragOver: widget.dragOver),
      Room.auditorium => const AuditoriumScreen(key: ValueKey('auditorium')),
      Room.ticketOffice => const TicketOfficeScreen(key: ValueKey('office')),
    },
  );

  @override
  Widget build(BuildContext context) {
    final room = widget.room;
    final leaving = _leaving;
    final toFilm = room == Room.auditorium;
    // The film has a picture: whatever is still fading above it goes now.
    ref.listen(firstPictureProvider, (_, drawn) {
      if (drawn && _leaving != null && widget.room == Room.auditorium) _turn.value = 1;
    });
    return Stack(
      fit: StackFit.expand,
      children: [
        if (leaving == null)
          _slot(room, current: true)
        else if (toFilm) ...[
          _slot(room, current: true),
          _slot(leaving, current: false, opacity: _out),
        ] else ...[
          _slot(leaving, current: false),
          _slot(room, current: true, opacity: _in),
        ],
      ],
    );
  }
}

/// One room in the switcher. The same wrappers whether it is arriving, at rest or leaving, so
/// a room keeps its state through all three. A room that is leaving takes no touch, is not
/// read out, and has its tickers stopped (the Lobby's beam must not animate under a film).
class _RoomSlot extends StatelessWidget {
  final bool current;
  final Animation<double> opacity;
  final Widget child;
  const _RoomSlot({super.key, required this.current, required this.opacity, required this.child});

  @override
  Widget build(BuildContext context) => TickerMode(
    enabled: current,
    child: IgnorePointer(
      ignoring: !current,
      child: ExcludeSemantics(
        excluding: !current,
        child: FadeTransition(opacity: opacity, child: child),
      ),
    ),
  );
}

/// The opening flight: the picture of the card that was tapped travels to where the film
/// will be drawn (the film's shape, fitted to the room), its corners squaring off on the way,
/// and waits there as a still. It fades away when the film draws its first picture, when the
/// opening countdown comes up instead, when the film cannot open, or after [kFlightCap],
/// whichever is first. See lib/state/open_flight.dart.
///
/// It is only ever a picture above the rooms: it takes no touch, is not read out, and nothing
/// waits for it. With no flight started (a key, "Open with", the next episode) and with
/// reduced motion it draws nothing at all.
class FlightLayer extends ConsumerStatefulWidget {
  const FlightLayer({super.key});

  /// The still, for tests.
  static const frameKey = ValueKey<String>('flight-frame');

  /// Where a film of [aspect] (width over height) is drawn in a room of [room]: as large as
  /// fits, centred. The flight lands here.
  static Rect pictureRect(Size room, double aspect) {
    var width = room.width;
    var height = width / aspect;
    if (height > room.height) {
      height = room.height;
      width = height * aspect;
    }
    return Rect.fromLTWH((room.width - width) / 2, (room.height - height) / 2, width, height);
  }

  @override
  ConsumerState<FlightLayer> createState() => _FlightLayerState();
}

class _FlightLayerState extends ConsumerState<FlightLayer> with TickerProviderStateMixin {
  late final AnimationController _travel = AnimationController(
    vsync: this,
    duration: kFlightTravel,
  );
  late final AnimationController _fade = AnimationController(vsync: this, duration: kFlightFade);

  /// The flight being drawn. Kept while its still fades, after the provider has let go.
  OpenFlight? _flight;

  /// Where the card's picture was, in this layer's own coordinates.
  Rect _from = Rect.zero;
  Timer? _cap;

  @override
  void initState() {
    super.initState();
    _travel.addStatusListener((status) {
      // Landed, and the player's room never came: the film could not open (or is taking its
      // time). A still must not sit over Home.
      if (status == AnimationStatus.completed && ref.read(roomProvider) != Room.auditorium) {
        _leave();
      }
    });
    _fade.addStatusListener((status) {
      if (status == AnimationStatus.dismissed) _landed();
    });
  }

  @override
  void dispose() {
    _cap?.cancel();
    _travel.dispose();
    _fade.dispose();
    super.dispose();
  }

  void _begin(OpenFlight flight) {
    _cap?.cancel();
    _cap = Timer(kFlightCap, _leave);
    final box = context.findRenderObject();
    final from = box is RenderBox && box.hasSize
        ? box.globalToLocal(flight.from.topLeft) & flight.from.size
        : flight.from;
    setState(() {
      _flight = flight;
      _from = from;
    });
    _fade.value = 1;
    unawaited(_travel.forward(from: 0));
  }

  /// The still fades away from wherever it is. Never a cut.
  void _leave() {
    _cap?.cancel();
    if (_flight == null || _fade.status == AnimationStatus.reverse) return;
    unawaited(_fade.reverse());
  }

  /// Faded out: nothing is drawn, and the provider is told (unless a newer flight has begun).
  void _landed() {
    final done = _flight;
    if (done == null || !mounted) return;
    _travel.stop();
    setState(() => _flight = null);
    _release(done);
  }

  /// Not from inside the provider's own callback: a moment later, and only if it still holds
  /// this very flight.
  void _release(OpenFlight flight) => scheduleMicrotask(() {
    if (mounted && ref.read(openFlightProvider)?.serial == flight.serial) {
      ref.read(openFlightProvider.notifier).clear();
    }
  });

  @override
  Widget build(BuildContext context) {
    final reduced = House.of(context).reducedMotion;
    ref
      ..listen(openFlightProvider, (_, flight) {
        if (flight == null) {
          _leave();
        } else if (reduced) {
          _release(flight); // reduced motion: no flight, the rooms just cross-fade
        } else {
          _begin(flight);
        }
      })
      ..listen(firstPictureProvider, (_, drawn) {
        if (drawn) _leave();
      })
      // The countdown is a screen to read and act on: the still does not sit over it.
      ..listen(leaderDueProvider, (_, due) {
        if (due) _leave();
      })
      ..listen(sessionProvider.select((s) => s?.error != null), (_, failed) {
        if (failed) _leave();
      })
      ..listen(roomProvider, (was, room) {
        if (was == Room.auditorium && room != Room.auditorium) _leave();
      });
    final flight = _flight;
    if (flight == null || reduced) return const SizedBox.shrink();
    return IgnorePointer(
      child: ExcludeSemantics(
        child: LayoutBuilder(
          builder: (context, box) {
            final to = FlightLayer.pictureRect(box.biggest, flight.aspect);
            return AnimatedBuilder(
              animation: _travel,
              builder: (context, child) {
                final t = Tokens.easeOut.transform(_travel.value);
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    Positioned.fromRect(
                      rect: Rect.lerp(_from, to, t)!,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(Tokens.radiusLg * (1 - t)),
                        child: child,
                      ),
                    ),
                  ],
                );
              },
              child: FadeTransition(
                opacity: _fade,
                child: Image(
                  key: FlightLayer.frameKey,
                  // The picture the card drew, so it is already decoded: no blank first frame.
                  image: thumbnailImage(flight.frame),
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  filterQuality: FilterQuality.medium,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// The one-line notice ("That file has moved or been deleted. · Remove"): a quiet pill near
/// the bottom, above every room, gone after its duration.
class NoticePill extends ConsumerStatefulWidget {
  /// In the Auditorium the pill sits above the transport bar, or under the top bar where the
  /// screen is too short for that to clear the middle of the picture.
  final bool raised;
  const NoticePill({super.key, this.raised = false});

  @override
  ConsumerState<NoticePill> createState() => _NoticePillState();
}

class _NoticePillState extends ConsumerState<NoticePill> {
  Timer? _timer;
  Notice? _shown;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _arm(Notice? n) {
    _timer?.cancel();
    if (n == null) return;
    _timer = Timer(n.duration, () {
      if (mounted) ref.read(noticeProvider.notifier).dismiss(n);
    });
  }

  @override
  Widget build(BuildContext context) {
    final notice = ref.watch(noticeProvider);
    if (!identical(notice, _shown)) {
      _shown = notice;
      _arm(notice);
    }
    final p = House.paletteOf(context);
    final pad = MediaQuery.paddingOf(context);
    // A phone held sideways is about 320 px tall: 128 px above the bottom is the middle of
    // the picture, right on the play and skip buttons, for as long as the notice stays.
    // There it sits just under the player's top bar instead (and drops in from above).
    final atTop = widget.raised && MediaQuery.sizeOf(context).height < 480;
    return Positioned(
      left: Tokens.space4,
      right: Tokens.space4,
      top: atTop ? pad.top + 56 : null,
      bottom: atTop ? null : pad.bottom + (widget.raised ? 128 : Tokens.space7),
      child: Center(
        child: AnimatedSwitcher(
          duration: Tokens.durBase,
          switchInCurve: Tokens.easeOut,
          transitionBuilder: (child, a) => FadeTransition(
            opacity: a,
            child: SlideTransition(
              position: Tween(begin: Offset(0, atTop ? -0.3 : 0.3), end: Offset.zero).animate(a),
              child: child,
            ),
          ),
          child: notice == null
              ? const SizedBox.shrink()
              : Semantics(
                  key: ValueKey(notice.serial),
                  liveRegion: true,
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 560, minHeight: 44),
                    padding: const EdgeInsets.only(left: Tokens.space5, right: Tokens.space2),
                    decoration: BoxDecoration(
                      color: p.bgElevated.withValues(alpha: 0.96),
                      borderRadius: BorderRadius.circular(Tokens.radiusFull),
                      border: Border.all(color: p.borderStrong),
                      boxShadow: Tokens.shadow2,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: Tokens.space2),
                            child: Text(notice.text, style: Txt.body(Tokens.textSm, p.ink)),
                          ),
                        ),
                        if (notice.actionLabel != null)
                          TextButton(
                            onPressed: () {
                              ref.read(noticeProvider.notifier).dismiss(notice);
                              notice.onAction?.call();
                            },
                            style: TextButton.styleFrom(
                              foregroundColor: p.accent,
                              minimumSize: const Size(44, 44),
                            ),
                            child: Text(
                              notice.actionLabel!,
                              style: Txt.body(Tokens.textSm, p.accent, weight: FontWeight.w600),
                            ),
                          )
                        else
                          const SizedBox(width: Tokens.space3),
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}
