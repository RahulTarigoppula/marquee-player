#!/usr/bin/env python3
"""Marquee on a running Android: the lock-screen controls and background sound, for real.

    python3 scripts/android-smoke.py <marquee.apk> <film.mp4> <short-film.mp4> [evidence-dir]

Needs one device or emulator on adb (Android 13+). It installs the APK, opens the film through
"Open with" and then only does what a person could do from outside the app: media keys, the
power button, a headset button, Back. What it reads back is what Android itself reports (`dumpsys`), never the
app's own word:

  0. a cold start reaches the Lobby and stays up
  1. the film reaches the system's media controls, playing, with a foreground service
  2. pause and play from a media key
  3. the screen goes off -> the film pauses (background play is off by default)
  4. play from the dark screen -> the sound really runs: the position moves on
  5. "next" from the dark screen opens the second film, and when that short film ends the
     third starts by itself: both films are opened while nothing is on screen
  6. back in the app nothing has crashed, and closing the film removes the controls
  7. the app's own timing marks: tap to play and back to Home stay inside their limits

Exit 0 when every step held; 1 with the step that did not. Evidence (logcat, dumps, a
screenshot) is written either way.
"""
import os
import re
import subprocess
import sys
import time

PKG = "com.rahul.marquee"
ACTIVITY = f"{PKG}/.MainActivity"
# One folder, three films in name order: long, short (it must END during the test), long.
FOLDER_ON_DEVICE = "/sdcard/Movies"
FILMS = ("marquee-smoke-1.mp4", "marquee-smoke-2.mp4", "marquee-smoke-3.mp4")
ACTION_SKIP_TO_NEXT = 32

PAUSED, PLAYING, BUFFERING = 2, 3, 6
KEY_BACK, KEY_MEDIA_PLAY, KEY_MEDIA_PAUSE, KEY_SLEEP, KEY_WAKEUP = 4, 126, 127, 223, 224


def adb(*args, check=True, timeout=120):
    done = subprocess.run(
        ["adb", *args], capture_output=True, text=True, errors="replace", timeout=timeout
    )
    if check and done.returncode != 0:
        raise RuntimeError(f"adb {' '.join(args)} failed: {done.stdout}{done.stderr}")
    return done.stdout


def shell(command, check=True):
    return adb("shell", command, check=check)


def key(code):
    shell(f"input keyevent {code}")


def media_button(name):
    """A headset's button. `input keyevent` cannot stand in for one while the screen is off:
    Android hands an injected key to the focused window, and a dark screen has none, so the
    key is dropped before any app sees it. This goes where a real button goes."""
    shell(f"cmd media_session dispatch {name}")


class Failed(Exception):
    pass


def step(text):
    print(f"\n== {text}", flush=True)


def session():
    """Marquee's media session as Android reports it: (state, position ms, title, actions),
    or None."""
    dump = shell("dumpsys media_session", check=False)
    at = dump.find(f"package={PKG}")
    if at < 0:
        return None
    ours = dump[at : at + 1800]
    # API 33 prints `state=3`, API 34+ `state=PLAYING(3)`.
    found = re.search(
        r"state=PlaybackState \{state=(?:[A-Z_]+\()?(\d+)\)?, position=(-?\d+)", ours
    )
    if not found:
        return None
    title = re.search(r"metadata: size=\d+, description=([^,\n]*)", ours)
    actions = re.search(r"actions=(\d+)", ours)
    return (
        int(found.group(1)),
        int(found.group(2)),
        title.group(1).strip() if title else "",
        int(actions.group(1)) if actions else 0,
    )


def service_is_foreground():
    dump = shell(f"dumpsys activity services {PKG}", check=False)
    at = dump.find("PlaybackService")
    return at >= 0 and "isForeground=true" in dump[at : at + 3000]


def wait_for(what, check, seconds):
    """Polls until check() is truthy and returns that value."""
    deadline = time.time() + seconds
    last = None
    while time.time() < deadline:
        last = check()
        if last:
            print(f"   ok: {what}", flush=True)
            return last
        time.sleep(1)
    raise Failed(f"{what} (waited {seconds} s; media session: {session()})")


def in_state(*states):
    def check():
        now = session()
        return now if now is not None and now[0] in states else None

    return check


def playing_film(number):
    """Film [number] of the folder is the one playing."""

    def check():
        now = session()
        if now is None or now[0] != PLAYING:
            return None
        return now if re.search(rf"smoke\W?{number}", now[2]) else None

    return check


def film_id():
    """The first film's id in the video library, once all three are in it."""
    rows = shell(
        "content query --uri content://media/external/video/media "
        "--projection _id:_display_name",
        check=False,
    )
    if not all(name in rows for name in FILMS):
        return None
    found = re.search(rf"_id=(\d+), _display_name={re.escape(FILMS[0])}", rows)
    return found.group(1) if found else None


