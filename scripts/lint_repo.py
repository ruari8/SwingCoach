#!/usr/bin/env python3
"""Repo checks that replace prose rules. Stdlib only; runs on any OS.

Usage: python3 scripts/lint_repo.py   (exit 1 and one line per problem on failure)

1. Links: every relative link in tracked Markdown/HTML resolves to a file in the repo.
2. Paths: every backticked repo path or source filename in agent-facing docs exists.
3. Evidence index: docs/evidence/README.md lists each dated investigation once.
4. Docs index: docs/README.md links every top-level docs/*.md.
5. Ignored files: nothing tracked matches .gitignore (reference MP4s, secrets, venvs).
6. Settings: one default per key; settings not yet proven on a phone default to off.
7. Text: no golfer-facing Text set below 11 pt (Debug Replay is DEBUG-only and exempt).
8. Exports: code that writes or trims video never reads hand-drawn lines.
"""
import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parents[1]

# Docs an agent is pointed at. Dated records (evidence, reports, coaching sources)
# keep the paths they had on their date, so only their links are checked.
AGENT_DOCS = ["AGENTS.md", "README.md", "GLOSSARY.md", ".agents/**/*.md", "docs/*.md", "docs/agents/*.md"]
SOURCE_SUFFIXES = (".swift", ".py", ".sh", ".md", ".json", ".mlpackage", ".xctestplan", ".html")
PATH_TOKEN = re.compile(r"`([^`\s]+)`")
LINK = re.compile(r"\]\(([^)\s]+)\)|(?:href|src)=\"([^\"]+)\"")


def git(*args):
    return subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True, text=True, check=True).stdout


def tracked():
    """Files that would be committed: tracked or new, not ignored, present on disk."""
    names = git("ls-files", "--cached", "--others", "--exclude-standard").splitlines()
    return sorted({n for n in names if (ROOT / n).is_file()})


def ignored(path):
    """True when .gitignore covers `path`, as a file or (for `dir/` patterns) as a folder,
    whether or not it exists on this machine."""
    return any(subprocess.run(["git", "-C", str(ROOT), "check-ignore", "-q", "--no-index", candidate]).returncode == 0
               for candidate in (path, path.rstrip("/") + "/_"))


def check_links(files):
    # Dated records may point at private local evidence (footage, review sheets);
    # agent docs may not, since nobody else can open those.
    strict = set(agent_docs(files))
    problems = []
    for name in files:
        if not name.endswith((".md", ".html")):
            continue
        source = ROOT / name
        text = source.read_text(errors="replace")
        for match in LINK.finditer(text):
            target = unquote((match.group(1) or match.group(2)).split("#", 1)[0])
            if not target or re.match(r"^[a-z]+:", target) or target.startswith(("/", "{", "$")):
                continue
            resolved = (source.parent / target).resolve()
            if not resolved.is_relative_to(ROOT):
                problems.append(f"{name}: link leaves the repo: {target}")
            elif name in strict and ignored(str(resolved.relative_to(ROOT))):
                problems.append(f"{name}: link to a gitignored path, broken outside this machine: {target}")
            elif not resolved.exists() and not ignored(str(resolved.relative_to(ROOT))):
                problems.append(f"{name}: broken link: {target}")
    return problems


def agent_docs(files):
    wanted = set()
    for pattern in AGENT_DOCS:
        wanted |= {str(p.relative_to(ROOT)) for p in ROOT.glob(pattern)}
    return sorted(f for f in files if f in wanted)


def swift_types(files, prefix):
    """Type names declared in Swift files under `prefix` (test classes for selectors)."""
    declared = set()
    for f in files:
        if f.startswith(prefix) and f.endswith(".swift"):
            declared |= set(re.findall(r"\b(?:class|struct|enum|extension)\s+(\w+)", (ROOT / f).read_text(errors="replace")))
    return declared


def check_paths(files):
    """A backticked token that starts with a tracked top-level folder must exist;
    `TestTarget/TestClass[/testMethod]` must name a declared test class; a bare
    source filename must be tracked somewhere. Runtime files (swing_library.json)
    and app-container paths are not repo paths and are skipped."""
    names = {Path(f).name for f in files} | {p.name for f in files for p in Path(f).parents}
    tops = {f.split("/", 1)[0] for f in files if "/" in f}
    test_targets = {t for t in tops if t.endswith("Tests")}
    types = {t: swift_types(files, t + "/") for t in test_targets}
    all_tests = set().union(*types.values()) if types else set()
    test_methods = set()
    for f in files:
        if f.split("/", 1)[0] in test_targets and f.endswith(".swift"):
            test_methods |= set(re.findall(r"func (test\w+)", (ROOT / f).read_text(errors="replace")))
    problems = []
    for name in agent_docs(files):
        for line_number, line in enumerate((ROOT / name).read_text().splitlines(), 1):
            for token in PATH_TOKEN.findall(line):
                token = token.rstrip(".,:;)").split("#", 1)[0].split(":", 1)[0].rstrip("/")
                if any(c in token for c in "<>*$|{}()= ") or not token:
                    continue
                head = token.split("/", 1)[0]
                selector = re.match(r"^([A-Z]\w*Tests)(?:/(test\w+))?$", token)
                if selector and (head.endswith("Tests") and head not in tops):
                    exists = selector.group(1) in all_tests and (not selector.group(2) or selector.group(2) in test_methods)
                elif head in test_targets and "/" in token:
                    exists = (ROOT / token).exists() or token.split("/")[1] in types[head]
                elif head in tops and "/" in token:
                    exists = (ROOT / token).exists() or ignored(token)
                elif "/" not in token and token.endswith((".swift", ".py", ".sh")):
                    exists = token in names
                else:
                    continue
                if not exists:
                    problems.append(f"{name}:{line_number}: `{token}` does not exist")
    return problems


