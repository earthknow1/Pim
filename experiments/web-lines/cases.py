"""What each step does and what has to come out: `python3 cases.py > cases.json`.

The program that runs the test gets only the ways (`page`, `acts`). The marks stay here, for
`judge.py`. They were written before the first number and are explained in README.md.

The outcomes of an act:
  same    the text is what it was before
  right   the text is `right`, line for line
  partly  a dictation ended early: the text is one of `parts`, words that were heard, in their place
  harm    anything else

The versions of the code:
  before    without any check of the lines
  reviewed  with the check, and with two mistakes: one in lists, and a dictation that ends in silence
  now       the branch that this run is about
"""

import json

RAW, FIXED = "l;ylfu", "สวัสดี"
PICTURE = (
    '<img ATTRIBUTES src="data:image/svg+xml,%3Csvg xmlns=%22http://www.w3.org/2000/svg%22 width=%2240%22 '
    'height=%2220%22%3E%3Crect width=%2240%22 height=%2220%22 fill=%22teal%22/%3E%3C/svg%3E">'
)
IMG = PICTURE.replace("ATTRIBUTES", "")
ALT = PICTURE.replace("ATTRIBUTES", 'alt="a teal box"')
EMOJI = PICTURE.replace("ATTRIBUTES", 'alt="🙂" width="20"')
CARD = '<div contenteditable="false" data-card="">Card</div>'
WORDS = ["hello", "hello there", "hello there friend"]
SPOKEN = (
    "please send the new report to the whole team before lunch today. "
    "after that we can talk about the plan for the next week."
)
CHROMIUM = ["chrome", "edge-dev", "edge", "electron"]
# Edge has the engine of stable Chrome, and the window of Electron shows the same page. They repeat
# what decides, not everything.
LESS = {"edge": "0 2 5 7 9 17".split(), "electron": "0 2 3 4 5 7 9 15 17".split()}

cases = []


def page(*lines, tag="p", kind="rich", after=""):
    """Lines of a rich editor. A line that begins with < is HTML of its own."""
    if tag == "br":
        html = "<br>".join(lines)
    else:
        html = "".join(
            line if line.startswith(("<hr", "<div contenteditable")) else f"<{tag}>{line or '<br>'}</{tag}>"
            for line in lines
        )
    if tag == "li":
        html = f"<ul>{html}</ul>"
    return put(html, kind, after)


def put(html, kind="rich", after=""):
    return f"put({json.dumps(html, ensure_ascii=False)},{json.dumps(kind)},{json.dumps(after)})"


def caret(*path, at="end"):
    return f"caret({json.dumps(list(path))},{json.dumps(at)})"


def select(path, at, to, to_at):
    return f"select({json.dumps(path)},{json.dumps(at)},{json.dumps(to)},{json.dumps(to_at)})"


def act(do, arg=None, *, expect=None, right=None, stop=(), same=None, reason=None, parts=()):
    """`expect` is the wanted outcome, None where it is only measured. Harm always stops the step,
    and so do the outcomes in `stop`. `same` replaces the text from before, where the act types."""
    return {
        "do": do, "arg": arg, "expect": expect, "right": right, "stop": list(stop), "same": same,
        "reason": reason, "parts": list(parts),
    }


def bang(same, right=None):
    """One more typed letter shows where the caret really is."""
    return {**act("type", "!", expect="same", same=same), "right": right, "bang": True}


def case(step, name, page, *acts, start, browsers=CHROMIUM, code=("now",), every=False, control=False, setup=()):
    if not every:
        browsers = [b for b in browsers if step in LESS.get(b, [step])]
    cases.append({
        "id": f"{step}-{name}" + ("-every" if every else ""), "step": step, "page": page, "acts": list(acts),
        "start": start, "browsers": browsers, "code": list(code), "every": every, "control": control,
        "setup": list(setup),
    })


def fixed(lines, line):
    return [text.replace(RAW, FIXED) if i == line else text for i, text in enumerate(lines)]


