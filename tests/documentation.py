"""Check current status statements against the plan, parity matrix and workflow."""

import json
from pathlib import Path
import re
import tempfile
from typing import NamedTuple


class Facts(NamedTuple):
    open: frozenset = frozenset()
    done: frozenset = frozenset()
    linux: frozenset = frozenset()
    keychain: bool = False
    evidence: frozenset = frozenset()


PLAN = Path("impl-plans/active/odin-migration.md")
MATRIX = PLAN.with_name("odin-migration-parity.md")
WORKFLOW = Path(".github/workflows/verify.yml")
CLI = Path("tests/checks/cli.json")
GATE = "tests/parity/cli/differential_gate.py"
SPECS = Path("design-docs/specs")
DOCUMENTS = (Path("README.md"), Path("packaging/homebrew/README.md"),
             *(SPECS / name for name in ("architecture.md", "command.md", "notes.md")))

BOX = re.compile(r"^(\s*)- \[([ xX])\]\s+")
ENTRY = re.compile(r"^\*\*(A[1-9][0-9]?)(?: ·|,)")
ID = r"\b(?:A[1-9][0-9]?|[CDEFGTX][0-9]{2})\b"
EVIDENCE = r"\bI[1-9][0-9]*\b"


def plan_findings(text):
    iterations = {}
    iteration = 0
    entry = None
    boxes = []

    def finish():
        if entry is not None:
            if not boxes:
                raise ValueError(f"{entry} has no checkbox")
            iterations.setdefault(entry, {}).setdefault(iteration, []).append(all(boxes))
        boxes.clear()

    item = False
    for line in text.splitlines():
        box = BOX.match(line)
        content = line[box.end():] if box else line
        if (re.match(r"^#{1,6}\s", line) or content.startswith("**")
                or (item and box and not box[1])):
            finish()
            entry = None
        if line.startswith("## "):
            scope = re.match(r"## Iteration ([1-9][0-9]*) scope\b", line)
            iteration = int(scope[1]) if scope else 0
        if re.match(r"^\*\*A[0-9]", content):
            match = ENTRY.match(content)
            if not match:
                raise ValueError(f"invalid finding entry: {content}")
            entry, item = match[1], bool(box)
        if entry is not None and box:
            boxes.append(box[2].lower() == "x")
    finish()
    return {name: all(states[max(states)]) for name, states in iterations.items()}


def read_facts(root):
    plan = plan_findings((root / PLAN).read_text(encoding="utf-8"))
    matrix = (root / MATRIX).read_text(encoding="utf-8")
    heading = re.search(r"^## Evidence register\s*$", matrix, re.M)
    register = re.split(r"^#{1,2}\s", matrix[heading.end():], maxsplit=1, flags=re.M)[0] if heading else ""
    evidence = frozenset(re.findall(rf"^\|\s*({EVIDENCE})\s*\|", register, re.M))
    rows = dict(re.findall(rf"^\|\s*({ID})\s*\|.*\|\s*([PIVD])\s*\|\s*$", matrix, re.M))

    workflow = (root / WORKFLOW).read_text(encoding="utf-8")
    linux = re.search(r"^  linux:[^\S\n]*\n((?:^ {4,}[^\n]*\n?|^\s*\n)*)", workflow, re.M)
    tasks = frozenset(re.findall(r"^\s*-?\s*run: mise run (\S+)\s*$", linux[1], re.M)) if linux else frozenset()
    for name, source in (("plan findings", plan), ("matrix rows", rows),
                         ("Linux job tasks", tasks), ("evidence register", evidence)):
        if not source:
            raise ValueError(f"missing {name}")

    scripts = json.loads((root / CLI).read_text(encoding="utf-8"))["scripts"]
    registered = any(GATE in (script["argv"] if isinstance(script, dict) else script)
                     for script in scripts)
    keychain = registered and any(
        cross_binary_keychain(json.loads(path.read_text(encoding="utf-8")))
        for path in sorted((root / "tests/scenarios").rglob("*.json"))
    )
    return Facts(
        frozenset(name for name, closed in plan.items() if not closed)
        | frozenset(name for name, status in rows.items() if status in "PI"),
        frozenset(name for name, closed in plan.items() if closed)
        | frozenset(name for name, status in rows.items() if status in "VD"),
        tasks, keychain, evidence,
    )