def check_evidence_index(files):
    index = ROOT / "docs/evidence/README.md"
    if not index.exists():
        return []
    text = index.read_text()
    problems = []
    for name in sorted(Path(f).name for f in files if re.match(r"docs/evidence/\d{4}-\d\d-\d\d-.*\.(md|json)$", f)):
        rows = sum(1 for line in text.splitlines() if line.startswith("|") and f"({'./' + name})" in line.replace("](", "]("))
        rows = rows or sum(1 for line in text.splitlines() if line.startswith("|") and name in line)
        if rows != 1:
            problems.append(f"docs/evidence/README.md: {name} is listed in {rows} table rows, expected 1")
    return problems


def check_docs_index(files):
    index = ROOT / "docs/README.md"
    if not index.exists():
        return []
    text = index.read_text()
    return [f"docs/README.md: {f} is not linked from the index"
            for f in files if re.match(r"docs/[^/]+\.md$", f) and f != "docs/README.md" and f"({f[5:]})" not in text
            and f"(./{f[5:]})" not in text]


def check_ignored(_files):
    leaked = git("ls-files", "-ci", "--exclude-standard").splitlines()
    return [f"{f}: tracked but matches .gitignore" for f in leaked]


APP_STORAGE = re.compile(r"@AppStorage\(([^)]+)\)\s+(?:private\s+)?var\s+\w+(?:\s*:\s*\w+)?\s*=\s*([^\n/]+)")
# Off until checked at the range or on a phone; turning one on by default is a product decision.
OFF_BY_DEFAULT = {
    "ExperimentalSettingKey.manualCaptureEnabled", "ExperimentalSettingKey.capturePracticeSwings",
    "ExperimentalSettingKey.coachDuringAuto", "ExperimentalSettingKey.keepAutoRecordings",
    "ExperimentalSettingKey.showCaptureModelStats", "CaptureSoundPreference.recordsSoundKey",
}
SMALL_TEXT_EXEMPT = {"SwingCoach/DebugReplayView.swift"}
EXPORT_FILES = re.compile(r"^SwingCoach/(TrimView/.*|Models/(VideoExporter|VideoTrimmer|AutoRollingVideoBuffer|Trim\w+))\.swift$")


def swift_sources(files):
    return [f for f in files if f.startswith("SwingCoach/") and f.endswith(".swift")]


def check_setting_defaults(files):
    defaults = {}
    for f in swift_sources(files):
        for key, value in APP_STORAGE.findall((ROOT / f).read_text()):
            defaults.setdefault(key.strip(), {}).setdefault(value.strip(), []).append(f)
    problems = [f"@AppStorage({key}) has different defaults: " + ", ".join(f"{v} in {sorted(set(fs))}" for v, fs in values.items())
                for key, values in defaults.items() if len(values) > 1]
    problems += [f"@AppStorage({key}) must default to false until checked on a phone, found {sorted(defaults[key])}"
                 for key in OFF_BY_DEFAULT if key in defaults and set(defaults[key]) != {"false"}]
    problems += [f"OFF_BY_DEFAULT names {key}, which no @AppStorage declares" for key in OFF_BY_DEFAULT if key not in defaults]
    return problems


def check_text_size(files):
    problems = []
    for f in swift_sources(files):
        if f in SMALL_TEXT_EXEMPT:
            continue
        lines = (ROOT / f).read_text().splitlines()
        for i, line in enumerate(lines):
            size = re.search(r"\.font\(\.system\(size:\s*([0-9.]+)\s*[,)]", line)
            if not size or float(size.group(1)) >= 11:
                continue
            context = " ".join(lines[max(0, i - 2):i + 1])
            if "Text(" in context and "Image(" not in context:
                problems.append(f"{f}:{i + 1}: Text below 11 pt (use Font.appCaption or larger)")
    return problems


def check_exports_ignore_drawn_lines(files):
    return [f"{f}: export code references ManualAnnotation; drawn lines must never be burned into a video"
            for f in swift_sources(files) if EXPORT_FILES.match(f) and "ManualAnnotation" in (ROOT / f).read_text()]


CHECKS = [check_links, check_paths, check_evidence_index, check_docs_index, check_ignored,
          check_setting_defaults, check_text_size, check_exports_ignore_drawn_lines]


def main():
    files = tracked()
    problems = [p for check in CHECKS for p in check(files)]
    for problem in problems:
        print(problem)
    print(f"lint_repo: {'FAIL' if problems else 'PASS'} ({len(problems)} problems)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
