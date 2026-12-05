"""Tiny WebDriverAgent client used by review-demo.py (stdlib only).

WDA (appium/WebDriverAgent, an XCUITest runner) must already be running on the
phone; see scripts/review-demo.sh.
"""
import base64
import json
import time
import urllib.request


class WDA:
    def __init__(self, base, sid=None):
        self.base = base.rstrip("/")
        self.sid = sid or self.req("POST", "/session", {
            "capabilities": {"alwaysMatch": {"shouldWaitForQuiescence": False, "waitForIdleTimeout": 0}}
        })["sessionId"]

    def req(self, method, path, body=None, timeout=60):
        data = json.dumps(body).encode() if body is not None else None
        r = urllib.request.Request(self.base + path, data=data, method=method,
                                   headers={"content-type": "application/json"})
        try:
            with urllib.request.urlopen(r, timeout=timeout) as resp:
                return json.load(resp)
        except urllib.error.HTTPError as e:
            return json.load(e)

    def s(self, method, path, body=None, timeout=60):
        return self.req(method, f"/session/{self.sid}{path}", body, timeout)

    # elements
    def find(self, value, using="accessibility id"):
        v = self.s("POST", "/element", {"using": using, "value": value})["value"]
        return v.get("ELEMENT") if isinstance(v, dict) else None

    def wait(self, value, using="accessibility id", timeout=10):
        end = time.time() + timeout
        while time.time() < end:
            el = self.find(value, using)
            if el:
                return el
            time.sleep(0.3)
        return None

    def click(self, el):
        self.s("POST", f"/element/{el}/click", {})

    def tap_el(self, value, using="accessibility id", timeout=10):
        el = self.wait(value, using, timeout)
        if not el:
            raise RuntimeError(f"not found: {value}")
        self.click(el)
        return el

    def rect(self, el):
        return self.s("GET", f"/element/{el}/rect")["value"]

    # gestures
    def tap(self, x, y):
        self.s("POST", "/actions", {"actions": [{"type": "pointer", "id": "f", "parameters": {"pointerType": "touch"},
            "actions": [{"type": "pointerMove", "duration": 0, "x": x, "y": y}, {"type": "pointerDown"},
                        {"type": "pause", "duration": 80}, {"type": "pointerUp"}]}]})

    def drag(self, x1, y1, x2, y2, ms=600):
        self.s("POST", "/actions", {"actions": [{"type": "pointer", "id": "f", "parameters": {"pointerType": "touch"},
            "actions": [{"type": "pointerMove", "duration": 0, "x": x1, "y": y1}, {"type": "pointerDown"},
                        {"type": "pause", "duration": 150},
                        {"type": "pointerMove", "duration": ms, "x": x2, "y": y2}, {"type": "pointerUp"}]}]})

    # alerts and apps
    def alert_buttons(self):
        v = self.s("GET", "/wda/alert/buttons")["value"]
        return v if isinstance(v, list) else []

    def press_alert(self, *names, timeout=4):
        end = time.time() + timeout
        while time.time() < end:
            buttons = self.alert_buttons()
            for n in names:
                if n in buttons:
                    self.s("POST", "/alert/accept", {"name": n})
                    return n
            time.sleep(0.3)
        return None

    def home(self):
        self.req("POST", "/wda/homescreen")

    def launch(self, bundle):
        self.s("POST", "/wda/apps/launch", {"bundleId": bundle})

    def activate(self, bundle):
        self.s("POST", "/wda/apps/activate", {"bundleId": bundle})

    def terminate(self, bundle):
        self.s("POST", "/wda/apps/terminate", {"bundleId": bundle})

    def source(self):
        return self.s("GET", "/source?format=description", timeout=90)["value"]

    def screenshot(self, path):
        with open(path, "wb") as f:
            f.write(base64.b64decode(self.req("GET", "/screenshot")["value"]))