def marks():
    """The app's own timing marks from logcat: [(name, ms since the process started)]. A new
    process starts its clock again, so a mark smaller than the one before begins a new run."""
    log = adb("logcat", "-d", "-s", "flutter", check=False)
    return [(m.group(1), int(m.group(2))) for m in re.finditer(r"MARQUEE_MARK (\w+) (\d+)", log)]


def spans(found, start, end):
    """Milliseconds from each `start` mark to the first `end` after it, within one process."""
    out = []
    for i, (name, at) in enumerate(found):
        if name != start:
            continue
        for later, when in found[i + 1 :]:
            if when < at:
                break  # the process restarted
            if later == start:
                break
            if later == end:
                out.append(when - at)
                break
    return out


# Tap to "play" on the emulator's own clock. Measured at 54–67 ms for a warm open; a film that
# waits for anything it should not (the network, a timer, a fade) blows through this.
OPEN_TO_PLAY_LIMIT_MS = 400
CLOSE_TO_HOME_LIMIT_MS = 600


def check_marks(out):
    found = marks()
    opens = spans(found, "openTap", "play")
    lines = [f"{name} {at}" for name, at in found]
    lines.append("")
    lines.append(f"openTap -> play (ms): {opens}")
    for a, b in (
        ("main", "firstFrame"),
        ("main", "homeReady"),
        ("openTap", "room"),
        ("openTap", "fileLoaded"),
        ("openTap", "firstPicture"),
        ("seekIssued", "seekLanded"),
        ("closeTap", "lobbyFrame"),
    ):
        lines.append(f"{a} -> {b} (ms): {spans(found, a, b)}")
    with open(os.path.join(out, "marks.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    print("\n".join("   " + line for line in lines[-8:]), flush=True)
    if not found:
        raise Failed("the app logged no timing marks (MARQUEE_MARK) at all")
    if not opens:
        raise Failed("no film was timed from the tap to play")
    # The first open of a process also loads libmpv; every later one is the path people feel.
    warm = sorted(opens)[: max(1, len(opens) - 1)]
    if warm[-1] > OPEN_TO_PLAY_LIMIT_MS:
        raise Failed(
            f"a film took {warm[-1]} ms from the tap to play (limit {OPEN_TO_PLAY_LIMIT_MS} ms): "
            f"{opens}"
        )
    back = spans(found, "closeTap", "lobbyFrame")
    if back and min(back) > CLOSE_TO_HOME_LIMIT_MS:
        raise Failed(f"Home took {min(back)} ms to come back (limit {CLOSE_TO_HOME_LIMIT_MS} ms)")
    print(f"   ok: tap to play {opens} ms, back to Home {back} ms", flush=True)


def collect(out):
    def save(name, text):
        with open(os.path.join(out, name), "w", encoding="utf-8", errors="replace") as f:
            f.write(text)

    try:
        save("logcat.txt", adb("logcat", "-d", check=False))
        save("crash.txt", adb("logcat", "-d", "-b", "crash", check=False))
        save("media_session.txt", shell("dumpsys media_session", check=False))
        save("services.txt", shell(f"dumpsys activity services {PKG}", check=False))
        save("notifications.txt", shell("dumpsys notification --noredact", check=False))
    except Exception as e:  # evidence must never hide the real result
        print(f"   (evidence incomplete: {e})")


def screenshot(out, name):
    try:
        png = subprocess.run(
            ["adb", "exec-out", "screencap", "-p"], capture_output=True, timeout=60
        ).stdout
        with open(os.path.join(out, name), "wb") as f:
            f.write(png)
    except Exception as e:
        print(f"   (no screenshot: {e})")


def run(apk, film, short_film, out):
    step("install, and put three films in one folder on the device")
    adb("install", "-r", apk, timeout=300)
    shell(f"pm grant {PKG} android.permission.READ_MEDIA_VIDEO", check=False)
    shell(f"mkdir -p {FOLDER_ON_DEVICE}", check=False)
    for name, source in zip(FILMS, (film, short_film, film)):
        adb("push", source, f"{FOLDER_ON_DEVICE}/{name}", timeout=300)
        shell(
            "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE "
            f"-d file://{FOLDER_ON_DEVICE}/{name}",
            check=False,
        )
    media = wait_for("the films are in the device's video library", film_id, 60)

    step("a cold start to the Lobby")
    key(KEY_WAKEUP)
    shell("wm dismiss-keyguard", check=False)
    adb("logcat", "-c", check=False)
    launch = shell(f"am start -W -n {ACTIVITY}")
    total = re.search(r"TotalTime: (\d+)", launch)
    time.sleep(8)  # the first scan of the device's videos runs now: the films become a folder
    if not shell(f"pidof {PKG}", check=False).strip():
        raise Failed("the app did not stay up after a plain launch")
    screenshot(out, "lobby.png")
    with open(os.path.join(out, "startup.txt"), "w", encoding="utf-8") as f:
        f.write(launch)
    # An emulator without a GPU: the number is for comparing runs, not for boasting.
    print(f"   ok: the Lobby is up ({total.group(1) if total else '?'} ms to first frame)")
    shell(f"am force-stop {PKG}")

    step("open it the way a file manager would")
    shell(
        f"am start -W -n {ACTIVITY} -a android.intent.action.VIEW "
        f"-d content://media/external/video/media/{media} -t video/mp4 "
        "--grant-read-uri-permission"
    )
    started = wait_for(
        "the film is on the system's media controls, playing", in_state(PLAYING), 180
    )
    wait_for("the playback service is in the foreground", service_is_foreground, 20)
    time.sleep(5)
    screenshot(out, "playing.png")
    # A tap on the picture brings the controls up (away from the middle, where play/pause is,
    # and from the top, where a notice may sit). On a fresh install the first tap closes the
    # touch-gesture guide instead: tap twice, a moment apart.
    size = re.search(r"(\d+)x(\d+)", shell("wm size", check=False))
    if size:
        long_side = max(int(size.group(1)), int(size.group(2)))
        short_side = min(int(size.group(1)), int(size.group(2)))
        time.sleep(6)  # the opening notice leaves, the guide takes its turn
        screenshot(out, "guide.png")
        spot = f"{long_side // 4} {short_side * 2 // 3}"
        shell(f"input tap {spot}", check=False)
        time.sleep(1)
        screenshot(out, "controls.png")

    step("pause and play from a media key")
    key(KEY_MEDIA_PAUSE)
    paused = wait_for("paused", in_state(PAUSED), 20)
    if paused[1] - started[1] < 1500:
        raise Failed(
            f"the film did not move while it played: {started[1]} ms -> {paused[1]} ms"
        )
    print(f"   ok: it played from {started[1]} ms to {paused[1]} ms")
    wait_for(
        "paused: the service has left the foreground",
        lambda: not service_is_foreground(),
        20,
    )
    key(KEY_MEDIA_PLAY)
    wait_for("playing again", in_state(PLAYING), 20)

    step("screen off: the film pauses (background play is off by default)")
    key(KEY_SLEEP)
    wait_for("paused by the screen going off", in_state(PAUSED), 30)

    step("play from the dark screen: the sound carries on")
    media_button("play")
    dark = wait_for("playing with the screen off", in_state(PLAYING), 30)
    wait_for("the playback service is in the foreground again", service_is_foreground, 20)
    time.sleep(8)
    media_button("pause")
    after = wait_for("paused from the dark screen", in_state(PAUSED), 20)
    if after[1] - dark[1] < 4000:
        raise Failed(
            f"the film did not move with the screen off: {dark[1]} ms -> {after[1]} ms"
        )
    print(f"   ok: it played unseen from {dark[1]} ms to {after[1]} ms")

    step("next from the dark screen, then the film after it by itself")
    media_button("play")
    wait_for("playing the first film again", playing_film(1), 30)
    wait_for(
        "the first film knows the folder's next film",
        lambda: (session() or (0, 0, "", 0))[3] & ACTION_SKIP_TO_NEXT,
        30,
    )
    media_button("next")
    wait_for("the second film plays: opened with nothing on screen", playing_film(2), 60)
    wait_for(
        "the third film started by itself when the second ended, still unseen",
        playing_film(3),
        120,
    )
    time.sleep(5)
    media_button("pause")
    third = wait_for("paused the third film", in_state(PAUSED), 20)
    if third[1] < 3000:
        raise Failed(f"the third film did not move: {third[1]} ms")
    print(f"   ok: the third film had played {third[1]} ms")

    step("back in the app: nothing crashed, and closing the film removes the controls")
    key(KEY_WAKEUP)
    shell("wm dismiss-keyguard", check=False)
    shell(f"am start -W -n {ACTIVITY}")
    time.sleep(3)
    if not shell(f"pidof {PKG}", check=False).strip():
        raise Failed("the app is no longer running")
    crashes = adb("logcat", "-d", "-b", "crash", check=False)
    if PKG in crashes:
        raise Failed("the app crashed (see crash.txt)")
    screenshot(out, "returned.png")
    for _ in range(3):
        key(KEY_BACK)
        time.sleep(4)
        if session() is None:
            break
    wait_for("the media controls are gone", lambda: session() is None, 20)
    wait_for(
        "the playback service has stopped",
        lambda: "PlaybackService" not in shell(f"dumpsys activity services {PKG}", check=False),
        20,
    )

    step("how long things took, by the app's own marks")
    check_marks(out)


def main():
    if len(sys.argv) < 4:
        print(__doc__)
        return 2
    apk, film, short_film = sys.argv[1], sys.argv[2], sys.argv[3]
    out = sys.argv[4] if len(sys.argv) > 4 else "build/android-smoke"
    os.makedirs(out, exist_ok=True)
    try:
        run(apk, film, short_film, out)
    except (Failed, RuntimeError, subprocess.TimeoutExpired) as e:
        screenshot(out, "failed.png")
        collect(out)
        print(f"\n::error title=Android smoke test::{e}")
        return 1
    collect(out)
    print("\nAndroid smoke test passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
