#!/usr/bin/env bash
# Fails when a `@Test` creates a window/panel, renders/draws a view, or sends a window event
# without `.graphical` on itself, on an enclosing `@Suite` (including across extensions),
# or behind a `VERSAILLES_*` environment gate.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

python3 - "$ROOT" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
targets = ["VersaillesMacTests", "VersaillesWindowsTests", "VersaillesLinuxTests"]

gui_re = re.compile(
    r'\b(?:NSWindow|NSPanel|InvocationPanelWindow|ShellWindow|OverlayPanel|CreateWindowExW|WindowsUIHost)\s*\('
    r'|\bStage\s*\{'
    r'|\b(?:NSHostingView|ImageRenderer)\s*\('
    r'|\bcacheDisplay\s*\('
    r'|\.\s*sendEvent\s*\('
)
# Helpers that are not tests themselves.
skip_parts = {"Support"}
skip_suffixes = ("Fakes.swift", "StagedWindows.swift")

DECL_RE = re.compile(r'\b(?:struct|class|actor|enum)\s+([A-Za-z_][A-Za-z0-9_]*)\b')
EXT_RE = re.compile(r'\bextension\s+([A-Za-z_][A-Za-z0-9_]*)\b')
ATTR_RE = re.compile(r'@(Suite|Test)\b')
FUNC_RE = re.compile(r'\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)\s*[<(]')
VERSAILLES_ENV_RE = re.compile(r'environment\s*\[\s*"VERSAILLES_[^"]+"')
GRAPHICAL_TRAIT_RE = re.compile(r'\.graphical\b')
ALIAS_GRAPHICAL_RE = re.compile(r'\blet\s+([A-Za-z_][A-Za-z0-9_]*)\b[^=\n]*=\s*(?:ConditionTrait\s*)?\.graphical\b')
ALIAS_ENV_RE = re.compile(r'\blet\s+([A-Za-z_][A-Za-z0-9_]*)\b[^=\n]*=[^\n]*environment\s*\[\s*"VERSAILLES_[^"]+"')


def strip_swift(text):
    """Return (code_no_comments_no_strings, code_no_comments) preserving line numbers and lengths."""
    n = len(text)
    no_comments = list(text)
    no_strings = list(text)
    i = 0
    while i < n:
        c = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        # Line comment
        if c == "/" and nxt == "/":
            j = i
            while j < n and text[j] != "\n":
                no_comments[j] = " "
                no_strings[j] = " "
                j += 1
            i = j
            continue
        # Block comment (Swift supports nesting)
        if c == "/" and nxt == "*":
            depth = 1
            no_comments[i] = no_comments[i + 1] = " "
            no_strings[i] = no_strings[i + 1] = " "
            i += 2
            while i < n and depth > 0:
                if text[i] == "/" and i + 1 < n and text[i + 1] == "*":
                    depth += 1
                    no_comments[i] = no_comments[i + 1] = " "
                    no_strings[i] = no_strings[i + 1] = " "
                    i += 2
                elif text[i] == "*" and i + 1 < n and text[i + 1] == "/":
                    depth -= 1
                    no_comments[i] = no_comments[i + 1] = " "
                    no_strings[i] = no_strings[i + 1] = " "
                    i += 2
                else:
                    if text[i] != "\n":
                        no_comments[i] = " "
                        no_strings[i] = " "
                    i += 1
            continue
        # Extended string delimiter #"..."# or #"""..."""#
        if c == "#":
            h = i
            while h < n and text[h] == "#":
                h += 1
            hashes = h - i
            if h < n and text[h] == '"':
                triple = text[h : h + 3] == '"""'
                delim = ('"""' if triple else '"') + "#" * hashes
                j = h + (3 if triple else 1)
                while j < n:
                    if text[j : j + len(delim)] == delim:
                        end = j + len(delim)
                        for k in range(i, end):
                            if text[k] != "\n":
                                no_strings[k] = " "
                        i = end
                        break
                    j += 1
                else:
                    i = n
                continue
        # Normal or multiline string literal
        if c == '"':
            triple = text[i : i + 3] == '"""'
            j = i + (3 if triple else 1)
            while j < n:
                if not triple and text[j] == "\\":
                    j += 2
                    continue
                if triple and text[j] == "\\" and j + 1 < n:
                    j += 2
                    continue
                if (triple and text[j : j + 3] == '"""') or (not triple and text[j] == '"'):
                    end = j + (3 if triple else 1)
                    for k in range(i, end):
                        if text[k] != "\n":
                            no_strings[k] = " "
                    i = end
                    break
                j += 1
            else:
                i = n
            continue
        i += 1
    return "".join(no_strings), "".join(no_comments)