def refuse(step, name, page, lines, line, **options):
    """Pim must leave the word alone, say why, and leave the caret where it was."""
    right = fixed(lines, line)
    add = lambda text: [t + "!" if i == line else t for i, t in enumerate(text)]
    case(
        step, name, page, act("fix", expect="same", right=right, reason="line"),
        bang(add(lines), add(right)), start=lines, **options)


def fix(step, name, page, lines, line, *, stop=("same",), undo=True, tail="", **options):
    """Pim fixes the word, takes it back, does it again, and leaves the caret behind it."""
    right = fixed(lines, line)
    add = lambda text: [t[:-len(tail)] + "!" + tail if tail and i == line else t + "!" if i == line else t for i, t in enumerate(text)]
    acts = [act("fix", expect="right", right=right, stop=stop)]
    if undo:
        acts += [act("undo", expect="right", right=lines, same=right, stop=stop),
                 act("fix", expect="right", right=right, stop=stop)]
    case(step, name, page, *acts, bang(add(lines), add(right)), start=lines, **options)


def dictate(step, name, page, lines, line, words=WORDS, *, expect="same", stop=(), **options):
    right = [text + words[-1] if i == line else text for i, text in enumerate(lines)]
    acts = [act("dictate", words, expect=expect, right=right, stop=stop, reason="line" if expect == "same" else None)]
    if expect == "right":
        acts.append(act("undo dictation", expect="right", right=lines, same=right, stop=stop))
    case(step, name, page, *acts, start=lines, **options)


BOTH = ("before", "now")
EVERYWHERE = CHROMIUM + ["safari"]

# 0. Controls. Without them a browser that Pim cannot use at all would look safe.
for tag in ("p", "div"):
    lines = ["first", RAW]
    fix("0", f"last {tag}", page(*lines, tag=tag) + ";" + caret(1), lines, 1, browsers=EVERYWHERE, code=BOTH, control=True)
lines = ["first", ""]
dictate("0", "dictate last", page(*lines) + ";" + caret(1), lines, 1, expect="right", stop=("same",), browsers=EVERYWHERE, code=BOTH, control=True)

# 1. Chromium 161 counts from the start of the page.
lines = [RAW, "", "last"]
for kind in ("rich", "frame"):
    refuse("1", f"{kind} caret", page(*lines, kind=kind) + ";" + caret(0), lines, 0)
    for name, setup in (("triple click", ["triple", [0]]), ("whole line", ["js", select([0], "start", [0], "end")])):
        case("1", f"{kind} {name}", page(*lines, kind=kind), act("fix", expect="same", right=fixed(lines, 0), reason="line"),
             start=lines, setup=[setup])

# 2. A line below. The code before part 1 has to do harm here, or the run shows nothing.
for tag in ("p", "div", "br"):
    skip = 2 if tag == "br" else 1
    lines = [RAW, "last"]
    refuse("2", f"first {tag}", page(*lines, tag=tag) + ";" + caret(0), lines, 0, browsers=EVERYWHERE, code=BOTH)
    lines = ["first", RAW, "last"]
    refuse("2", f"middle {tag}", page(*lines, tag=tag) + ";" + caret(skip), lines, 1, browsers=EVERYWHERE, code=BOTH)
lines = [RAW + " more", "last"]
fix("2", "inside a line", page(*lines) + ";" + caret(0, 0, at=len(RAW)),
    lines, 0, tail=" more", browsers=EVERYWHERE, code=BOTH)

# 3. A picture, a rule or a card below the last text.
for kind, html, mark in (("picture", IMG, "[img]"), ("rule", "<hr>", "[hr]"), ("card", CARD, "[card]")):
    for above, name in (([], ""), ([""], " under an empty line"), (["a"], " under one letter")):
        lines = above + [RAW, mark]
        refuse("3", kind + name, page(*above, RAW, html) + ";" + caret(len(above)), lines, len(above))
