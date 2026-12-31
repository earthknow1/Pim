#!/usr/bin/env python3
"""Check the scripts, workflows and documents of this repository against its written rules.

usage: check-repo.py                     the files as they are now
       check-repo.py --commits BASE HEAD the messages of new commits, and commits without a change
       check-repo.py --public BASE HEAD  what these commits show to everyone
       check-repo.py --message FILE      one message, for a commit-msg hook
       check-repo.py --push              the same for a push, for the hook in scripts/hooks/pre-push
Every message says what to do instead. The Swift sources have their own check, check-ui.swift.
"""

import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path, PurePosixPath
from string import ascii_letters
from urllib.parse import unquote


ROOT = Path(__file__).resolve().parent.parent
TEST = re.compile(r"@Test\b.*?\bfunc\s+`?(\w+)", re.S)
COMMAND = re.compile(r"(?:\bswift test\b|\btest\.sh\b|\brun_swift_tests\b).*")
SELECTION = re.compile(r"--(?:filter|skip)[ =]+(\"[^\"]*\"|'[^']*'|[^\s`|;)]+)")
USES = re.compile(r"^\s*-?\s*uses:\s*[\"']?([^\s#\"']+)")
SAVED_AS = re.compile(r"(?:\s-[a-zA-Z]*[oO]|\s--output(?:-document)?|\s>)[\s=]*([^\s-]\S*)")
USES_FILE = re.compile(
    r"(?:^|[;&|(])\s*(?:sudo\s+|xcrun\s+)?"
    r"(?:tar|unzip|ditto|installer|chmod|cmake|make|sh|bash|python3|open)\s"
)

LINK = re.compile(r"\]\(([^)\s]+)\)")
# A plain text file directly in .scratch is one that the reader makes for a check by hand.
FILE = re.compile(
    r"(?<![\w/.$}-])(?!\.scratch/[\w-]+\.txt)"
    r"(?:scripts|docs|Sources|Tests|rust|\.scratch|\.github)/[\w./+@-]*\w\.[A-Za-z]{1,8}\b"
)
# Every place that says on which macOS Pim starts.
MINIMUM = {
    "Package.swift": r"\.macOS\(\.v(\d+)\)",
    "Resources/Info.plist": r"LSMinimumSystemVersion</key>\s*<string>(\d+)\.",
    "scripts/build-rust.sh": r"MACOSX_DEPLOYMENT_TARGET=(\d+)\.",
    "scripts/build-app.sh": r"-platform_version -Xlinker macos -Xlinker (\d+)\.",
    "scripts/build-local-model.sh": r"CMAKE_OSX_DEPLOYMENT_TARGET=(\d+)\.",
    "scripts/build-voice.sh": r"-mmacosx-version-min=(\d+)\.",
}
PRIVATE_REPOSITORY = "github.com/earthknow1/typing-assistant"
SUBJECT = re.compile(
    r"(?:feat|fix|perf|refactor|test|docs|build|ci|chore|style|revert|merge)(?:\([\w./-]+\))?!?: \S.*"
)
# The same document in Thai and English.
# Names in the guide that macOS shows, and two that ResultComparison puts together.
ELSEWHERE = {
    "ABC – Extended", "Canadian", "Differentiate Without Color", "Keyboard navigation", "Open Anyway",
    "Recently Requested", "Shortcut", "Show Changes", "Show Original", "System Settings", "ไป", "ไปที่โฟลเดอร์…",
}
MENU = re.compile(r"(?<!System )\bSettings(?: → [^→,.;:()|]+)+")
PAIRS = (("README.md", "README.en.md"), ("PRIVACY.md", "PRIVACY.en.md"))
PRIVATE_FILE = re.compile(
    r"(?:^|/)(?:\.env(?:\.(?!example$).*)?|id_(?:rsa|ed25519)|[^/]*\.(?:p12|p8|pem|key|cer|mobileprovision|"
    r"keychain(?:-db)?|wav|m4a|mp3|caf|aiff?|gguf|safetensors|log))$",
    re.I,
)
SECRET = re.compile(
    r"-----BEGIN [A-Z ]*PRIVATE KEY|\bgh[pousr]_[A-Za-z0-9]{36}|\bgithub_pat_\w{20}|\bAKIA[0-9A-Z]{16}\b"
    r"|\bhf_[A-Za-z0-9]{30}|\bsk-[A-Za-z0-9_-]{24}|\bxox[abp]-\w{10}"
)
# Data that may be public only as this very file, by SHA-256. Older builds of it were counted from texts that nobody cleared.
# Put a new checksum here only for data made from the texts named in its NOTICE.txt.
CLEARED = {
    "Sources/TypingAssistantCore/Resources/LayoutEngine/engine.bin":
        "6b46c1d711b93077aa614c4ee974a27a6276e0eeb7f2cc73feef1801ae84c03f",
}
PUBLIC_ADDRESS = re.compile(r"(?:\S+@users\.)?noreply(?:@|\.)github\.com")
# Invented names, and the build server that left its path in the pinned MLX library.
HOME = re.compile(r"/(?:Users|home)/(?!(?:example|runner|you|name)\b)[A-Za-z][\w.-]*/")