def cross_binary_keychain(scenario):
    if scenario.get("keychain") is not True:
        return False
    unlocked = set()
    for step in scenario["steps"]:
        role = step.get("by")
        if role not in {"a", "b"}:
            continue
        args = step.get("args", [])
        if args[:1] == ["unlock"]:
            unlocked.add(role)
        if args[:1] == ["get"] and unlocked - {role}:
            return True
    return False


CODE = r"(?<!`)(`+)(?!`).+?(?<!`)\1(?!`)"
FENCE = re.compile(r"^\s*(?:>\s*)?(?:-\s+)?(`{3,}|~{3,})(.*)$")
BLOCK = re.compile(r"^\s*(?:#{1,6}\s|[-+*]\s|[0-9]+[.)]\s|\||>)")
LINK = re.compile(r"\[([^\[\]]+)\]\((?:[^()]|\([^()]*\))*\)")
PUNCTUATION = re.compile(r"[.!?][*_~]*(?=\s|$)")


def blocks(text):
    lines = []
    fence = ""
    for number, line in enumerate(text.splitlines(), 1):
        marker = FENCE.match(line)
        if fence:
            if marker and marker[1].startswith(fence) and not marker[2].strip():
                fence = ""
            continue
        if marker or not line.strip() or BLOCK.match(line):
            if lines:
                yield lines
                lines = []
        if marker:
            fence = marker[1]
        elif line.strip():
            lines.append((number, line.strip()))
    if lines:
        yield lines


def sentences(text):
    for block in blocks(text):
        lines = [(number, LINK.sub(r"\1", line)) for number, line in block]
        joined = " ".join(line for _, line in lines)
        numbers = [number for number, line in lines for _ in range(len(line) + 1)]
        # Preserve offsets while shielding punctuation inside code spans.
        masked = re.sub(CODE, lambda match: "#" * len(match[0]), joined)
        start = 0
        for end in [*(match.end() for match in PUNCTUATION.finditer(masked)), len(joined)]:
            while start < end and joined[start].isspace():
                start += 1
            if start < end:
                yield numbers[start], joined[start:end]
            start = end


IDS = rf"{ID}(?:\s*(?i:,\s*(?:and\s+)?|\b(?:and|to|through)\b|[-–—])\s*{ID})*"
RANGE = re.compile(r"\s*(?:\b(?:to|through)\b|[-–—])\s*", re.I)
CLOSING = r"close|closes|closed|resolve|resolves|resolved|complete|completes|completed"
CLOSED = re.compile(
    rf"(?i:\b(?:{CLOSING})\b)(?:\s+(?!and\b)[a-z]+){{0,5}}\s+({IDS})"
    rf"|({IDS})\s+(?i:(?:is|are)\s+(?:closed|complete|completed|resolved)\b)"
)
OPEN = re.compile(rf"({IDS})\s+(?i:(?:stay|stays|remain|remains|is|are)\s+open\b)")
WAITING = re.compile(
    r"\b(?:still need|still needs|await|awaits|awaiting|until|unverified|pending|"
    r"recorded under|remain open|remains open)\b", re.I,
)
HOSTED = re.compile(r"\bhosted\b.*\b(?:run|runs|job|jobs|CI)\b.*\b(?:passed|succeeded|verified)\b", re.I)
SKIPS = {
    "closed": r"\b(?:not|cannot|before|after|until|when|once|if|must|will)\b",
    "open": r"\bif\b",
    "linux_run": r"\b(?:close|closed|excluded|dropped)\b",
    "keychain": r"(?-i:\bLinux\b)",
    "hosted": r"\b(?:local|rehears\w*|not|no)\b",
}
RULES = ("closed", "open", "linux_run", "keychain", "linux_job", "hosted", "evidence")


def ids(text):
    matches = list(re.finditer(ID, text))
    for match in matches:
        yield match[0]
    for first, last in zip(matches, matches[1:]):
        if first[0][0] == last[0][0] and RANGE.fullmatch(text[first.end():last.start()]):
            begin, end = int(first[0][1:]), int(last[0][1:])
            width = 1 if first[0][0] == "A" else 2
            for number in range(min(begin, end) + 1, max(begin, end)):
                yield f"{first[0][0]}{number:0{width}d}"