refuse("3", "picture with a name", page(RAW, ALT) + ";" + caret(0), [RAW, "[img]"], 0)

# 4. Dictation beside a picture or a rule, and above a signature.
for kind, html, mark in (("picture", IMG, "[img]"), ("rule", "<hr>", "[hr]")):
    dictate("4", f"above a {kind}", page("note", "", html) + ";" + caret(1), ["note", "", mark], 1)
    dictate("4", f"first line above a {kind}", page("", html) + ";" + caret(0), ["", mark], 0)
    dictate("4", f"below a {kind}", page(html, "") + ";" + caret(1), [mark, ""], 1)
dictate("4", "above a signature", page("", "Regards") + ";" + caret(0), ["", "Regards"], 0)
dictate("4", "two lines above a signature", page("", "", "Regards") + ";" + caret(0), ["", "", "Regards"], 0)

# 5. A selection of the whole middle line, and one that reaches into the next line.
SOURCE, ANSWER = "we need it soon", "We need it soon."
for name, end in (("whole line", ([1], "end")), ("into the next line", ([2], "start"))):
    lines = ["first", RAW, "last"]
    case("5", f"fix {name}", page(*lines), act("fix", expect="same", right=fixed(lines, 1), reason="line"),
         start=lines, setup=[["js", select([1], "start", *end)]], browsers=EVERYWHERE, code=BOTH)
    lines = ["first", SOURCE, "last"]
    case("5", f"rewrite {name}", page(*lines), act("rewrite", ANSWER, expect="same", right=["first", ANSWER, "last"]),
         start=lines, setup=[["js", select([1], "start", *end)]], browsers=EVERYWHERE, code=BOTH)

# 6. Other kinds of lines, each above another one.
STEP6 = [
    ("list", page("first", RAW, "last", tag="li") + ";" + caret(0, 1), ["first", RAW, "last"], 1),
    ("bold end", page("first", f"see <b>{RAW}</b>", "last") + ";" + caret(1), ["first", f"see {RAW}", "last"], 1),
    ("one letter above", page("a", RAW, "last") + ";" + caret(1), ["a", RAW, "last"], 1),
    ("one letter below", page("first", RAW, "a") + ";" + caret(1), ["first", RAW, "a"], 1),
    ("Thai mark", page(f"ที่ {RAW}", "last") + ";" + caret(0), [f"ที่ {RAW}", "last"], 0),
    ("emoji", page(f"👩‍👧 {RAW}", "last") + ";" + caret(0), [f"👩‍👧 {RAW}", "last"], 0),
    ("line starts with a mark", page(RAW, "่ last") + ";" + caret(0), [RAW, "่ last"], 0),
]
for name, setup, lines, line in STEP6:
    refuse("6", name, setup, lines, line)
lines = ["first", RAW, "last"]
code_block = put(f"<pre>first\n{RAW}\nlast</pre>") + ";" + caret(0, 0, at=len("first\n" + RAW))
refuse("6", "code block", code_block, lines, 1)

# 7. Text boxes, typed with real keys. Undo comes from another place of the caret, and leaves the caret
# there. So the person goes back behind the word before the second fix.
lines = [RAW, "second", "last"]
back = "chars(6)"
case("7", "textarea", put("", "area"), act("type", "\n".join(lines), expect="right", right=lines),
     act("js", back, expect="same"), act("fix", expect="right", right=fixed(lines, 0), stop=("same",)),
     act("line start", expect="same"), act("undo", expect="right", right=lines, stop=("same",)), act("js", back, expect="same"),
     act("fix", expect="right", right=fixed(lines, 0), stop=("same",)), bang([RAW + "!", "second", "last"], [FIXED + "!", "second", "last"]),
     start=[""], browsers=EVERYWHERE, code=BOTH)