def tracked(root=ROOT):
    names = subprocess.run(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
        cwd=root, check=True, capture_output=True,
    ).stdout.decode().split("\0")
    return sorted(name for name in names if name and (root / name).is_file())


def logical_lines(text):
    """Yield (number, line) with shell continuations joined and comments left out."""
    start, joined = 0, ""
    for number, line in enumerate(text.splitlines(), 1):
        if not joined:
            start = number
            if line.lstrip().startswith("#"):
                continue
        if line.endswith("\\"):
            joined += line[:-1] + " "
            continue
        yield start, joined + line
        joined = ""
    if joined:
        yield start, joined


def test_names(root, names):
    found = set()
    for name in names:
        if name.startswith("Tests/") and name.endswith(".swift"):
            found.update(TEST.findall((root / name).read_text(encoding="utf-8")))
    return found


def workflow_errors(name, text):
    text = re.sub(r"(?m)(?:^|(?<=[ \t]))#.*", "", text)
    if re.search(r"\bpull_request_target\b", text):
        yield (
            f"{name}: pull_request_target gives a stranger's code the rights of this repository;"
            " use pull_request"
        )
    if not re.search(r"^permissions:", text, re.M):
        yield f"{name}: add 'permissions: contents: read' at the top, or the token can write"
    lines = text.splitlines()
    suites = 0
    for number, line in enumerate(lines, 1):
        if re.match(r"  [\w-]+:\s*$", line):
            suites = 0
        suites += len(re.findall(r"\bscripts/test\.sh\b", line))
        if suites > 1:
            suites = 0
            yield (
                f"{name}:{number}: run the suite of the base commit in a job of its own with 'needs:'; here"
                " the answer to the change waits for it, and the log ends with the results of the base"
            )
        if re.search(r"\bpermissions:\s*[\"']?write-all\b", line):
            yield f"{name}:{number}: write-all gives every right; name the one right that a step needs"
        if not (match := USES.match(line)) or match[1].startswith("./"):
            continue
        action, _, version = match[1].partition("@")
        if not re.fullmatch(r"[0-9a-f]{40}", version):
            yield (
                f"{name}:{number}: {action}@{version} can change under us; pin the commit from"
                f" 'git ls-remote https://github.com/{action}' and name the version in a comment"
            )
        if action != "actions/checkout":
            continue
        indent = len(line) - len(line.lstrip())
        step = []
        for following in lines[number:]:
            depth = len(following) - len(following.lstrip())
            if following.strip() and (depth < indent or following.lstrip().startswith("- ")):
                break
            step.append(following.strip())
        if not re.search(r"\bpersist-credentials:\s*[\"']?false\b", "\n".join(step)):
            yield (
                f"{name}:{number}: add 'persist-credentials: false' under 'with:', or every later"
                " step can read the token"
            )