def rule_problems(sentence, prose, facts):
    closed = {name for match in CLOSED.finditer(prose) for name in ids(match[1] or match[2])}
    opened = {name for match in OPEN.finditer(prose) for name in ids(match[1])}
    if closed & facts.open:
        yield "closed", f"open IDs claimed closed: {', '.join(sorted(closed & facts.open))}"
    if opened & facts.done:
        yield "open", f"done IDs claimed open: {', '.join(sorted(opened & facts.done))}"
    if WAITING.search(prose):
        if re.search(r"\bLinux\b", prose) and re.search(
                r"\b(?:native|runtime|run|runs|execution|store)\b", prose, re.I):
            yield "linux_run", "native Linux execution was excluded by decision"
        if facts.keychain and re.search(r"\b(?:keychain|cross-binary)\b", prose, re.I):
            yield "keychain", "live keychain and cross-binary scenarios are registered"
    if re.search(r"\bLinux job\b", prose):
        tasks = set()
        for span in re.finditer(CODE, sentence):
            task = re.fullmatch(r"mise run (\S+)|([\w-]+(?::[\w-]+)+)", span[0].strip("`"))
            if task:
                tasks.add(task[1] or task[2])
        if tasks - facts.linux:
            yield "linux_job", f"Linux job does not run: {', '.join(sorted(tasks - facts.linux))}"
    if "D06" in facts.open and HOSTED.search(prose):
        yield "hosted", "the first hosted run is still open (D06)"
    unknown = set(re.findall(EVIDENCE, prose)) - facts.evidence
    if unknown:
        yield "evidence", f"unknown evidence IDs: {', '.join(sorted(unknown))}"


def claims(text, facts, *, omit_rule=None, omit_skip=None, remove_code=True):
    for line, sentence in sentences(text):
        prose = re.sub(CODE, "``", sentence) if remove_code else sentence
        for rule, problem in rule_problems(sentence, prose, facts):
            skip = SKIPS.get(rule)
            if rule != omit_rule and (not skip or rule == omit_skip or not re.search(skip, prose, re.I)):
                yield line, problem


def findings(root):
    facts = read_facts(root)
    paths = [*(root / path for path in DOCUMENTS), *(root / SPECS).glob("design-odin-*.md")]
    for path in sorted(paths):
        for line, problem in claims(path.read_text(encoding="utf-8"), facts):
            yield f"{path.relative_to(root)}:{line}: {problem}"


def self_test(directory):
    examples = []
    for path in sorted(directory.glob("*.txt")):
        header, text = path.read_text(encoding="utf-8").split("\n", 1)
        values = json.loads(header)
        facts = Facts(**{key: value if key == "keychain" else frozenset(value)
                         for key, value in values.items()})
        bad = path.name.startswith("bad_")
        examples.append((path, text, facts, bad))
        if bool(list(claims(text, facts))) != bad:
            yield f"{path}: expected a status violation={bad}"

    def disagrees(options):
        return any(bool(list(claims(text, facts, **options))) != bad
                   for _, text, facts, bad in examples)

    mutations = [*({"omit_rule": rule} for rule in RULES),
                 *({"omit_skip": rule} for rule in SKIPS), {"remove_code": False}]
    for options in mutations:
        if not disagrees(options):
            yield f"status self-test: examples did not catch {options}"

    for verb in CLOSING.split("|"):
        if not list(claims(f"The work {verb} X23.", Facts(open=frozenset({"X23"})))):
            yield f"status self-test: closing verb {verb!r}"
    for form in ("closed", "complete", "completed", "resolved"):
        for verb in ("is", "are"):
            if not list(claims(f"A4 {verb} {form}.", Facts(open=frozenset({"A4"})))):
                yield f"status self-test: closing phrase {verb} {form}"
    for verb in ("stay", "stays", "remain", "remains", "is", "are"):
        if not list(claims(f"X23 {verb} open.", Facts(done=frozenset({"X23"})))):
            yield f"status self-test: opening verb {verb!r}"
    for word in ("still need", "still needs", "await", "awaits", "awaiting", "until",
                 "unverified", "pending", "recorded under", "remain open", "remains open"):
        if not list(claims(f"Linux execution {word} verification.", Facts())):
            yield f"status self-test: waiting phrase {word!r}"
    for separator in (" to ", " THROUGH ", "-", "–", "—"):
        if not list(claims(f"Closes A1{separator}A7.", Facts(open=frozenset({"A4"})))):
            yield f"status self-test: range separator {separator!r}"
    wrapped = "# History\n\nCompleted [work](elsewhere.md)\n  on A4.\n\nPassed (I999)."
    if [line for line, _ in claims(wrapped, Facts(open=frozenset({"A4"})))] != [3, 6]:
        yield "status self-test: sentence line numbers changed across wraps or links"

    scope = "## Iteration 3 scope\n"
    older = "## Iteration 2 scope\n"
    log = "## Progress log\n### Audit\n"
    for text, expected in (
        (older + "**A1 · old**\n- [x] work", {"A1": True}),
        (older + "**A1 · old**\n- [x] work\n- [ ] more", {"A1": False}),
        (scope + "- [x] **A3 · current**\n" + older + "**A3 · old**\n- [ ] work\n"
         + log + "- [ ] **A3, audit**", {"A3": True}),
        (scope + "- [ ] **A3 · current**\n" + older + "**A3 · old**\n- [x] work\n"
         + log + "- [x] **A3, audit**", {"A3": False}),
        (scope + "- [x] **A3 · current**\n- [ ] **X16 timing.**", {"A3": True}),
        (scope + "- [x] **A3 · current**\n  - [ ] nested", {"A3": False}),
        (scope + "- [x] **A3 · current**\n- [ ] other work", {"A3": True}),
        (scope + "- [x] **A3 · current**\n- [ ] **A3, another entry**", {"A3": False}),
        (older + "**A1 · old**\n- [x] work\n**Shared**\n- [ ] more", {"A1": True}),
        (log + "- [ ] **A12, audit**", {"A12": False}),
        ("**A1, audit**\n- [x] work", {"A1": True}),
    ):
        matched = plan_findings(text)
        if matched != expected:
            yield f"status self-test: plan {text!r} returned {matched}, expected {expected}"
    for invalid in ("- [ ] **A3:", "**A3 and A4**", "**A1 · no box"):
        try:
            plan_findings(invalid)
        except ValueError:
            continue
        yield f"status self-test: accepted invalid plan {invalid!r}"

    yield from facts_self_test()


