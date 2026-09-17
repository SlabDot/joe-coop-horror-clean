#!/usr/bin/env python3
"""Cross-module API check for the previewer.

luau-lsp without Roblox definitions can only tell us a file parses. It cannot tell us that
Panels/StagePanel.luau calls Placement.setFootprint() when Placement never exported it — and
that is exactly the failure mode when several authors write against a written contract
instead of against each other's code. A missing method here is a runtime "attempt to call a
nil value" the moment the author clicks the button.

So: resolve every `local Alias = require(<path>)`, collect every `function Module.name`
exported by each module, and flag `Alias.name(` call sites with no matching export.

Usage: python tools/AttractionPreviewer/apicheck.py
"""
import re
import sys
from pathlib import Path

SRC = Path(__file__).parent / "src"

# `function Foo.bar(` and `Foo.bar = function(` both count as exports, as does a key in a
# returned table literal (`bar = function(`), which some modules use for their controllers.
EXPORT_RE = re.compile(r"^\s*function\s+([A-Za-z_]\w*)\.([A-Za-z_]\w*)\s*\(", re.M)
ASSIGN_RE = re.compile(r"^\s*([A-Za-z_]\w*)\.([A-Za-z_]\w*)\s*=\s*function\s*\(", re.M)
# Fields assigned as plain data on the module table (Theme.COL = {...}, State.loop = false).
FIELD_RE = re.compile(r"^\s*([A-Za-z_]\w*)\.([A-Za-z_]\w*)\s*=", re.M)
REQUIRE_RE = re.compile(r"local\s+([A-Za-z_]\w*)\s*=\s*require\(([^)]+)\)")
RETURN_RE = re.compile(r"^\s*return\s+([A-Za-z_]\w*)\s*$", re.M)


BLOCK_COMMENT_RE = re.compile(r"--\[(=*)\[.*?\]\1\]", re.S)
LINE_COMMENT_RE = re.compile(r"--[^\n]*")
STRING_RE = re.compile(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'')


def strip_noise(text: str) -> str:
    """Blank out comments and string literals, preserving line numbers.

    Without this the checker trips over prose: the header comments talk about
    `ReplicatedStorage.Assets.Attractions`, which looks exactly like a call to an
    `Assets` module that has no `Attractions` member.
    """

    def blank(m):
        return re.sub(r"[^\n]", " ", m.group(0))

    # Order matters: comments first, strings last. Doing strings first lets an apostrophe in
    # ordinary prose ("doesn't", "author's") open a bogus string literal that runs to the next
    # apostrophe several lines away, blanking real code and hiding genuine exports.
    text = BLOCK_COMMENT_RE.sub(blank, text)
    text = LINE_COMMENT_RE.sub(blank, text)
    text = STRING_RE.sub(blank, text)
    return text


def module_files():
    return sorted(SRC.rglob("*.luau"))


def module_key(path: Path) -> str:
    """The name a require() resolves to: the file stem, or the folder for init scripts."""
    if path.name.startswith("init."):
        return path.parent.name
    return path.stem


def exports(text: str, modname: str) -> set:
    out = set()
    for rx in (EXPORT_RE, ASSIGN_RE, FIELD_RE):
        for m in rx.finditer(text):
            if m.group(1) == modname:
                out.add(m.group(2))
    return out


def main() -> int:
    files = module_files()

    # Each module's public surface, keyed by the name a requirer would bind it to.
    surface, localname = {}, {}
    for f in files:
        text = strip_noise(f.read_text(encoding="utf-8", errors="replace"))
        ret = RETURN_RE.findall(text)
        # The local table a module returns is usually named after the file, but not always.
        name = ret[-1] if ret else f.stem
        localname[module_key(f)] = name
        surface[module_key(f)] = exports(text, name)

    problems = []
    for f in files:
        text = strip_noise(f.read_text(encoding="utf-8", errors="replace"))
        # alias -> module key, e.g. `local Placement = require(Modules.Placement)`
        aliases = {}
        for m in REQUIRE_RE.finditer(text):
            alias, target = m.group(1), m.group(2)
            key = target.strip().split(".")[-1].strip()
            if key in surface:
                aliases[alias] = key
            elif target.strip().startswith(("script", "Modules")):
                # A require pointing at a module that does not exist on disk. Silently
                # skipping these is how a file deleted underneath us (Argon's two-way sync
                # has done exactly that) passed every check and only failed at plugin load.
                line = text[: m.start()].count("\n") + 1
                problems.append(
                    f"{f.relative_to(SRC.parent)}:{line}: require({target.strip()}) "
                    f"-> no module named '{key}' exists"
                )

        for alias, key in aliases.items():
            for m in re.finditer(rf"\b{alias}\.([A-Za-z_]\w*)", text):
                member = m.group(1)
                if member not in surface[key]:
                    line = text[: m.start()].count("\n") + 1
                    problems.append(
                        f"{f.relative_to(SRC.parent)}:{line}: {alias}.{member} "
                        f"-> {key} exports no '{member}'"
                    )

    if problems:
        # Dedupe: the same bad call repeated in a file is one bug, not five.
        seen, uniq = set(), []
        for p in problems:
            k = p.split(": ", 1)[1]
            if k not in seen:
                seen.add(k)
                uniq.append(p)
        print("\n".join(uniq))
        print(f"\n=== FAIL: {len(uniq)} unresolved cross-module reference(s) ===")
        return 1

    print(f"=== OK: all cross-module references resolve ({len(files)} files) ===")
    return 0


if __name__ == "__main__":
    sys.exit(main())
