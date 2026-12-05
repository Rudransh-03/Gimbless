"""Drives Gimbless on a real iPhone through WebDriverAgent while the Mac records
the phone screen over USB (scripts/review-demo.sh runs the whole thing).

    python3 -I scripts/review-demo.py <wda-url> <recording-start-epoch>

Logs offsets into the recording; "MARKER" and "END" bound the clean flow.
"""
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from wda import WDA  # noqa: E402

APP = "com.rudransh.followcam"
wda_url = sys.argv[1]
t_rec = float(sys.argv[2])
w = WDA(wda_url)


def log(msg):
    off = time.time() - t_rec if t_rec else 0
    print(f"[{off:6.1f}s] {msg}", flush=True)


def allow_alerts(names=("Allow", "Allow While Using App", "OK"), first_wait=6, quiet=2.5):
    """Accept any permission alerts that show up, until none appear for `quiet` s."""
    pressed = w.press_alert(*names, timeout=first_wait)
    while pressed:
        log(f"alert: {pressed}")
        time.sleep(0.8)
        pressed = w.press_alert(*names, timeout=quiet)


def settings_button():
    for label in ("Settings", "slider.horizontal.3", "Sliders"):
        el = w.find(label)
        if el:
            return el
    # Fallback: the top-left button.
    els = w.s("POST", "/elements", {"using": "class name", "value": "XCUIElementTypeButton"})["value"]
    best = None
    for e in els:
        r = w.rect(e["ELEMENT"])
        if r["y"] < 140 and (best is None or r["x"] < best[1]["x"]):
            best = (e["ELEMENT"], r)
    return best[0] if best else None


def record_take(seconds):
    w.tap_el("Start recording")
    log("record tapped (countdown)")
    time.sleep(3.6 + seconds)
    w.tap_el("Stop recording", timeout=5)
    log("stopped")
    allow_alerts(first_wait=3)  # Photos add-only, first save only
    time.sleep(3)


def pick_song():
    w.tap_el("Pick song")
    log("picker open")
    time.sleep(2.5)
    name = "Demo-Beat-120bpm"
    el = w.wait(f"label BEGINSWITH '{name}' OR name BEGINSWITH '{name}'", "predicate string", 4)
    if not el:
        for loc in ("Recents", "Browse"):
            tab = w.find(loc)
            if tab:
                w.click(tab)
                time.sleep(1.5)
                if loc == "Browse":
                    for folder in ("Downloads", "On My iPhone", "iCloud Drive"):
                        f = w.find(folder)
                        if f:
                            w.click(f)
                            time.sleep(1.5)
                            d = w.find("Downloads")
                            if d and folder != "Downloads":
                                w.click(d)
                                time.sleep(1.5)
                            break
                el = w.wait(f"label BEGINSWITH '{name}' OR name BEGINSWITH '{name}'", "predicate string", 3)
                if el:
                    break
    if not el:
        raise RuntimeError("demo song not found in picker")
    w.click(el)
    log("song picked")
    w.wait("label BEGINSWITH 'beats found'", "predicate string", 15)
    log("beats analysed")


def main():
    for b in (APP, "com.apple.mobilesafari"):
        w.terminate(b)
    # Screen capture with audio makes iOS ask about headphones; answer it.
    if w.press_alert("Other Device", timeout=2):
        log("headphones prompt dismissed")
    w.home()
    time.sleep(1.5)
    log(f"MARKER {time.time() - t_rec:.2f}")
    time.sleep(2.5)

    w.tap_el("Gimbless")
    log("launched from home screen")
    allow_alerts()
    time.sleep(7)  # live preview, Follow tracking
    w.tap_el("Follow")
    time.sleep(1)
    record_take(10)

    w.tap_el("Bounce")
    log("Bounce mode")
    time.sleep(4)
    w.tap_el("Beat Sync")
    log("Beat Sync mode")
    time.sleep(2)
    pick_song()
    time.sleep(3)
    record_take(10)

    el = settings_button()
    w.click(el)
    log("settings open")
    time.sleep(2)
    slider = w.find("Follow smoothness")
    sliders = w.s("POST", "/elements", {"using": "class name", "value": "XCUIElementTypeSlider"})["value"]
    if sliders:
        r = w.rect(sliders[0]["ELEMENT"])
        y = r["y"] + r["height"] / 2
        x_now = r["x"] + r["width"] * 0.55
        w.drag(x_now, y, r["x"] + r["width"] * 0.85, y, 900)
        log("slider moved up")
        time.sleep(1.5)
        w.drag(r["x"] + r["width"] * 0.85, y, x_now, y, 900)
        log("slider moved back")
    elif slider:
        log("no slider element found")
    time.sleep(1.5)
    w.drag(215, 700, 215, 300, 700)  # scroll to show the rest of settings
    time.sleep(2)
    w.drag(215, 300, 215, 750, 500)
    time.sleep(1)
    w.tap_el("Done")
    log("settings closed")
    w.tap_el("Follow")
    time.sleep(4)
    log(f"END {time.time() - t_rec:.2f}")


main()