def facts_self_test():
    with tempfile.TemporaryDirectory(prefix="status-") as tmp:
        root = Path(tmp)
        case = Path("tests/scenarios/admin/sessions.json")
        files = {
            PLAN: "## Iteration 3 scope\n- [x] **A1 · done**\n- [ ] **A2, open**\n",
            MATRIX: "| D06 | hosted | I |\n| X23 | store | P |\n| D03 | Linux | D |\n"
                    "| X25 | timings | V |\n## Evidence register\n| P1 | plan |\n"
                    "| I1 | first |\n| I166 | latest |\n## Other\n| I999 | ignored |\n",
            WORKFLOW: "jobs:\n  macos:\n    - run: mise run test\n"
                      "  linux:\n    - run: mise run vet\n  archives:\n"
                      "    - run: mise run helper:prepare\n",
            CLI: json.dumps({"scripts": [{"argv": ["python", GATE]}]}),
            case: json.dumps({"keychain": True, "steps": [
                {"by": "a", "args": ["unlock"]}, {"by": "b", "args": ["get", "NAME"]},
            ]}),
        }
        for path, text in files.items():
            (root / path).parent.mkdir(parents=True, exist_ok=True)
            (root / path).write_text(text, encoding="utf-8")
        expected = Facts(frozenset({"A2", "D06", "X23"}), frozenset({"A1", "D03", "X25"}),
                         frozenset({"vet"}), True, frozenset({"I1", "I166"}))
        if read_facts(root) != expected:
            yield "status self-test: fact sources disagree with expected facts"

        job_sentence = "The Linux job runs `test:parity`."
        (root / WORKFLOW).write_text(files[WORKFLOW].replace("mise run vet", "mise run test:parity"))
        if list(claims(job_sentence, read_facts(root))):
            yield "status self-test: changing the Linux job did not change the claim"
        (root / case).write_text(files[case].replace('"keychain": true, ', ""))
        if list(claims("Keychain operations await the command scenarios.", read_facts(root))):
            yield "status self-test: removing the keychain field did not change the claim"
        for path, invalid in (
            (PLAN, "## Empty\n"),
            (MATRIX, "## Evidence register\n| I1 | first |\n"),
            (MATRIX, files[MATRIX].split("## Evidence register")[0]
             + "## Evidence register\n| P1 | plan |\n"),
            (WORKFLOW, files[WORKFLOW].replace("  linux:", "  renamed:")),
        ):
            (root / path).write_text(invalid, encoding="utf-8")
            try:
                read_facts(root)
            except ValueError:
                pass
            else:
                yield f"status self-test: accepted invalid source {path}"
            finally:
                (root / path).write_text(files[path], encoding="utf-8")
