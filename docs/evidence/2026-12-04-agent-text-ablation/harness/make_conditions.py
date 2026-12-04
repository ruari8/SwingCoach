#!/usr/bin/env python3
"""Build the three condition trees from one commit. They differ only in agent-facing text.

A: everything at the commit.
B: domain only: no skills, no process docs, AGENTS.md cut to mission + verify line + judgment + read-more.
C: minimal: AGENTS.md is mission + verify line; every other Markdown file and the skills removed (data files stay).
Code, tests, lints, scripts and .claude/settings.json are identical in all three.
"""
import re
import shutil
import subprocess
import sys
from pathlib import Path

REPO = Path(sys.argv[1])
REF = sys.argv[2]
OUT = Path(sys.argv[3])

MISSION = "# SwingCoach\n\niPhone golf app (SwiftUI): Auto captures swings, the library keeps them, and down-the-line swings are coached on the phone. No backend.\n"
VERIFY = "\nVerify a change with `scripts/verify.sh changed`.\n"


def export(name):
    target = OUT / name
    if target.exists():
        shutil.rmtree(target)
    target.mkdir(parents=True)
    archive = subprocess.run(["git", "-C", str(REPO), "archive", REF], capture_output=True, check=True).stdout
    subprocess.run(["tar", "-x", "-C", str(target)], input=archive, check=True)
    return target


def strip_link(path, pattern, replacement):
    text = path.read_text()
    new = re.sub(pattern, replacement, text)
    path.write_text(new)


def condition_b(root):
    shutil.rmtree(root / ".agents")
    shutil.rmtree(root / ".claude/skills")
    shutil.rmtree(root / "docs/agents")
    (root / "docs/UI_PLAYGROUND.md").unlink()
    agents = (root / "AGENTS.md").read_text()
    judgment = agents.split("## Judgment the checks can't make", 1)[1].split("## Where to read more", 1)[0]
    judgment = "\n".join(line for line in judgment.splitlines() if "phone.sh" not in line)
    (root / "AGENTS.md").write_text(
        MISSION + VERIFY + "\n## Judgment the checks can't make\n" + judgment.rstrip() + "\n\n## Where to read more\n\n"
        "- [docs/README.md](docs/README.md): design intent, limits and measured results by area.\n"
        "- [GLOSSARY.md](GLOSSARY.md): the words to use.\n")
    for doc in ["docs/README.md", "docs/COACHING.md", "docs/FRONTEND.md", "playgrounds/ui/README.md"]:
        path = root / doc
        if path.exists():
            strip_link(path, r"\[([^\]]+)\]\((?:\.\.?/)*(?:docs/)?(?:UI_PLAYGROUND\.md|agents/)[^)]*\)", r"\1")
    readme = root / "docs/README.md"
    readme.write_text("\n".join(l for l in readme.read_text().splitlines()
                                if "UI playground" not in l and "Agent conventions" not in l) + "\n")


def condition_c(root):
    shutil.rmtree(root / ".agents")
    shutil.rmtree(root / ".claude/skills")
    for md in root.rglob("*.md"):
        md.unlink()
    (root / "AGENTS.md").write_text(MISSION + VERIFY)


def main():
    for name, transform in [("A", None), ("B", condition_b), ("C", condition_c)]:
        root = export(name)
        if transform:
            transform(root)
        lint = subprocess.run([sys.executable, str(root / "scripts/lint_repo.py")], capture_output=True, text=True,
                              cwd=root, env={"GIT_DIR": "/nonexistent", "PATH": "/usr/bin:/bin"})
        md = sorted(str(p.relative_to(root)) for p in root.rglob("*.md"))
        size = sum((root / p).stat().st_size for p in md)
        print(f"{name}: {len(md)} md files, {size} bytes; AGENTS.md {(root / 'AGENTS.md').stat().st_size} bytes; "
              f"skills: {(root / '.claude/skills').exists()}")


if __name__ == "__main__":
    main()