def match_delim(code, start, open_ch, close_ch):
    """Return index of matching close_ch for open_ch at start, or -1."""
    depth = 0
    for idx in range(start, len(code)):
        ch = code[idx]
        if ch == open_ch:
            depth += 1
        elif ch == close_ch:
            depth -= 1
            if depth == 0:
                return idx
    return -1


def parse_attr_args(code, pos):
    """Given position right after '@Test' or '@Suite', return (args_start, args_end, after_pos)."""
    n = len(code)
    j = pos
    while j < n and code[j] in " \t\r\n":
        j += 1
    if j < n and code[j] == "(":
        end = match_delim(code, j, "(", ")")
        if end != -1:
            return j + 1, end, end + 1
    return None, None, pos


def is_guarded(raw_args, graphical_aliases, env_aliases):
    if not raw_args:
        return False
    if GRAPHICAL_TRAIT_RE.search(raw_args):
        return True
    if VERSAILLES_ENV_RE.search(raw_args):
        return True
    for name in graphical_aliases:
        if re.search(rf'\b{re.escape(name)}\b', raw_args):
            return True
    for name in env_aliases:
        if re.search(rf'\.enabled\s*\(\s*if:\s*(?:!?\s*)?{re.escape(name)}\b', raw_args):
            return True
    return False


def line_of(text, pos):
    return text.count("\n", 0, pos) + 1


def parse_file(path):
    text = path.read_text(encoding="utf-8", errors="ignore")
    if "@Test" not in text and "@Suite" not in text:
        return None
    code, no_comments = strip_swift(text)
    graphical_aliases = set(ALIAS_GRAPHICAL_RE.findall(no_comments))
    env_aliases = set(ALIAS_ENV_RE.findall(no_comments))
    return (path, text, code, no_comments, graphical_aliases, env_aliases)


def scan_declarations(code, no_comments, graphical_aliases, env_aliases):
    """Walk top-level/nested scopes and collect suites and tests with their spans."""
    n = len(code)
    suites = []  # (name, guarded)
    tests = []   # (func_name, attr_line, body_start, body_end, own_guarded, enclosing_names, enclosing_guarded)

    # Track brace scopes: list of (close_idx, kind, name, guarded)
    scopes = []
    i = 0
    pending_suite_guarded = None
    pending_test = None  # (attr_line, own_guarded, after_pos)

    # Collect attribute positions sorted.
    events = []
    for m in ATTR_RE.finditer(code):
        events.append((m.start(), "attr", m))
    for m in DECL_RE.finditer(code):
        events.append((m.start(), "decl", m))
    for m in EXT_RE.finditer(code):
        events.append((m.start(), "ext", m))
    events.sort(key=lambda e: e[0])

    # Precompute brace matching only when needed; walk sequentially tracking scopes via braces.
    ev_idx = 0
    num_ev = len(events)
    while i < n:
        # Pop scopes that ended before or at i.
        while scopes and i > scopes[-1][0]:
            scopes.pop()
        while ev_idx < num_ev and events[ev_idx][0] < i:
            ev_idx += 1

        if ev_idx < num_ev and events[ev_idx][0] == i:
            _, kind, m = events[ev_idx]
            ev_idx += 1
            if kind == "attr":
                attr_kind = m.group(1)
                a_start, a_end, after = parse_attr_args(code, m.end())
                raw_args = no_comments[a_start:a_end] if a_start is not None else ""
                guarded = is_guarded(raw_args, graphical_aliases, env_aliases)
                if attr_kind == "Suite":
                    pending_suite_guarded = bool(pending_suite_guarded or guarded)
                else:
                    pending_test = (line_of(code, m.start()), guarded, after)
                i = after
                continue
            elif kind in ("decl", "ext"):
                # Make sure this isn't inside a function body if we only care about type/extension scopes,
                # though Swift allows nested types and local types too.
                # Ignore `enum` cases or references like `struct` in comments (already stripped).
                # Find opening '{' for this declaration before any ';'.
                j = m.end()
                brace_pos = -1
                while j < n:
                    if code[j] == "{":
                        brace_pos = j
                        break
                    if code[j] == ";" or (code[j] == "\n" and pending_suite_guarded is None and kind == "decl" and not re.match(r'^[\s,:<>\w\.()\[\]]*$', code[m.end():j])):
                        break
                    j += 1
                # Avoid matching `func foo() -> struct` or parameter labels; check line doesn't end in wrong token.
                # Actually in Swift, decl header only contains generic/inheritance/where clauses before '{'.
                header = code[m.end():brace_pos] if brace_pos != -1 else ""
                if brace_pos != -1 and not re.search(r'[=;]', header):
                    close_pos = match_delim(code, brace_pos, "{", "}")
                    if close_pos != -1:
                        type_name = m.group(1)
                        # Check if a @Suite attached right before this declaration (no intervening '{' or '}').
                        is_suite_guarded = False
                        if kind == "decl" and pending_suite_guarded is not None:
                            is_suite_guarded = pending_suite_guarded
                            suites.append((type_name, is_suite_guarded))
                            pending_suite_guarded = None
                        elif kind == "ext":
                            # Extension cannot have @Suite, it inherits from its extended type.
                            pending_suite_guarded = None
                        scopes.append((close_pos, kind, type_name, is_suite_guarded))
                        i = brace_pos + 1
                        continue
            i += 1
            continue

        # Handle pending @Test -> find `func <name> ... { ... }`
        if pending_test is not None and i >= pending_test[2]:
            attr_line, own_guarded, _ = pending_test
            fm = FUNC_RE.search(code, i)
            # Only bind if no other @Test/@Suite intervenes and no scope closes before func.
            if fm is not None:
                # Find the opening '{' of the function body (skipping parens/arrows/throws/async/where).
                # Walk from fm.end() tracking paren depth to find first '{' at depth 0.
                p_depth = 0
                b_pos = -1
                k = fm.end() - 1
                while k < n:
                    ch = code[k]
                    if ch == "(":
                        p_depth += 1
                    elif ch == ")":
                        p_depth -= 1
                    elif ch == "{" and p_depth == 0:
                        b_pos = k
                        break
                    k += 1
                if b_pos != -1:
                    b_end = match_delim(code, b_pos, "{", "}")
                    if b_end != -1:
                        enc_names = [s[2] for s in scopes]
                        enc_guarded = any(s[3] for s in scopes)
                        tests.append((fm.group(1), attr_line, b_pos, b_end, own_guarded, enc_names, enc_guarded))
                        pending_test = None
                        i = b_end + 1
                        # Advance ev_idx past events inside the test body.
                        while ev_idx < num_ev and events[ev_idx][0] < i:
                            ev_idx += 1
                        continue
            pending_test = None

        i += 1

    return suites, tests


