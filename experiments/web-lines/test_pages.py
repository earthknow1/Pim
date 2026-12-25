"""Opens every page of cases.py in a Chrome without a window, and without Pim.

`python3 test_pages.py <Chrome program>` checks that each case begins with the text that the marks
name, and that a letter typed there lands where they say.
"""

import json
import pathlib
import subprocess
import sys
import tempfile
import time
import urllib.request

import cases
import judge

PORT = 9410
here = pathlib.Path(__file__).resolve().parent


def run(code):
    request = urllib.request.Request(f"http://127.0.0.1:{PORT}/run", code.encode(), method="POST")
    with urllib.request.urlopen(request, timeout=30) as reply:
        answer = json.load(reply)
    if "error" in answer:
        raise RuntimeError(f"{answer['error']} in {code[:200]}")
    return answer.get("value")


def main(chrome):
    bad = 0
    server = subprocess.Popen([sys.executable, here / "server.py", str(PORT)])
    time.sleep(0.5)
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as profile:
        browser = subprocess.Popen(
            [chrome, "--headless=new", f"--user-data-dir={profile}", "--no-first-run",
             "--use-mock-keychain", f"http://127.0.0.1:{PORT}/"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            run("1")
            for case in cases.cases:
                if case["browsers"] == ["obsidian"]:
                    continue
                run(case["page"])
                for kind, code in case["setup"]:
                    if kind == "js":
                        run(code)
                state = run("state()")
                found = judge.lines(state)
                if found != case["start"]:
                    bad += 1
                    print(f"{case['id']}: starts with {found}, not {case['start']}")
                last = case["acts"][-1]
                typed_before = any(a["do"] in ("type", "js", "auto") for a in case["acts"][:-1])
                if typed_before or case["setup"]:
                    continue
                run("doc().execCommand('insertText', false, '!')")
                typed = judge.lines(run("state()"))
                # A space that the browser does not show is gone as soon as somebody types behind it.
                is_only_more = "\n".join(typed).replace("!", "", 1) == "\n".join(case["start"])
                if not is_only_more or last.get("bang") and typed != last["same"]:
                    bad += 1
                    print(f"{case['id']}: typed {typed}, from {case['start']}, at {state['selection']}")
        finally:
            browser.terminate()
            browser.wait()
            server.terminate()
    print(f"{len(cases.cases)} cases, {bad} bad")
    return bad > 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