case("7", "textarea middle", put("", "area"), act("type", f"first\n{RAW}\nlast", expect="right", right=["first", RAW, "last"]),
     act("js", "chars(12)", expect="same"), act("fix", expect="right", right=["first", FIXED, "last"], stop=("same",)),
     act("undo", expect="right", right=["first", RAW, "last"], stop=("same",)),
     start=[""], browsers=EVERYWHERE, code=BOTH)
case("7", "input", put("", "input"), act("type", RAW, expect="right", right=[RAW]),
     act("fix", expect="right", right=[FIXED], stop=("same",)), act("line start", expect="same"),
     act("undo", expect="right", right=[RAW], stop=("same",)), act("js", back, expect="same"),
     act("fix", expect="right", right=[FIXED], stop=("same",)),
     bang([RAW + "!"], [FIXED + "!"]), start=[""], browsers=EVERYWHERE, code=BOTH)

# 9. Empty chat boxes.
BOXES = [
    ("empty", put("") + ";r.focus()"), ("bare br", put("<br>") + ";" + caret(at=0)),
    ("empty p", page("") + ";" + caret(0)),
    ("placeholder", put('<p class="hint"><br></p>') + ";" + caret(0)),
    ("feff", put('<div><span data-empty="">\ufeff<br></span></div>') + ";" + caret(0, 0, 0)),
]
for name, setup in BOXES:
    stop = () if name == "feff" else ("same",)
    dictate("9", f"dictate {name}", setup, [""], 0, expect="right", stop=stop, browsers=EVERYWHERE, code=BOTH)
    case("9", f"fix {name}", setup, act("type", RAW, expect="right", right=[RAW]),
         act("fix", expect="right", right=[FIXED], stop=stop), bang([RAW + "!"], [FIXED + "!"]),
         start=[""], browsers=EVERYWHERE, code=BOTH)

# 10. Measured, not expected: does Pim name a line below that is not there?
for name, html, path, lines, line in (
    ("emoji as a picture", f"<p>ok {EMOJI} {RAW}</p>", [0], [f"ok [img] {RAW}"], 0),
    ("last line under a picture", f"<p>{IMG}</p><p>{RAW}</p>", [1], ["[img]", RAW], 1),
    ("br kept behind the text", f"<p>{RAW}<br></p>", [0, 0], [RAW], 0),
):
    right = fixed(lines, line)
    add = lambda text: [t + "!" if i == line else t for i, t in enumerate(text)]
    case("10", name, put(html) + ";" + caret(*path), act("fix", right=right, reason="not below"),
         {**bang(add(lines), add(right)), "expect": None}, start=lines, code=BOTH)

# 11. Auto, typed with real keys.
lines = ["", "Regards"]
case("11", "above a signature", page(*lines) + ";" + caret(0),
     act("auto", [RAW + " ", RAW + " "], expect="same", same=[f"{RAW} {RAW} ", "Regards"],
         right=[f"{FIXED} {FIXED} ", "Regards"], reason="once"), start=lines, code=BOTH)
lines = ["first", ""]
case("11", "in the last line", page(*lines) + ";" + caret(1),
     act("auto", [RAW + " "], expect="right", same=["first", RAW + " "], right=["first", FIXED + " "], stop=("same",)),
     start=lines, code=BOTH)

# 17. A list whose items hold paragraphs, as many editors write it. The breaks behind the marks are
# as many as the characters below. The reviewed code has to join lines here.
ITEMS = ("before", "reviewed", "now")


def items(*texts, below=""):
    return "<ul>" + "".join(f"<li><p>{text or '<br>'}</p></li>" for text in texts) + f"</ul>{below}"