# First pass: parse all files and collect @Suite(.graphical) / @Suite(VERSAILLES_*) type names.
parsed = []
graphical_suites = set()

for target in targets:
    base = root / "Tests" / target
    if not base.exists():
        continue
    for path in sorted(base.rglob("*.swift")):
        rel = path.relative_to(root)
        if any(part in skip_parts for part in rel.parts) or path.name.endswith(skip_suffixes):
            continue
        item = parse_file(path)
        if item is None:
            continue
        parsed.append((rel, item))
        _, text, code, no_comments, graphical_aliases, env_aliases = item
        suites, _ = scan_declarations(code, no_comments, graphical_aliases, env_aliases)
        for sname, sguarded in suites:
            if sguarded:
                graphical_suites.add(sname)

# Second pass: check every @Test individually.
failures = []
for rel, (path, text, code, no_comments, graphical_aliases, env_aliases) in parsed:
    _, tests = scan_declarations(code, no_comments, graphical_aliases, env_aliases)
    raw_lines = text.splitlines()
    for func_name, attr_line, b_start, b_end, own_guarded, enc_names, enc_guarded in tests:
        if own_guarded or enc_guarded or any(name in graphical_suites for name in enc_names):
            continue
        body_code = code[b_start : b_end + 1]
        if not gui_re.search(body_code):
            continue
        hits = []
        base_line = line_of(code, b_start)
        for offset, line in enumerate(body_code.splitlines()):
            if gui_re.search(line):
                ln = base_line + offset
                hits.append(f"{ln}: {raw_lines[ln - 1].strip()[:80]}")
        failures.append((str(rel), func_name, attr_line, hits[:3]))

if failures:
    print("graphical-tests-check: found @Test(s) using windows/drawing/events without .graphical:", file=sys.stderr)
    for rel, func_name, attr_line, hits in failures:
        print(f"  {rel}:{attr_line} ({func_name})", file=sys.stderr)
        for h in hits:
            print(f"    {h}", file=sys.stderr)
    sys.exit(1)

print("graphical-tests-check: OK (no unmarked graphical @Test found)")
PY
