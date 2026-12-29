"""Inventory licence texts for the helper's normal dependency graph."""
from pathlib import Path
import re
import tempfile


ALLOWED = frozenset({
    "MIT", "MIT-0", "Apache-2.0", "Apache-2.0 WITH LLVM-exception",
    "BSD-2-Clause", "BSD-3-Clause", "ISC", "Zlib", "BSL-1.0", "Unicode-3.0",
    "CC0-1.0", "CDLA-Permissive-2.0", "Unlicense",
})
PREFIXES = ("license", "licence", "copying", "notice", "copyright", "unlicense")
# These published crates omit the licence files from their archives.
# Each declaration was checked in Cargo.toml from the corresponding archive.
NO_TEXT = {
    ("block2", "0.6.2"): "MIT",
    ("dispatch2", "0.3.1"): "Zlib OR Apache-2.0 OR MIT",
    ("enum-assoc", "1.5.0"): "MIT OR Apache-2.0",
    ("iroh-base", "1.7.0"): "MIT OR Apache-2.0",
    ("iroh-dns", "1.7.0"): "MIT OR Apache-2.0",
    ("iroh-metrics-derive", "1.0.1"): "MIT OR Apache-2.0",
    ("n0-error-macros", "1.0.3"): "MIT OR Apache-2.0",
    ("netwatch", "0.20.3"): "MIT OR Apache-2.0",
    ("objc2", "0.6.5"): "MIT",
    ("objc2-core-foundation", "0.3.2"): "Zlib OR Apache-2.0 OR MIT",
    ("objc2-encode", "4.1.0"): "MIT",
    ("objc2-system-configuration", "0.3.2"): "Zlib OR Apache-2.0 OR MIT",
}
# These exact manifests use Cargo's legacy slash spelling for SPDX OR.
LEGACY = {
    ("curve25519-dalek-derive", "0.1.1", "MIT/Apache-2.0"): "MIT OR Apache-2.0",
    ("fnv", "1.0.7", "Apache-2.0 / MIT"): "Apache-2.0 OR MIT",
}
TOKEN = re.compile(r"\s*([A-Za-z0-9][A-Za-z0-9.+-]*|[()])")


def allowed(expression):
    """Read the SPDX expression with WITH, AND and OR precedence."""
    if not expression:
        return False
    tokens = []
    pos = 0
    expression = expression.strip()
    while pos < len(expression):
        match = TOKEN.match(expression, pos)
        if not match:
            return False
        tokens.append(match[1])
        pos = match.end()
    tokens.reverse()

    def consume(value):
        if tokens and tokens[-1] == value:
            tokens.pop()
            return True
        return False

    def identifier():
        value = tokens.pop()
        if value in {"(", ")", "AND", "OR", "WITH"}:
            raise ValueError
        return value

    def term():
        if consume("("):
            value = disjunction()
            if not consume(")"):
                raise ValueError
            return value
        name = identifier()
        if consume("WITH"):
            name += " WITH " + identifier()
        return name in ALLOWED

    def conjunction():
        value = term()
        while consume("AND"):
            right = term()
            value = value and right
        return value

    def disjunction():
        value = conjunction()
        while consume("OR"):
            right = conjunction()
            value = value or right
        return value

    try:
        result = disjunction()
        return result and not tokens
    except (IndexError, ValueError, RecursionError):
        return False


def linked_packages(metadata):
    packages = {}
    for document in metadata:
        resolved = document["resolve"]
        root = resolved["root"]
        nodes = {node["id"]: node for node in resolved["nodes"]}
        manifests = {pkg["id"]: pkg for pkg in document["packages"]}
        visited = {root}
        pending = [root]
        while pending:
            current = pending.pop()
            for dep in nodes[current]["deps"]:
                pkg_id = dep["pkg"]
                if pkg_id in visited or not any(kind["kind"] is None for kind in dep["dep_kinds"]):
                    continue
                visited.add(pkg_id)
                pending.append(pkg_id)
                pkg = manifests[pkg_id]
                key = (pkg["name"], pkg["version"])
                if key in packages and packages[key]["id"] != pkg_id:
                    raise ValueError(f"Two sources for licence inventory entry {' '.join(key)}")
                packages[key] = pkg
    return packages


def licence_files(pkg):
    root = Path(pkg["manifest_path"]).parent
    paths = sorted(
        file for file in root.rglob("*")
        if file.is_file() and file.name.casefold().startswith(PREFIXES)
    )
    for file in paths:
        if not file.resolve().is_relative_to(root.resolve()):
            raise ValueError(f"Licence file leaves the crate: {file.name}")
        yield file.relative_to(root).as_posix(), file.read_bytes()


def render(metadata, musl, no_text=None, production=None):
    if no_text is None:
        no_text = NO_TEXT
    linked = linked_packages(metadata)
    if production is not None:
        missing = production - linked.keys()
        if missing:
            raise ValueError("No metadata for linked crates: " + ", ".join(" ".join(key) for key in sorted(missing)))
        linked = {key: linked[key] for key in production}
    rows, texts, used = [], {}, set()
    for (name, version), pkg in sorted(linked.items()):
        label = f"{name} {version}"
        expr = pkg.get("license")
        if not allowed(LEGACY.get((name, version, expr), expr)):
            raise ValueError(f"Unapproved licence expression for {label}: {expr}")
        rows.append(f"{label}  {expr}")
        files = list(licence_files(pkg))
        if not files:
            key = (name, version)
            if no_text.get(key) != expr:
                raise ValueError(f"No licence text for {label}")
            used.add(key)
            rows.append(f"  Declaration in the published Cargo.toml at https://crates.io/crates/{name}/{version}")
        for filename, content in files:
            number = texts.setdefault(content, len(texts) + 1)
            rows.append(f"  {filename} [text {number}]")
    unused = sorted(set(no_text) - used)
    if unused:
        raise ValueError("Unused NO_TEXT rows: " + ", ".join(" ".join(key) for key in unused))

    contents = ["Third-party licences for kinko-iroh\n\n".encode(), "\n".join(rows).encode(), b"\n"]
    for content, number in texts.items():
        contents.extend([f"\n--- text {number} ---\n".encode(), content, b"\n"])
    contents.extend([b"\n--- musl COPYRIGHT ---\n", musl, b"\n"])
    return b"".join(contents)


def write_notices(metadata, sysroot, zig_lib, output, production=None):
    musl = (zig_lib / "libc/musl/COPYRIGHT").read_bytes()
    third_party = render(metadata, musl, production=production)
    rust_library = (sysroot / "share/doc/rust/COPYRIGHT-library.html").read_bytes()
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".helper-notices-", dir=output) as temporary:
        stage = Path(temporary)
        files = {
            "THIRD_PARTY_LICENSES": third_party,
            "RUST_LIBRARY_LICENSES.html": rust_library,
        }
        for filename, content in files.items():
            (stage / filename).write_bytes(content)
        for filename in files:
            (stage / filename).replace(output / filename)