def download_errors(name, text):
    """A download is saved under a name, and that file is checked before anything else touches it."""
    commands = [
        (number, part.replace('"', "").replace("'", ""))
        for number, line in logical_lines(text)
        for part in re.split(r"&&|\|\||;", line)
    ]
    for index, (number, command) in enumerate(commands):
        if not re.search(r"\b(?:curl|wget)\b", command) or "command -v" in command:
            continue
        if re.search(r"\|\s*(?:\w+=\S+\s+)*(?:sudo\s+)?(?:ba|z)?sh\b", command):
            yield f"{name}:{number}: never pipe a download into a shell; save it and check its SHA-256"
            continue
        saved = SAVED_AS.search(command)
        if not saved:
            yield f"{name}:{number}: save the download with -o and check its SHA-256 with 'shasum -a 256 -c'"
            continue
        file = saved[1].rpartition("/")[2]
        for _, following in commands[index + 1 :]:
            named = re.search(rf"(?<![\w.$-]){re.escape(file)}(?![\w.-])", following)
            if named and re.search(r"\b(?:shasum -a 256|sha256sum) -c", following):
                break
            if named and (moved := re.fullmatch(r"\s*mv (?:-\w+ )?\S+ (\S+)\s*", following)):
                file = moved[1].rpartition("/")[2]
            elif named or USES_FILE.search(following):
                yield (
                    f"{name}:{number}: {file} is used before its SHA-256 is checked; put"
                    f" printf '%s  %s\\n' \"$hash\" \"{file}\" | shasum -a 256 -c - right after the download"
                )
                break
        else:
            yield f"{name}:{number}: check the SHA-256 of {file} with 'shasum -a 256 -c' and a pinned hash"


def test_command_errors(name, text, tests):
    for number, line in logical_lines(text):
        for command in COMMAND.findall(line):
            if command.startswith("swift test") and "--no-parallel" not in command:
                yield (
                    f"{name}:{number}: add --no-parallel; the tests share the windows, the keyboard"
                    " and the settings of one app"
                )
            for selection in SELECTION.findall(command):
                pattern = selection.strip("\"'")
                if variable := re.fullmatch(r"\$\{?(\w+)\}?", pattern):
                    value = re.search(rf"^\s*{variable[1]}=(.+)$", text, re.M)
                    if not value:
                        continue
                    pattern = value[1].strip("\"'")
                if pattern.startswith("<"):
                    continue
                if not any(re.search(pattern, f"TypingAssistantCoreTests.{test}()") for test in tests):
                    yield (
                        f"{name}:{number}: no test matches {pattern}, so this would run nothing or skip"
                        " nothing; use the name of a test that exists"
                    )


def without_code(text):
    return re.sub(r"^(`{3,}|~{3,}).*?^\1", lambda block: "\n" * block[0].count("\n"), text, flags=re.S | re.M)


def anchors(text):
    """The names GitHub gives to the headings of a document."""
    for heading in re.findall(r"^#+ (.+?)\s*$", without_code(text), re.M):
        heading = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", heading).lower()
        yield re.sub(r"[^\w\- \u0e00-\u0e7f]", "", heading).replace(" ", "-")


def link_errors(read_text, name, text, link_targets):
    for number, line in enumerate(without_code(text).splitlines(), 1):
        for link in LINK.findall(line):
            if PRIVATE_REPOSITORY in link:
                yield f"{name}:{number}: nobody else can open {PRIVATE_REPOSITORY}; say it here or drop the link"
            if re.match(r"[a-z][a-z+.-]*:", link):
                continue
            path, _, anchor = unquote(link).partition("#")
            target = name
            if path:
                parts = []
                # GitHub reads a link that starts with / from the top of the repository.
                full = path.lstrip("/") if path.startswith("/") else PurePosixPath(name).parent / path
                for part in PurePosixPath(full).parts:
                    parts = parts[:-1] if part == ".." else [*parts, part]
                target = "/".join(parts) or "."
            if target not in link_targets:
                yield f"{name}:{number}: {link} is not in the repository; link a file that is, or drop the link"
            elif anchor and target.endswith(".md"):
                if anchor not in anchors(read_text(target)):
                    yield f"{name}:{number}: {target} has no heading #{anchor}; use the heading it has now"


def file_errors(name, text, names):
    """A comment or a guide that names a file has to name one that the reader has."""
    for number, line in enumerate(text.splitlines(), 1):
        for file in FILE.findall(line):
            if file not in names:
                yield f"{name}:{number}: {file} is not in the repository; name a file that is, or write here what it says"