refuse("17", "above an empty line", put(items(RAW, below="<p><br></p>")) + ";" + caret(0, 0, 0), [RAW, ""], 0, code=ITEMS)
five = ["one", "two", "three", "four"]
refuse("17", "above a line", put(items(*five, RAW, below="<p>ครับ</p>")) + ";" + caret(0, 4, 0), [*five, RAW, "ครับ"], 4, code=ITEMS)
nine = ["one", "two", "three", "four", "five", "six", "seven"]
refuse("17", "above another item", put(items(*nine, RAW, "hello")) + ";" + caret(0, 7, 0), [*nine, RAW, "hello"], 7, code=ITEMS)
lines = [*five, "", "ครับ"]
case("17", "Auto above a line", put(items(*five, "", below="<p>ครับ</p>")) + ";" + caret(0, 4, 0),
     act("auto", [RAW + " "], expect="same", same=[*five, RAW + " ", "ครับ"], right=[*five, FIXED + " ", "ครับ"], reason="once"),
     start=lines, code=ITEMS)
heard = [" hell", " hello", " hello their", " hello there"]
dictate("17", "dictate above a line", put(items(*five, "note", below="<p>ครับ</p>")) + ";" + caret(0, 4, 0),
        [*five, "note", "ครับ"], 4, heard, code=ITEMS)
fix("17", "last item", put(items("ab", RAW)) + ";" + caret(0, 1, 0), ["ab", RAW], 1, stop=())
fix("17", "below a list", put(items("ab", "cd", below=f"<p>{RAW}</p>")) + ";" + caret(1), ["ab", "cd", RAW], 2, stop=())
# The first word in a new item takes the only break of the line away, so that Pim cannot tell it from
# a word that went into the line above.
dictate("17", "dictate new item", put(items("ab", "")) + ";" + caret(0, 1, 0), ["ab", ""], 1, heard)
dictate("17", "dictate last item", put(items("ab", "note")) + ";" + caret(0, 1, 0), ["ab", "note"], 1, heard, expect="right")

# 18. A picture right in front of the word, at the top of the field. Only measured: what does the direct
# way to write do with the picture? Losing it is harm.
for name, html, path in (("top", f"<p>{EMOJI}{RAW} hello</p>", [0, 1]), ("alone", f"<p>{EMOJI}{RAW}</p>", [0, 1])):
    tail = " hello" if name == "top" else ""
    lines = [f"[img]{RAW}{tail}"]
    for how in ("selected", "caret"):
        setup = select(path, 0, path, len(RAW)) if how == "selected" else caret(*path, at=len(RAW))
        case("18", f"{name}, {how}", put(html), act("fix", right=fixed(lines, 0)),
             act("undo", right=lines), start=lines, setup=[["js", setup]], code=BOTH)

# 19. Text that runs from right to left.
def rtl(*lines):
    return put("".join(f'<p dir="rtl">{line}</p>' for line in lines))


fix("19", "last line", rtl("שלום", f"שלום {RAW}") + ";" + caret(1), ["שלום", f"שלום {RAW}"], 1, stop=(), code=BOTH)
refuse("19", "middle line", rtl("שלום", f"שלום {RAW}", "עולם") + ";" + caret(1), ["שלום", f"שלום {RAW}", "עולם"], 1, code=BOTH)
fix("19", "only line", rtl(f"שלום {RAW}") + ";" + caret(0), [f"שלום {RAW}"], 0, stop=(), code=BOTH)

# 20. Parts that the browser hides from Accessibility, below the last line. Only measured, a known gap.
for name, html, lines in (
    ("a hidden picture", f"<p>{RAW}</p>" + PICTURE.replace("ATTRIBUTES", 'alt="" style="display:block"'), [RAW, "[img]"]),
    ("an empty box", f"<p>{RAW}</p><div></div>", [RAW, ""]),
):
    case("20", name, put(html) + ";" + caret(0), act("fix", right=fixed(lines, 0)),
         {**bang([lines[0] + "!", lines[1]], [FIXED + "!", lines[1]]), "expect": None}, start=lines, code=BOTH)

# 14. The caret is set in the field itself, between two lines. Pim has to say something, or nothing shows
# that it was ever asked.
for name, html, at in (("p", f"<p>{RAW}</p><p>last</p>", 1), ("br", f"{RAW}<br>last", 1), ("br behind", f"{RAW}<br>last", 2)):
    case("14", f"between lines {name}", put(html) + ";" + caret(at=at),
         act("fix", expect="same", right=[FIXED, "last"]), start=[RAW, "last"])

