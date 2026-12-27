#!/usr/bin/env python3
"""Find Odin code that compiles and runs but breaks memory or thread safety rules.

usage: check.py [--base REF] [--strict] [PATH ...]

--base REF   report only findings on lines changed since REF, plus untracked files
--strict     also report unchecked new, make and clone outside tests
A finding is a place to look at, not a proof. Accept one with a comment on the same
line or up to three lines above it that says why the place is safe:
  // safety: <reason>        any rule
  // lifetime: <reason>      THREAD-PTR: who keeps the pointee alive until the join
Exit status: 0 nothing found, 1 findings, 2 usage or Git error.
"""
import argparse
import re
import subprocess
import sys
from pathlib import Path

SKIP = {"vendor", ".raven", ".git", "node_modules", "_apalache-out"}
CREATE = r"\bthread\.create(?:_and_start(?:_with(?:_poly)?_data\d?)?)?\("
FREE = r"\b(?:delete|free|\w*(?:destroy|release|close)\w*)\(\s*&?"


def blank(text):
    """Replace comments, strings and runes with spaces; keep offsets and lines."""
    pattern = r"//[^\n]*|/\*.*?\*/|\"(?:\\.|[^\"\\\n])*\"|`[^`]*`|'(?:\\.|[^'\\\n])+'"
    return re.sub(pattern, lambda m: re.sub(r"[^\n]", " ", m.group()), text, flags=re.S)


def closing(code, start, pair="{}"):
    depth = 0
    for at in range(start, len(code)):
        if code[at] == pair[0]:
            depth += 1
        elif code[at] == pair[1]:
            depth -= 1
            if depth == 0:
                return at
    return len(code)


def procedures(code):
    """Yield (named results, body start, body end) of procedures with named results."""
    for m in re.finditer(r"\bproc\b[^\n(]*\(", code):
        end = closing(code, m.end() - 1, "()")
        arrow = re.compile(r"\s*->\s*\(").match(code, end + 1)
        if not arrow:
            continue
        close = closing(code, arrow.end() - 1, "()")
        body = re.compile(r"[^\n{]*\{").match(code, close + 1)
        if not body:
            continue
        results = code[arrow.end():close]
        names = []
        for part in re.split(r",(?![^\[(]*[\])])", results):
            head, colon, _ = part.partition(":")
            if colon and re.fullmatch(r"\s*\w+\s*", head):
                names.append(head.strip())
            elif not colon and re.fullmatch(r"\s*\w+\s*", part):
                names.append(part.strip())  # `a, b: T`: a waits for the type
        yield names, body.end() - 1, closing(code, body.end() - 1)


def defers(code, start, end):
    for m in re.finditer(r"\bdefer\b", code[start:end]):
        at = start + m.start()
        line = code.find("\n", at)
        line = end if line < 0 else line
        brace = code.find("{", at, line)
        yield at, (closing(code, brace) if brace >= 0 else line)