def version_errors(root, names):
    found = {}
    for name, pattern in MINIMUM.items():
        if name not in names:
            continue
        match = re.search(pattern, (root / name).read_text(encoding="utf-8"))
        if not match:
            yield f"{name}: no minimum macOS found; say it as before or update MINIMUM in check-repo.py"
            continue
        found[name] = match[1]
    if len(set(found.values())) > 1:
        listed = ", ".join(f"{name} {version}" for name, version in found.items())
        yield f"different minimum macOS versions: {listed}; Pim must build and start with the same one"


def pair_errors(root, names):
    for thai, english in PAIRS:
        if not {thai, english} <= names:
            continue
        shapes = [
            re.findall(r"^(#+) ", without_code((root / name).read_text(encoding="utf-8")), re.M)
            for name in (thai, english)
        ]
        if shapes[0] != shapes[1]:
            yield f"{thai} and {english} have different sections; put the change into both"


def plan_errors(root, name, names):
    """A diagnostics plan is checked in its own commit. This keeps it true afterwards."""
    plan = json.loads((root / name).read_text(encoding="utf-8"))
    for key in ("source", "test"):
        values = plan.get(key, [])
        for value in [values] if isinstance(values, str) else values:
            path, _, test = value.partition("#")
            if path not in names:
                yield f"{name}: {path} does not exist any more; name the file that holds it now"
            elif test and not re.search(rf"\b(?:func|fn|def) `?{test}\b", (root / path).read_text(encoding="utf-8")):
                yield f"{name}: {path} has no test {test} any more; name the test that proves this now"


def field_errors(root, names):
    """The policy lists the fields a plan may name. The app decides which exist."""
    source, policy = "Sources/TypingAssistant/Diagnostics.swift", "scripts/check-diagnostics.py"
    if not {source, policy} <= names:
        return
    event = re.search(
        r"^struct DiagnosticEvent\b.*?^  (?:enum|struct|func)\b", (root / source).read_text(encoding="utf-8"),
        re.S | re.M,
    )
    allowed = re.search(r"^METADATA = \{(.*?)\}", (root / policy).read_text(encoding="utf-8"), re.S | re.M)
    fields = set(re.findall(r"^  var (\w+)", event[0], re.M)) if event else set()
    listed = set(re.findall(r'"(\w+)"', allowed[1])) if allowed else set()
    if fields != listed or not fields:
        changed = ", ".join(sorted(fields ^ listed)) or "nothing found"
        yield f"{policy}: METADATA and DiagnosticEvent in {source} differ ({changed}); change both"


def decision_errors(name, text, names):
    if follower := re.search(r"^superseded-by:\s*(\d{4})", text, re.M):
        if not any(other.startswith(f"docs/adr/{follower[1]}-") for other in names):
            yield f"{name}: decision {follower[1]} does not exist; name the one that replaced this"


def label_errors(root, names):
    """Documents name buttons and menus. A name that changed in the app has to change there too."""
    shown = set()
    for name in names:
        if name.startswith("Sources/") and name.endswith(".swift"):
            shown |= set(re.findall(r'"([^"\\\n]+)', (root / name).read_text(encoding="utf-8")))
    if not shown:
        return
    everything = "\n".join(shown)
    menu_labels = [label.rstrip("…") for label in shown if len(label) > 2]

    def missing(name, number, label):
        return f"{name}:{number}: the app shows no '{label}'; write the name that users see now"

    for name in sorted(name for name in names if name.endswith(".md")):
        for number, line in enumerate((root / name).read_text(encoding="utf-8").splitlines(), 1):
            if name == "GLOSSARY.md" and line.startswith("ชื่อสำหรับผู้ใช้คือ"):
                for label in re.findall(r'"([^"]+)"', line):
                    for part in label.split(" / "):
                        if part not in everything:
                            yield missing(name, number, part)
            # In the guide, bold words are the names of buttons and settings, or keys to press.
            if name == "docs/guide.md":
                for path in re.findall(r"\*\*([^*]+)\*\*", line):
                    for label in path.split(" → "):
                        # "Turn off Pim in…" stands for the name of any app.
                        known = label in ELSEWHERE or label.startswith("กด ")
                        if not known and label.split("…")[0] not in everything:
                            yield missing(name, number, label)
            if "Xcode" in line:
                continue
            for steps in MENU.findall(line.replace("*", "").replace("`", "")):
                for step in steps.split(" → ")[1:]:
                    # Text can follow the last step. Thai has no spaces to end it.
                    if not any(
                        step.startswith(label) and (len(step) == len(label) or step[len(label)] not in ascii_letters)
                        for label in menu_labels
                    ):
                        yield missing(name, number, step.strip()[:40])