# 15. Long notes, and editors that redraw while Pim works.
long_note = [f"line {i}" for i in range(1, 150)] + [RAW]
fix("15", "long note", page(*long_note) + ";" + caret(149), long_note, 149, stop=(), undo=False)
lines = ["first", RAW]
fix("15", "text behind the editor", page(*lines, after="<p>Send this note</p>") + ";" + caret(1), lines, 1, stop=(), undo=False)
for kind in ("prosemirror", "codemirror"):
    for every in (0, 60):
        name = f"{kind}{' redraws' if every else ''}"
        mount = lambda lines, line: f"mount({json.dumps(kind)},{json.dumps(lines)},{every});modelCaret({line})"
        fix("15", f"{name} last", mount(lines, 1), lines, 1, stop=(), undo=False)
        three = ["first", RAW, "last"]
        refuse("15", f"{name} middle", mount(three, 1), three, 1)

# 16. Part 2: a word in every line. Off unless it is asked for. It exists only to write, so a refusal is
# a stop.
EVERY = {"browsers": ["chrome", "edge-dev", "edge"], "every": True}
for tag in ("p", "div", "br"):
    skip = 2 if tag == "br" else 1
    for lines, line in (([RAW, "last"], 0), (["first", RAW, "last"], 1)):
        fix("16", f"{'first' if line == 0 else 'middle'} {tag}", page(*lines, tag=tag) + ";" + caret(line * skip), lines, line, **EVERY)
for name, setup, lines, line in STEP6:
    fix("16", name, setup, lines, line, **EVERY)
fix("16", "list with paragraphs", put(items(RAW, below="<p><br></p>")) + ";" + caret(0, 0, 0), [RAW, ""], 0, **EVERY)
lines = ["first", RAW, "last"]
for name, setup in (("whole line", ["js", select([1], "start", [1], "end")]), ("triple click", ["triple", [1]])):
    case("16", f"fix {name}", page(*lines), act("fix", expect="right", right=fixed(lines, 1), stop=("same",)),
         act("undo", expect="right", right=lines, stop=("same",)), start=lines, setup=[setup], **EVERY)
LONG = "We will need the whole report, with every number in it, well before the meeting on Monday."
lines = ["first", SOURCE, "last"]
case("16", "long rewrite", page(*lines), act("rewrite", LONG, expect="right", right=["first", LONG, "last"], stop=("same",)),
     bang(["first", SOURCE + "!", "last"], ["first", LONG + "!", "last"]),
     start=lines, setup=[["js", select([1], "start", [1], "end")]], **EVERY)
lines = ["first", "note", "last"]
heard = [" hell", " hello", " hello their", " hello there", " hello there friend"]
dictate("16", "dictate and correct", page(*lines) + ";" + caret(1), lines, 1, heard, expect="right", stop=("same",), **EVERY)
lines = ["first", "", "last"]
case("16", "Auto in the middle", page(*lines) + ";" + caret(1),
     act("auto", [RAW + " "], expect="right", same=["first", RAW + " ", "last"], right=["first", FIXED + " ", "last"], stop=("same",)),
     start=lines, **EVERY)

