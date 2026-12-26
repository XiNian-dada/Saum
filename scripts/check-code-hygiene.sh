#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

MODE="${1:-}"
if [[ $# -gt 1 || ( -n "$MODE" && "$MODE" != "--fast" ) ]]; then
  printf 'Usage: %s [--fast]\n' "$0" >&2
  exit 2
fi

python3 - "$ROOT" <<'PY'
import json
import ast
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(sys.argv[1])
BASELINE_PATH = ROOT / "scripts/code-hygiene-baseline.json"

SAUM_SMC_ALLOWED_IMPORTS = {"CryptoKit", "Darwin", "Dispatch", "Foundation", "IOKit", "Security", "os"}
SAUM_CORE_FORBIDDEN_IMPORTS = {"SwiftUI", "ServiceManagement"}
SAUM_CORE_APPKIT_ALLOWLIST = {"Sources/SaumCore/SystemActions.swift"}
PRINT_ALLOWLIST = {
    "Sources/saum-smc/main.swift",
    "Sources/Saum/Benchmark/UIBenchmarkRunner.swift",
    "Sources/Saum/AirPodsGPUFrameBenchmark.swift",
}

DEFAULT_FILE_LINE_LIMIT = 750
HARD_FILE_LINE_LIMIT = 1000
MAX_LINE_LENGTH = 200

TOKEN_START_RE = re.compile(r'//|/\*|#+"|"')
MARKER_RE = re.compile(r"\b(TODO|FIXME|HACK|XXX)\b")
IMPORT_RE = re.compile(
    r"^\s*(?:(?:public|package|internal|fileprivate|private|"
    r"@(?:testable|preconcurrency|_exported|_implementationOnly))\s+)*import\s+"
    r"(?:(?:class|struct|enum|protocol|func|var|typealias)\s+)?(\w+)"
)
DEBUG_CALL_RE = re.compile(r"\b(NSLog|debugPrint)\s*\(")
PRINT_CALL_RE = re.compile(r"\bprint\s*\(")
FATAL_ERROR_RE = re.compile(r"\bfatalError\s*\(")
INIT_CODER_DECL_RE = re.compile(r"\binit\??\s*\(\s*coder\s*:")
INIT_CODER_FATAL_RE = re.compile(
    r'\bfatalError\s*\(\s*"init\(coder:\) has not been implemented"\s*\)'
)
UNCHECKED_SENDABLE_RE = re.compile(r"@unchecked\s+Sendable")
NONISOLATED_UNSAFE_RE = re.compile(r"\bnonisolated\s*\(\s*unsafe\s*\)")

DESIGN_TOKEN_SOURCES = {
    "Sources/Saum/DesignTokens.swift",
    "Sources/Saum/DesignSystem.swift",
}
DESIGN_RATCHET_RULES: list[tuple[str, re.Pattern[str]]] = [
    ("font_size_literal", re.compile(r"\.system\(\s*size:\s*[0-9]")),
    ("font_size_fractional", re.compile(r"\.system\(\s*size:\s*\d+\.\d")),
    ("font_size_below_10", re.compile(r"\.system\(\s*size:\s*[0-9](?:\.\d+)?\s*[,)]")),
    ("font_weight_forbidden", re.compile(r"\bweight:\s*\.(heavy|black|light|thin|ultraLight)\b")),
    ("padding_fractional", re.compile(r"\.padding\(\s*(?:\.\w+\s*,\s*)?[0-9]+\.[0-9]+\s*\)")),
    ("inline_spring", re.compile(r"\.spring\(")),
    ("inline_easing", re.compile(r"\.(easeOut|easeInOut|easeIn|linear)\s*\(")),
    ("blur_effect", re.compile(r"\.blur\(\s*radius:")),
    ("glow_shadow", re.compile(r"\.shadow\(\s*color:[^)]*opacity\(\s*0\.[4-9]")),
    ("minimum_scale_factor", re.compile(r"\.minimumScaleFactor\(")),
]
ROUNDED_RECT_RE = re.compile(r"RoundedRectangle\(\s*cornerRadius:")
STATIC_LET_DECL_RE = re.compile(r"^\s*static\s+let\s+([A-Za-z0-9_]+)\b")

errors: list[str] = []
hints: list[str] = []


def fail(kind: str, path: str, line: int, why: str) -> None:
    errors.append(f"[FAIL] {kind}: {path}:{line}: {why}")


def hint(path: str, why: str) -> None:
    hints.append(f"[HINT] {path}: {why}")


def blank_non_newlines(segment: str) -> str:
    return re.sub(r"[^\n]", " ", segment)


def scrub_swift_source(text: str) -> tuple[str, list[tuple[int, str]]]:
    """Replace comments and string literals with spaces while preserving line numbers.

    Returns (scrubbed_code, comment_marker_hits).
    """
    out = list(text)
    comment_hits: list[tuple[int, str]] = []
    cursor = 0
    length = len(text)

    while True:
        match = TOKEN_START_RE.search(text, cursor)
        if not match:
            break
        start = match.start()
        token = match.group()

        if token == "//":
            end = text.find("\n", start)
            if end < 0:
                end = length
            for marker in MARKER_RE.finditer(text, start, end):
                line_no = text.count("\n", 0, marker.start()) + 1
                comment_hits.append((line_no, marker.group(1)))
        elif token == "/*":
            depth = 1
            pos = start + 2
            while depth > 0 and pos < length:
                opening = text.find("/*", pos)
                closing = text.find("*/", pos)
                if closing < 0:
                    pos = length
                    break
                if 0 <= opening < closing:
                    depth += 1
                    pos = opening + 2
                else:
                    depth -= 1
                    pos = closing + 2
            end = pos
            for marker in MARKER_RE.finditer(text, start, end):
                line_no = text.count("\n", 0, marker.start()) + 1
                comment_hits.append((line_no, marker.group(1)))
        else:
            def string_end(begin: int, opening: str) -> int:
                hashes = len(opening) - 1
                quote = begin + hashes
                width = 3 if text.startswith('"""', quote) else 1
                closing = ('"' * width) + ('#' * hashes)
                escape = "\\" + ('#' * hashes)
                pos = quote + width
                while pos < length:
                    if text.startswith(escape, pos):
                        pos += len(escape)
                        if pos < length and text[pos] == "(":
                            depth = 1
                            pos += 1
                            while pos < length and depth:
                                nested = TOKEN_START_RE.match(text, pos)
                                if nested and nested.group() == "//":
                                    newline = text.find("\n", pos)
                                    pos = length if newline < 0 else newline
                                elif nested and nested.group() == "/*":
                                    comment_depth = 1
                                    pos += 2
                                    while pos < length and comment_depth:
                                        if text.startswith("/*", pos):
                                            comment_depth += 1
                                            pos += 2
                                        elif text.startswith("*/", pos):
                                            comment_depth -= 1
                                            pos += 2
                                        else:
                                            pos += 1
                                elif nested:
                                    pos = string_end(pos, nested.group())
                                else:
                                    if text[pos] == "(":
                                        depth += 1
                                    elif text[pos] == ")":
                                        depth -= 1
                                    pos += 1
                        else:
                            pos += 1
                    elif text.startswith(closing, pos):
                        return pos + len(closing)
                    else:
                        pos += 1
                return length

            end = string_end(start, token)

        if end <= start:
            end = start + 1
        out[start:end] = blank_non_newlines(text[start:end])
        cursor = end

    return "".join(out), comment_hits


def check_ratchet(
    baseline: dict,
    key: str,
    actual: int,
    rel: str,
    detail: str = "",
    line: int = 1,
) -> None:
    limits = baseline.get(key, {})
    if rel not in limits:
        if actual > 0:
            suffix = f" ({detail})" if detail else ""
            fail(
                "ratchet",
                rel,
                line,
                f"{key} has {actual}{suffix}; file is not listed in baseline (new debt forbidden)",
            )
        return

    limit = limits[rel]
    if actual > limit:
        suffix = f" ({detail})" if detail else ""
        fail(
            "ratchet",
            rel,
            line,
            f"{key} count {actual} exceeds baseline {limit}{suffix}",
        )
    elif actual < limit:
        hint(rel, f"{key} is {actual}, below baseline {limit}; consider tightening")


def is_init_coder_stub(rawlines: list[str], line_no: int) -> bool:
    original = rawlines[line_no - 1] if line_no <= len(rawlines) else ""
    if not INIT_CODER_FATAL_RE.search(original):
        return False
    window_start = max(0, line_no - 3)
    context = "\n".join(rawlines[window_start:line_no])
    return bool(INIT_CODER_DECL_RE.search(context))


try:
    baseline = json.loads(BASELINE_PATH.read_text())
except Exception as exc:
    print(
        f"[FAIL] baseline: scripts/code-hygiene-baseline.json:1: cannot read valid JSON: {exc}",
        file=sys.stderr,
    )
    sys.exit(1)

swift_files = sorted(
    path
    for base_dir in ("Sources", "Tests")
    for path in (ROOT / base_dir).rglob("*.swift")
)
seen_swift_rel = {path.relative_to(ROOT).as_posix() for path in swift_files}

# Warn if any baseline file entry no longer exists on disk.
for ratchet_key in (
    "file_line_ratchet",
    "unchecked_sendable",
    "nonisolated_unsafe",
    "semicolon_lines",
    "long_lines",
    "font_size_literal",
    "font_size_fractional",
    "font_size_below_10",
    "font_weight_forbidden",
    "rounded_rect_not_continuous",
    "padding_fractional",
    "inline_spring",
    "inline_easing",
    "blur_effect",
    "glow_shadow",
    "minimum_scale_factor",
):
    for rel in sorted(baseline.get(ratchet_key, {})):
        if rel not in seen_swift_rel:
            hint(rel, f"listed in {ratchet_key} but file no longer exists; consider removing")

for path in swift_files:
    rel = path.relative_to(ROOT).as_posix()
    raw = path.read_text(errors="replace")
    clean, comment_hits = scrub_swift_source(raw)
    clean_lines = clean.splitlines()
    raw_lines = raw.splitlines()

    # 1. Debug/placeholder/fatalError checks
    for i, line in enumerate(clean_lines, 1):
        for m in MARKER_RE.finditer(line):
            fail("placeholder", rel, i, f"{m.group(1)} marker is forbidden")
        for m in DEBUG_CALL_RE.finditer(line):
            fail("debug-output", rel, i, f"{m.group(1)}(...) is forbidden")
        if rel.startswith("Sources/") and rel not in PRINT_ALLOWLIST:
            if PRINT_CALL_RE.search(line):
                fail("debug-output", rel, i, "print(...) is not allowed in this source file")
        for _ in FATAL_ERROR_RE.finditer(line):
            if not is_init_coder_stub(raw_lines, i):
                fail(
                    "fatal-error",
                    rel,
                    i,
                    'fatalError(...) is only allowed inside a standard init?(coder:) stub',
                )
    for marker_line, marker in comment_hits:
        fail("placeholder", rel, marker_line, f"{marker} comment marker is forbidden")

    # 2. Module boundary checks
    if rel.startswith("Sources/saum-smc/"):
        for i, line in enumerate(clean_lines, 1):
            m = IMPORT_RE.match(line)
            if m and m.group(1) not in SAUM_SMC_ALLOWED_IMPORTS | {"SaumSMC"}:
                fail("module-boundary", rel, i, f"import {m.group(1)} is forbidden in saum-smc")
    elif rel.startswith("Sources/SaumSMC/"):
        for i, line in enumerate(clean_lines, 1):
            m = IMPORT_RE.match(line)
            if m and m.group(1) not in SAUM_SMC_ALLOWED_IMPORTS:
                fail("module-boundary", rel, i, f"import {m.group(1)} is forbidden in SaumSMC")
    elif rel.startswith("Sources/SaumCore/"):
        for i, line in enumerate(clean_lines, 1):
            m = IMPORT_RE.match(line)
            if not m:
                continue
            mod = m.group(1)
            if mod in SAUM_CORE_FORBIDDEN_IMPORTS:
                fail("module-boundary", rel, i, f"import {mod} is forbidden in SaumCore")
            if mod == "AppKit" and rel not in SAUM_CORE_APPKIT_ALLOWLIST:
                fail("module-boundary", rel, i, "import AppKit is not in the SaumCore allowlist")
    elif rel.startswith("Sources/Saum/"):
        for i, line in enumerate(clean_lines, 1):
            m = IMPORT_RE.match(line)
            if m and m.group(1) == "SaumSMC":
                fail(
                    "module-boundary",
                    rel,
                    i,
                    "import SaumSMC is forbidden in Saum (route through SaumCore)",
                )

    # 3. Concurrency escape-hatch ratchets
    unchecked_lines = [
        i for i, line in enumerate(clean_lines, 1) if UNCHECKED_SENDABLE_RE.search(line)
    ]
    unchecked_count = sum(len(UNCHECKED_SENDABLE_RE.findall(line)) for line in clean_lines)
    check_ratchet(
        baseline,
        "unchecked_sendable",
        unchecked_count,
        rel,
        detail=f"lines {unchecked_lines[:5]}" if unchecked_lines else "",
        line=unchecked_lines[0] if unchecked_lines else 1,
    )

    nonisolated_lines = [
        i for i, line in enumerate(clean_lines, 1) if NONISOLATED_UNSAFE_RE.search(line)
    ]
    nonisolated_count = sum(len(NONISOLATED_UNSAFE_RE.findall(line)) for line in clean_lines)
    check_ratchet(
        baseline,
        "nonisolated_unsafe",
        nonisolated_count,
        rel,
        detail=f"lines {nonisolated_lines[:5]}" if nonisolated_lines else "",
        line=nonisolated_lines[0] if nonisolated_lines else 1,
    )

    # 4. File-length ceiling & ratchet
    line_count = len(raw_lines)
    if line_count > HARD_FILE_LINE_LIMIT:
        fail(
            "file-length",
            rel,
            HARD_FILE_LINE_LIMIT + 1,
            f"{line_count} lines exceeds hard limit {HARD_FILE_LINE_LIMIT}",
        )
    if line_count > DEFAULT_FILE_LINE_LIMIT:
        check_ratchet(baseline, "file_line_ratchet", line_count, rel, line=line_count)
    elif rel in baseline.get("file_line_ratchet", {}):
        hint(
            rel,
            f"line count is {line_count} (<= {DEFAULT_FILE_LINE_LIMIT}); "
            f"remove from file_line_ratchet (was {baseline['file_line_ratchet'][rel]})",
        )

    # 5. Semicolon & line-length ratchets (per-file count, immune to line-number shifts)
    semi_lines = [i for i, line in enumerate(clean_lines, 1) if ";" in line]
    check_ratchet(
        baseline,
        "semicolon_lines",
        len(semi_lines),
        rel,
        detail=f"lines {semi_lines[:8]}" if semi_lines else "",
        line=semi_lines[0] if semi_lines else 1,
    )

    long_lines = [i for i, line in enumerate(raw_lines, 1) if len(line) > MAX_LINE_LENGTH]
    check_ratchet(
        baseline,
        "long_lines",
        len(long_lines),
        rel,
        detail=f"lines {long_lines[:8]}" if long_lines else "",
        line=long_lines[0] if long_lines else 1,
    )

    # 5b. Apple Design regression ratchets (Sources/Saum excluding Benchmark and token definitions)
    if (
        rel.startswith("Sources/Saum/")
        and not rel.startswith("Sources/Saum/Benchmark/")
        and rel not in DESIGN_TOKEN_SOURCES
    ):
        for key, pattern in DESIGN_RATCHET_RULES:
            hits = [i for i, line in enumerate(clean_lines, 1) if pattern.search(line)]
            check_ratchet(
                baseline,
                key,
                len(hits),
                rel,
                detail=f"lines {hits[:8]}" if hits else "",
                line=hits[0] if hits else 1,
            )
        non_continuous = [
            i
            for i, line in enumerate(clean_lines, 1)
            if ROUNDED_RECT_RE.search(line) and "continuous" not in line
        ]
        check_ratchet(
            baseline,
            "rounded_rect_not_continuous",
            len(non_continuous),
            rel,
            detail=f"lines {non_continuous[:8]}" if non_continuous else "",
            line=non_continuous[0] if non_continuous else 1,
        )

# 5c. Unused DesignTokens check
design_tokens_path = ROOT / "Sources/Saum/DesignTokens.swift"
if design_tokens_path.exists():
    saum_clean_corpus = "\n".join(
        scrub_swift_source(p.read_text(errors="replace"))[0]
        for p in swift_files
        if p.relative_to(ROOT).as_posix().startswith("Sources/Saum/")
    )
    dt_clean, _ = scrub_swift_source(design_tokens_path.read_text(errors="replace"))
    for i, line in enumerate(dt_clean.splitlines(), 1):
        m = STATIC_LET_DECL_RE.match(line)
        if not m:
            continue
        tok = m.group(1)
        if len(re.findall(rf"\b{re.escape(tok)}\b", saum_clean_corpus)) <= 1:
            fail(
                "unused-design-token",
                "Sources/Saum/DesignTokens.swift",
                i,
                f"static let {tok} is unused across Sources/Saum/",
            )

# 6. Localization, plist, shell, and workflow syntax validation
plist_files = set((ROOT / "Sources/SaumCore/Resources").glob("*.lproj/Localizable.strings"))
for directory, subdirs, filenames in os.walk(ROOT):
    subdirs[:] = [d for d in subdirs if d not in {".build", "dist", ".claude", ".git"}]
    for filename in filenames:
        if filename.endswith((".plist", ".entitlements")):
            plist_files.add(Path(directory) / filename)

for path in sorted(plist_files):
    rel = path.relative_to(ROOT).as_posix()
    proc = subprocess.run(["plutil", "-lint", str(path)], capture_output=True, text=True)
    if proc.returncode != 0:
        detail = proc.stderr.strip() or proc.stdout.strip() or f"plutil exited {proc.returncode}"
        fail("plist", rel, 1, detail)

shell_scripts = sorted((ROOT / "scripts").glob("*.sh"))
for path in shell_scripts:
    rel = path.relative_to(ROOT).as_posix()
    proc = subprocess.run(["bash", "-n", str(path)], capture_output=True, text=True)
    if proc.returncode != 0:
        detail = proc.stderr.strip() or f"bash -n exited {proc.returncode}"
        fail("shell-syntax", rel, 1, detail)

python_scripts = sorted((ROOT / "scripts").glob("*.py"))
for path in python_scripts:
    rel = path.relative_to(ROOT).as_posix()
    try:
        ast.parse(path.read_text(encoding="utf-8"), filename=rel)
    except (OSError, UnicodeError, SyntaxError) as exc:
        line_no = getattr(exc, "lineno", None) or 1
        fail("python-syntax", rel, line_no, str(exc).splitlines()[0])

perl_helper = ROOT / "Sources/SaumMediaRemoteHelper/mediaremote-qq-helper.pl"
if perl_helper.exists() and shutil.which("perl"):
    proc = subprocess.run(["perl", "-c", str(perl_helper)], capture_output=True, text=True)
    if proc.returncode != 0:
        fail("perl", perl_helper.relative_to(ROOT).as_posix(), 1, proc.stderr.strip() or proc.stdout.strip())

workflows = sorted((ROOT / ".forgejo/workflows").glob("*.yml"))
if workflows:
    try:
        import yaml  # type: ignore

        for path in workflows:
            rel = path.relative_to(ROOT).as_posix()
            try:
                list(yaml.safe_load_all(path.read_text()))
            except Exception as exc:
                mark = getattr(exc, "problem_mark", None)
                line_no = (mark.line + 1) if mark else 1
                fail("yaml", rel, line_no, str(exc).splitlines()[0])
    except ImportError:
        print(
            "[HINT] yaml: .forgejo/workflows/*.yml not parsed because PyYAML is unavailable; "
            "skipping YAML parse check"
        )

# 7. Packaging and tracked-secret hygiene
dist_dir = ROOT / "dist"
if dist_dir.exists():
    for entry in sorted(dist_dir.iterdir()):
        if entry.is_dir() and re.match(r"\.Saum.*\.stage\.", entry.name):
            fail(
                "staging-artifact",
                entry.relative_to(ROOT).as_posix(),
                1,
                "temporary .Saum*.stage.* directory remains in dist/",
            )

if (ROOT / ".git").exists():
    git_proc = subprocess.run(["git", "ls-files", "-z"], cwd=ROOT, capture_output=True)
    if git_proc.returncode != 0:
        fail(
            "git-tracked-secrets",
            "(repository)",
            1,
            "git ls-files failed: " + git_proc.stderr.decode(errors="replace").strip(),
        )
        sensitive_names = []
    else:
        sensitive_names = git_proc.stdout.decode(errors="surrogateescape").split("\0")
else:
    sensitive_names = []
    for directory, subdirs, filenames in os.walk(ROOT):
        subdirs[:] = [d for d in subdirs if d not in {".git", ".build", "dist", ".claude", ".vscode"}]
        sensitive_names.extend((Path(directory) / name).relative_to(ROOT).as_posix() for name in filenames)

for name in sensitive_names:
    if not name:
        continue
    base_name = Path(name).name
    is_secret = (
        base_name == ".env"
        or base_name.startswith(".env.")
        or bool(re.search(r"(?i)(\.p12|\.pem|\.p8|\.key)$", base_name))
        or bool(re.match(r"(?i)^id_(rsa|dsa|ecdsa|ed25519)(?:\.|$)", base_name))
    )
    if is_secret:
        fail("git-tracked-secrets", name, 1, "sensitive file is tracked in git")

for msg in hints:
    print(msg)

if errors:
    for msg in errors:
        print(msg, file=sys.stderr)
    print(f"[FAIL] code hygiene: {len(errors)} failure(s)", file=sys.stderr)
    sys.exit(1)

print(
    f"[PASS] static code hygiene: {len(swift_files)} Swift files; "
    f"{len(plist_files)} plist/localization files; "
    f"{len(shell_scripts)} shell scripts; {len(workflows)} workflow files"
)
PY

if [[ "$MODE" != "--fast" ]]; then
  printf '[RUN] swift build --build-tests -Xswiftc -warnings-as-errors\n'
  swift build --build-tests -Xswiftc -warnings-as-errors
fi