def scan(text, test, strict):
    code = blank(text)
    found = []

    def add(at, rule, message):
        found.append((code.count("\n", 0, at) + 1, rule, message))

    for m in re.finditer(CREATE, code):
        call = m.group()
        line_start = code.rfind("\n", 0, m.start()) + 1
        args_end = closing(code, m.end() - 1, "()")
        if call == "thread.create(":
            add(m.start(), "THREAD-RAW", "use create_and_start_with_poly_data: t.data is an unchecked rawptr")
        elif "with_data(" in call:
            add(m.start(), "THREAD-RAW", "use create_and_start_with_poly_data: rawptr loses the type")
        elif "poly" in call and "&" in code[m.end():args_end]:
            add(m.start(), "THREAD-PTR", "a pointer is copied, not its pointee: pass a value or state the owner in a `// lifetime:` comment")
        before = code[line_start:m.start()]
        target = re.search(r"([\w.\[\]]+)\s*:?=\s*$", before)
        after = "\n".join(code[args_end:].split("\n")[:5])
        if re.search(r"\b(?:return|if)\b", before):
            continue  # the caller, or the if statement, sees the result
        if not target:
            add(m.start(), "THREAD-NIL", "the handle is dropped: it can be nil and must be destroyed")
        elif not re.search(re.escape(target.group(1)) + r"\s*[!=]=\s*nil", after):
            add(m.start(), "THREAD-NIL", "creation can return nil: check the handle before using it")

    for names, start, end in procedures(code):
        for at, stop in defers(code, start, end):
            block = code[at:stop]
            for name in names:
                if re.search(FREE + name + r"\b(?!\s*\()", block):
                    add(at, "DEFER-RESULT", f"the caller already holds a copy of `{name}`: build in a local and publish it on success")
                    break
                if re.search(r"(?:\{|;|\n|\bdo\b|\bdefer\b)\s*" + name + r"(?:\.\w+)*\s*=(?!=)", block):
                    add(at, "DEFER-RESULT", f"assigning `{name}` in a defer does not change the returned value")
                    break
        for m in re.finditer(r"\breturn\s+(\w+)\[:\]", code[start:end]):
            made = re.findall(r"\b" + m.group(1) + r"\b[^\n]*\[dynamic[^\n]*", code[start:start + m.start()])
            if made and "context.temp_allocator" not in made[-1]:  # temporary memory is never deleted
                add(start + m.start(), "SHORT-SLICE", "delete needs the allocated size: return the dynamic array or an exact copy")

    for m in re.finditer(r"\bvolatile_(?:load|store)\b", code):
        add(m.start(), "VOLATILE", "volatile does not synchronise threads: use sync.atomic_* or a mutex")
    for m in re.finditer(r"#no_bounds_check\b", code):
        add(m.start(), "BOUNDS", "keep bounds checks, or state the proof of the range")
    if strict and not test:
        for m in re.finditer(r"^[ \t]*(\w+)\s*:?=\s*(?:new|make|strings\.clone)\(", code, re.M):
            args = code[m.end() - 1:closing(code, m.end() - 1, "()") + 1]
            after = "\n".join(code[m.end() + len(args):].split("\n")[:4])
            if not re.search(r",\s*0\s*[,)]", args) and not re.search(r"\b" + m.group(1) + r"\s*[!=]=\s*nil|\bor_(?:else|return|break|continue)\b", after):
                add(m.start(1), "ALLOC", "allocation can fail: take the error and check it")

    lines = text.split("\n")
    kept = []
    for line, rule, message in sorted(set(found)):
        near = "\n".join(lines[max(0, line - 4):line])
        words = "safety|lifetime" if rule == "THREAD-PTR" else "safety"
        if not re.search(r"//\s*(?:" + words + r"):[ \t]*\S", near):
            kept.append((line, rule, message))
    return kept


def git(*args):
    done = subprocess.run(["git", *args], capture_output=True, text=True)
    if done.returncode:
        print(done.stderr.strip(), file=sys.stderr)
        sys.exit(2)
    return done.stdout


def sources(root):
    """Odin files Git knows or would add; every file where there is no repository."""
    done = subprocess.run(["git", "-C", str(root), "ls-files", "-co", "--exclude-standard", "-z", "--", "*.odin"],
                          capture_output=True, text=True)
    if done.returncode:
        return list(root.rglob("*.odin"))
    return [root / name for name in done.stdout.split("\0") if name]


def changed_lines(base):
    """Map each changed file to its changed line numbers, or None for a whole new file."""
    changed, path = {}, None
    for line in git("diff", "--relative", "-U0", "--no-color", "--no-ext-diff", base, "--", "*.odin").split("\n"):
        if line.startswith("+++ "):
            path = line[6:].rstrip("\t") if line.startswith("+++ b/") else None
        elif line.startswith("@@") and path:
            first, _, count = re.search(r"\+(\d+)(,(\d+))?", line).groups()
            changed.setdefault(path, set()).update(range(int(first), int(first) + int(count or 1)))
    for path in git("ls-files", "-o", "--exclude-standard", "-z", "--", "*.odin").split("\0"):
        if path:
            changed[path] = None
    return changed


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--base")
    parser.add_argument("--strict", action="store_true")
    parser.add_argument("paths", nargs="*", default=["."])
    args = parser.parse_args()
    changed = changed_lines(args.base) if args.base else None
    files = set()
    for root in map(Path, args.paths):
        if not root.exists():
            parser.error(f"no such path: {root}")
        files.update([root] if root.is_file() else sources(root))
    count = scanned = 0
    for path in sorted(files):
        if SKIP & set(path.parts) or not path.is_file():
            continue
        if changed is not None and path.as_posix() not in changed:
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        scanned += 1
        test = path.name.endswith("_test.odin") or text.startswith("#+test")
        lines = None if changed is None else changed[path.as_posix()]
        for line, rule, message in scan(text, test, args.strict):
            if lines is None or line in lines:
                print(f"{path}:{line}: {rule}: {message}")
                count += 1
    print(f"odin safety: {scanned} files, {count} findings")
    return 1 if count else 0


if __name__ == "__main__":
    sys.exit(main())
