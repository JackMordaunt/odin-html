#!/usr/bin/env python3
"""blink_dump — dump the tree Chrome's parser builds, in html5lib format.

Feeds each file to DOMParser (scripting disabled, like cmd/treedump's default)
inside headless Chrome and prints the tree in the html5lib
tree-construction format. Third oracle beside lexbor_dump and go_dump: a
browser is the ground truth the spec describes.

Usage: blink_dump.py FILE...   (with several files, each dump follows a "=== FILE" line)
"""
import html
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time

CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

JS = r"""
const NS = {"http://www.w3.org/2000/svg": "svg ", "http://www.w3.org/1998/Math/MathML": "math "};
const ANS = {"http://www.w3.org/1999/xlink": "xlink ", "http://www.w3.org/XML/1998/namespace": "xml ", "http://www.w3.org/2000/xmlns/": "xmlns "};
function dump(n, d, out) {
  const pad = "| " + "  ".repeat(d);
  for (let c = n.firstChild; c; c = c.nextSibling) {
    switch (c.nodeType) {
      case 10: {
        let s = pad + "<!DOCTYPE " + c.name;
        if (c.publicId || c.systemId) s += ' "' + c.publicId + '" "' + c.systemId + '"';
        out.push(s + ">"); break;
      }
      case 8: out.push(pad + "<!-- " + c.data + " -->"); break;
      case 3: out.push(pad + '"' + c.data + '"'); break;
      case 1: {
        out.push(pad + "<" + (NS[c.namespaceURI] || "") + c.localName + ">");
        const attrs = [...c.attributes].map(a => [(ANS[a.namespaceURI] || "") + a.localName, a.value]);
        attrs.sort((a, b) => a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0);
        for (const [k, v] of attrs) out.push(pad + '  ' + k + '="' + v + '"');
        if (c.localName === "template" && !c.namespaceURI.includes("svg") && !c.namespaceURI.includes("Math")) {
          out.push(pad + "  content"); dump(c.content, d + 2, out);
        } else dump(c, d + 1, out);
        break;
      }
    }
  }
}
const results = {};
for (const [name, src] of Object.entries(INPUTS)) {
  const out = [];
  dump(new DOMParser().parseFromString(src, "text/html"), 0, out);
  results[name] = out.join("\n");
}
document.getElementById("out").textContent = JSON.stringify(results);
"""


def wait_for_dom(proc: subprocess.Popen, dom_path: str, timeout: float = 60.0) -> str:
    """Return the dumped DOM once Chrome has written it, or exit on timeout."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        with open(dom_path, encoding="utf-8", errors="replace") as f:
            dom = f.read()
        if dom.rstrip().endswith("</html>"):
            return dom
        if proc.poll() is not None:
            break
        time.sleep(0.05)
    sys.exit("blink_dump: Chrome produced no DOM within the time limit")


def main(paths):
    inputs = {}
    for p in paths:
        with open(p, "rb") as f:
            inputs[p] = f.read().decode("utf-8", "replace")
    page = ("<!doctype html><meta charset=utf-8><pre id=out></pre><script>const INPUTS="
            + json.dumps(inputs).replace("</", "<\\/") + ";" + JS + "</script>")
    with tempfile.NamedTemporaryFile("w", suffix=".html", delete=False, encoding="utf-8") as tf:
        tf.write(page)
        wrapper = tf.name
    # One fixed profile under build/: Chrome's helpers outlive the browser
    # and keep writing, so a per-launch tempdir leaks a few MB every call.
    # Runs are sequential, so sharing is safe once a stale singleton lock
    # from a killed run is cleared. Background networking and component
    # updates are off so the profile does not grow.
    profile = os.path.join(ROOT, "build", "blink-profile")
    os.makedirs(profile, exist_ok=True)
    for stale in ("SingletonLock", "SingletonSocket", "SingletonCookie"):
        try:
            os.unlink(os.path.join(profile, stale))
        except FileNotFoundError:
            pass
    dom_path = os.path.join(profile, "dom.html")
    try:
        with open(dom_path, "w", encoding="utf-8") as dom_file:
            proc = subprocess.Popen(
                [CHROME, "--headless=new", "--disable-gpu", "--no-first-run",
                 "--disable-background-networking", "--disable-component-update",
                 "--no-default-browser-check",
                 f"--user-data-dir={profile}", "--dump-dom", "file://" + wrapper],
                stdout=dom_file, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL,
                start_new_session=True)
        # Chrome writes the DOM in one go and then sometimes never exits, so
        # poll the file for the closing tag and kill the process group.
        try:
            dom = wait_for_dom(proc, dom_path)
        finally:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            proc.wait()
    finally:
        os.unlink(wrapper)
    m = re.search(r'<pre id="out">(.*?)</pre>', dom, re.S)
    if not m:
        sys.exit("blink_dump: no output from Chrome")
    results = json.loads(html.unescape(m.group(1)))
    for p in paths:
        if len(paths) > 1:
            print("=== " + p)
        print(results[p])


if __name__ == "__main__":
    main(sys.argv[1:])