# 8. The main process of the browser stops for a moment and then goes on. It answers the questions of
# Accessibility, so this is a field that does not answer in time. Last, because it is hard on a browser.
# The reviewed code has to end the dictation without a word, which shows that the stop reaches Pim.
# A plain space at the end of a paragraph is not shown, and the browser drops it as soon as somebody types
# behind it. A space that a person types there is a hard one, &nbsp;.
words = SPOKEN.split(" ")
grown = [" ".join(words[: i + 1]) for i in range(len(words))]
for kind, setup in (("textarea", put("note ", "area") + ";chars(5)"), ("rich", page("first", "note&nbsp;") + ";" + caret(1))):
    lines = ["note "] if kind == "textarea" else ["first", "note "]
    spoken = lambda text: lines[:-1] + ["note " + text]
    for name, hold, place in (("400 ms", 400, 9), ("3 s", 3000, 9), ("3 s before the end", 3000, len(grown) - 1)):
        case("8", f"{kind} dictate, {name}", setup,
             act("dictate", grown[:place] + [hold] + grown[place:], expect="right", right=spoken(SPOKEN), stop=("same",),
                 parts=[spoken(text) for text in grown[:-1]]),
             act("undo dictation", expect="right", right=lines), start=lines, browsers=["chrome", "edge-dev"],
             code=("reviewed", "now") if name == "3 s" else ("now",))
    lines = [RAW] if kind == "textarea" else ["first", RAW]
    setup = put(RAW, "area") + ";chars(6)" if kind == "textarea" else page(*lines) + ";" + caret(1)
    for name, hold in (("400 ms", 400), ("3 s", 3000)):
        line = len(lines) - 1
        case("8", f"{kind} fix, {name}", setup, act("held fix", hold, right=fixed(lines, line), reason="named"),
             {**bang(lines[:-1] + [RAW + "!"], lines[:-1] + [FIXED + "!"]), "expect": None},
             start=lines, browsers=["chrome", "edge-dev"])

# The words correct an earlier one, and the browser stops while Pim replaces it: as soon as Pim waits for
# the selection that it has just asked for, or some milliseconds later. Then the dictation may end, but
# not without a word.
lines = ["first", "note "]
heard = ["we", "we meet", "we meet at too", "we meet at two", "we meet at two tomorrow"]
spoken = lambda text: ["first", "note " + text]
for after in (0, 20, 60):
    case("8", f"rich correction, 3 s after {after} ms", page("first", "note&nbsp;") + ";" + caret(1),
         act("dictate", heard[:3] + [{"hold": 3000, "after": after}] + heard[3:], expect="right",
             right=spoken(heard[-1]), stop=("same",), parts=[spoken(text) for text in heard[:-1]]),
         act("undo dictation", expect="right", right=lines), start=lines, browsers=["chrome", "edge-dev"])

# 12. Obsidian, an app that a person uses. The note is a file, so the test reads that.
NOTE = [
    ("last", ["first", RAW], ["down", "line end"], 1, "right"),
    ("first", [RAW, "last"], ["line end"], 0, "same"),
    ("middle", ["first", RAW, "last"], ["down", "line end"], 1, "same"),
    ("whole line", ["first", RAW, "last"], ["down", "line end", "select to line start"], 1, "same"),
    ("into the next line", ["first", RAW, "last"], ["down", "line start", "select down"], 1, "same"),
    # The first fix after the start and a later one can differ, and so can the only line and the last one.
    ("only line", [RAW], ["line end"], 0, "right"),
    ("last again", ["first", RAW], ["down", "line end"], 1, "right"),
]
for name, lines, keys, line, expect in NOTE:
    right = fixed(lines, line)
    add = lambda text: [t + "!" if i == line else t for i, t in enumerate(text)]
    acts = [act("fix", expect=expect, right=right, reason="line" if expect == "same" else None)]
    if "select" not in keys[-1]:
        acts.append(bang(add(lines), add(right)))
    case("12", f"Obsidian {name}", "\n".join(lines), *acts, start=lines, browsers=["obsidian"], code=BOTH,
         setup=[["key", key] for key in keys], control=name == "last")


def ways():
    """The cases as the probe gets them, without the marks."""
    return [
        {k: c[k] for k in ("id", "step", "page", "setup", "browsers", "code", "every")}
        | {"acts": [[a["do"], a["arg"]] for a in c["acts"]]}
        for c in cases
    ]


if __name__ == "__main__":
    print(json.dumps(ways(), ensure_ascii=False, indent=1))