def private_errors(root, name):
    if PRIVATE_FILE.search(name):
        yield f"{name}: keys, recordings and logs stay on your Mac; take the file out of Git"
        return
    try:
        text = (root / name).read_text(encoding="utf-8")
    except UnicodeDecodeError:
        return
    yield from private_text_errors(name, text)


def private_text_errors(name, text):
    for number, line in enumerate(text.splitlines(), 1):
        if name.startswith("brain/") and re.search(r"~/|[\w.+-]+@[\w.-]+\.\w+", line):
            yield f"{name}:{number}: remove personal paths and email addresses from public notes"
        if SECRET.search(line):
            yield f"{name}:{number}: this looks like a secret; take it out and make it invalid where it came from"
        if match := HOME.search(line):
            yield f"{name}:{number}: {match[0]} names a person's folder; use $HOME, ~ or /Users/example/"


def brain_errors(read_text, names):
    """Require one index entry for each project note in this snapshot."""
    index = "brain/index.md"
    notes = {name for name in names if name.startswith("brain/") and name.endswith(".md")} - {index}
    if index not in names:
        if notes:
            yield f"{index}: add the project index before recording notes"
        return
    linked = set()
    text = without_code(read_text(index))
    for number, line in enumerate(text.splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        match = re.fullmatch(r"- \[[^\]]+\]\(([^)\s]+)\)", line)
        if not match:
            yield f"{index}:{number}: use a single Markdown link on each list line"
            continue
        target = str(PurePosixPath("brain") / unquote(match[1]).partition("#")[0])
        if target in linked:
            yield f"{index}:{number}: remove the duplicate link to {target}"
        linked.add(target)
    for name in sorted(notes):
        if not re.fullmatch(r"brain/(?:[a-z0-9]+(?:-[a-z0-9]+)*/)*[a-z0-9]+(?:-[a-z0-9]+)*\.md", name):
            yield f"{name}: use lowercase hyphenated names for project notes"
        if name not in linked:
            yield f"{index}: add a relative Markdown link to {name}"


def link_targets_for(names):
    return names | {str(parent) for name in names for parent in PurePosixPath(name).parents}


def staged_brain_errors(root):
    """A working copy can contain notes and edits missing from the commit."""
    def git(*args):
        return subprocess.check_output(["git", *args], cwd=root).decode()

    if not git("diff", "--cached", "--name-only", "--", "brain", "AGENTS.md"):
        return
    # Comparing with the empty tree lists exactly what a checkout would get.
    # ls-files --cached also lists intent-to-add placeholders.
    empty = subprocess.check_output(["git", "hash-object", "-t", "tree", "--stdin"], cwd=root, input=b"").decode().strip()
    names = set(git("diff", "--cached", "--name-only", "--no-renames", "-z", empty).split("\0")) - {""}
    targets = link_targets_for(names)

    def read_staged(name):
        return git("show", ":" + name)

    yield from brain_errors(read_staged, names)
    for name in sorted(names):
        if name == "AGENTS.md" or (name.startswith("brain/") and name.endswith(".md")):
            text = read_staged(name)
            yield from private_text_errors(name, text)
            yield from link_errors(read_staged, name, text, targets)


def errors(root=ROOT):
    def read_text(name):
        return (root / name).read_text(encoding="utf-8")

    names = tracked(root)
    tests = test_names(root, names)
    known = set(names)
    yield from brain_errors(read_text, known)
    for error in staged_brain_errors(root):
        yield f"staged {error}"
    yield from version_errors(root, known)
    yield from pair_errors(root, known)
    yield from field_errors(root, known)
    yield from label_errors(root, known)
    link_targets = None
    for name in names:
        yield from private_errors(root, name)
        if name.startswith("docs/diagnostics/") and name.endswith(".json"):
            yield from plan_errors(root, name, known)
        script = name.endswith((".sh", ".command"))
        workflow = name.startswith(".github/workflows/")
        if not name.endswith((".md", ".py", ".rs", ".sh", ".command", ".swift", ".toml", ".yaml", ".yml")):
            continue
        text = (root / name).read_text(encoding="utf-8")
        # The tests of scripts write files of their own, and Langslip comes with its notice.
        if not name.startswith("scripts/test-") and "/Langslip/" not in name:
            yield from file_errors(name, text, known)
        if workflow:
            yield from workflow_errors(name, text)
        if workflow or script:
            yield from download_errors(name, text)
        if workflow or script or name.endswith(".md"):
            yield from test_command_errors(name, text, tests)
        if name.endswith(".md"):
            if link_targets is None:
                link_targets = link_targets_for(known)
            yield from link_errors(read_text, name, text, link_targets)
            yield from decision_errors(name, text, known)


def message_errors(message, label):
    subject = message.split("\n", 1)[0]
    # Git and GitHub write these two themselves.
    if subject.startswith(("Merge ", 'Revert "')):
        return
    if not SUBJECT.fullmatch(subject):
        yield (
            f"{label}: '{subject}' needs a type, for example 'fix: keep the reading position';"
            " CONTRIBUTING.md lists the types"
        )
    elif re.search(r"[\u0e00-\u0e7f]", subject):
        yield f"{label}: write the subject in English; the text below it can be Thai"


def git(root, *arguments):
    return subprocess.run(
        ["git", "-c", "core.quotePath=false", *arguments], cwd=root, check=True, capture_output=True, text=True,
    ).stdout


def commit_errors(base, head, root=ROOT):
    trees = {}
    for line in git(root, "log", "--format=%H %T", head).splitlines():
        commit, trees[commit] = line.split()
    for entry in filter(str.strip, git(root, "log", "--format=%H%x00%P%x00%B%x01", f"{base}..{head}").split("\1")):
        commit, parents, message = entry.strip().split("\0", 2)
        yield from message_errors(message, commit[:8])
        if parents in trees and trees[parents] == trees[commit]:
            yield (
                f"{commit[:8]}: this commit changes no file; drop it with git rebase, and give a trial build"
                " its own number with PIM_TRIAL=1"
            )


def public_errors(root, head, *commits):
    """The repository is public, and GitHub keeps a commit by its number even after its branch is gone."""
    for line in git(root, "log", "--format=%h%x00%ae%x00%ce", *commits).splitlines():
        commit, *addresses = line.split("\0")
        # The address itself stays out of the message, because CI logs are public too.
        if not all(PUBLIC_ADDRESS.fullmatch(address) for address in addresses):
            yield (
                f"{commit}: its author or committer has an address that is not a GitHub noreply address; set"
                " user.email to yours from github.com/settings/emails and make the commit again"
            )
    for name, cleared in CLEARED.items():
        carrying = git(root, "log", "--format=%H", "--diff-filter=d", *commits, "--", name).split()
        for commit in dict.fromkeys([*carrying, head]):
            data = subprocess.run(["git", "cat-file", "blob", f"{commit}:{name}"], cwd=root, capture_output=True)
            if data.returncode == 0 and hashlib.sha256(data.stdout).hexdigest() != cleared:
                yield (
                    f"{commit[:8]}: {name} is not the file that was cleared for a public repository; keep this branch"
                    " on your Mac, or push one without that file in any commit"
                )


def push_errors(lines, root):
    """Git gives the hook a line for each branch: local name, local commit, remote name, remote commit."""
    for line in filter(str.strip, lines):
        _, head, _, _ = line.split()
        if head.strip("0"):
            yield from public_errors(root, head, head, "--not", "--remotes")


def main(arguments):
    if len(arguments) == 3 and arguments[0] == "--commits":
        found = list(commit_errors(*arguments[1:]))
    elif len(arguments) == 2 and arguments[0] == "--message":
        found = list(message_errors(Path(arguments[1]).read_text(encoding="utf-8"), "commit message"))
    elif len(arguments) == 3 and arguments[0] == "--public":
        base, head = arguments[1:]
        found = list(public_errors(ROOT, head, f"{base}..{head}"))
    elif arguments == ["--push"]:
        found = list(push_errors(sys.stdin, Path.cwd()))
    elif arguments:
        sys.exit(__doc__)
    else:
        found = list(errors())
    for error in found:
        print(f"error: {error}", file=sys.stderr)
    if not found:
        print("Repository rules passed")
    return bool(found)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
