#!/usr/bin/env python3
"""Local SwingCoach media catalog, ingest, lookup, duplicate audit, and phone push.

Stdlib only (uses ffprobe/ffmpeg/xcrun when needed). Works from the main checkout
or any Git worktree by locating SwingCoachMedia via:
  1. $SWINGCOACH_MEDIA_ROOT
  2. <repo>/.media
  3. <main-checkout>/.media
  4. <main-checkout>/../SwingCoachMedia

Usage:
  python3 scripts/media.py list [--type continuous|auto-clips|phone-fixtures] [--json]
  python3 scripts/media.py find <query>
  python3 scripts/media.py ingest <path...> [--date YYYY-MM-DD] [--label NAME] [--kind auto|continuous|auto-clips] [--move] [--dry-run]
  python3 scripts/media.py ingest --from-downloads [--days 14] [--move] [--dry-run]
  python3 scripts/media.py rebuild-index
  python3 scripts/media.py duplicates [--json]
  python3 scripts/media.py push-phone <query> [--slice REAL_SECONDS] [--sandbox NAME] [--launch]
"""
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from collections import defaultdict
from pathlib import Path
from typing import Any

REPO = Path(__file__).resolve().parents[1]
VIDEO_EXTS = {".mov", ".mp4", ".m4v", ".mkv"}
SIDE_META_EXTS = {".json", ".jsonl", ".csv", ".txt", ".log", ".png"}
PHONE_BUNDLE = "Pear.ai.SwingCoach"

SWING_DATE_RE = re.compile(r"_(20\d{2})(\d{2})(\d{2})_\d{6}")
DMY_DIR_RE = re.compile(r"^(\d{1,2})[:_-](\d{1,2})(?:[_-]?range.*)?$", re.IGNORECASE)
ISO_PREFIX_RE = re.compile(r"^(20\d{2}-\d{2}-\d{2})(?:_|$)")
SCALE_TAG_RE = re.compile(r"_(\d+(?:\.\d+)?)x(?:\.[^.]+)?$", re.IGNORECASE)


def phone_xcode_id(repo: Path = REPO) -> str:
    env = os.environ.get("SWINGCOACH_PHONE_ID")
    if env:
        return env.strip()
    phone_sh = repo / "scripts" / "phone.sh"
    if phone_sh.is_file():
        m = re.search(r"^XCODE_ID=([^\s#]+)", phone_sh.read_text(), re.MULTILINE)
        if m:
            return m.group(1).strip().strip("\"'")
    raise RuntimeError("Could not determine phone XCODE_ID (set SWINGCOACH_PHONE_ID or check scripts/phone.sh)")


def main_checkout_root(repo: Path = REPO) -> Path:
    try:
        out = subprocess.check_output(
            ["git", "-C", str(repo), "rev-parse", "--path-format=absolute", "--git-common-dir"],
            stderr=subprocess.DEVNULL,
            text=True,
        ).strip()
        if out:
            return Path(out).parent
    except Exception:
        pass
    return repo


def resolve_media_root(repo: Path = REPO, require_exists: bool = True) -> Path:
    env = os.environ.get("SWINGCOACH_MEDIA_ROOT")
    if env:
        p = Path(env).expanduser().resolve()
        if not require_exists or p.exists():
            return p
    main_root = main_checkout_root(repo)
    candidates = [
        repo / ".media",
        main_root / ".media",
        main_root.parent / "SwingCoachMedia",
    ]
    for cand in candidates:
        if cand.exists():
            return cand.resolve()
    if not require_exists:
        return (main_root.parent / "SwingCoachMedia").resolve()
    raise FileNotFoundError(
        "SwingCoachMedia not found. Expected .media symlink or ../SwingCoachMedia "
        "(or set SWINGCOACH_MEDIA_ROOT)."
    )


def ffprobe_video(path: Path) -> dict[str, Any]:
    try:
        out = subprocess.check_output(
            [
                "ffprobe",
                "-v",
                "error",
                "-select_streams",
                "v:0",
                "-show_entries",
                "stream=width,height,avg_frame_rate,r_frame_rate,codec_name,nb_frames"
                ":format=duration:format_tags=creation_time,com.apple.quicktime.creationdate",
                "-of",
                "json",
                str(path),
            ],
            stderr=subprocess.DEVNULL,
            timeout=10,
        )
        data = json.loads(out)
        stream = (data.get("streams") or [{}])[0]
        fmt = data.get("format") or {}
        tags = fmt.get("tags") or {}
        dur = float(fmt.get("duration") or 0.0)
        fr = stream.get("avg_frame_rate") or stream.get("r_frame_rate") or "0/1"
        if "/" in fr:
            n, d = fr.split("/", 1)
            fps = float(n) / float(d) if float(d) else 0.0
        else:
            fps = float(fr or 0.0)
        created = tags.get("creation_time") or tags.get("com.apple.quicktime.creationdate") or ""
        return {
            "duration_sec": round(dur, 2),
            "fps": round(fps, 2),
            "width": stream.get("width"),
            "height": stream.get("height"),
            "codec": stream.get("codec_name"),
            "created_at": created[:10] if created else None,
        }
    except Exception:
        return {}


def load_known_labels(repo: Path = REPO) -> dict[str, dict[str, Any]]:
    """Map canonical continuous-video stems/aliases to ground-truth label info."""
    label_files = [
        repo / "detector_workbench/validation/labels/detector_test_v3_labels.json",
        repo / "detector_workbench/validation/labels/unseen_range_slow_only_labels.json",
    ]
    by_id: dict[str, dict[str, Any]] = {}
    for lf in label_files:
        if not lf.is_file():
            continue
        try:
            data = json.loads(lf.read_text())
        except Exception:
            continue
        rel = str(lf.relative_to(repo))
        for v in data.get("videos") or []:
            vid = v.get("id")
            if not vid:
                continue
            scale = float(v.get("source_time_scale") or 1.0)
            impacts = [
                round((lbl["start"] + lbl["end"]) / 2.0 / scale, 3)
                for lbl in (v.get("impact_time_labels") or [])
                if "start" in lbl and "end" in lbl
            ]
            by_id[vid] = {
                "label_id": vid,
                "label_file": rel,
                "time_scale": scale,
                "expected_swings": v.get("expected_swing_count"),
                "impacts_real_sec": impacts,
                "notes": v.get("notes") or "",
            }
    return by_id


def infer_label_id(filename: str) -> str | None:
    m = re.search(r"(?:v3-|unseen-)(test)(\d+)", filename, re.IGNORECASE)
    if m:
        return f"test{int(m.group(2))}"
    m2 = re.match(r"^(test\d+)\.", filename, re.IGNORECASE)
    if m2:
        return m2.group(1).lower()
    return None


def infer_date_from_path(path: Path, probe: dict[str, Any] | None = None) -> str:
    m = ISO_PREFIX_RE.match(path.name)
    if m:
        return m.group(1)
    m = SWING_DATE_RE.search(path.name)
    if m:
        return f"{m.group(1)}-{m.group(2)}-{m.group(3)}"
    if probe and probe.get("created_at"):
        return probe["created_at"]
    # Check folder name like 15:11_range_session (DD:MM) using mtime; if that
    # date would be in the future relative to mtime (e.g. Dec ingested in Jan), roll back 1 year.
    mtime_dt = dt.datetime.fromtimestamp(path.stat().st_mtime)
    m = DMY_DIR_RE.match(path.name)
    if m:
        day, month = int(m.group(1)), int(m.group(2))
        if 1 <= month <= 12 and 1 <= day <= 31:
            year = mtime_dt.year
            try:
                candidate = dt.date(year, month, day)
                if candidate > mtime_dt.date():
                    candidate = dt.date(year - 1, month, day)
                return candidate.isoformat()
            except ValueError:
                pass
    return mtime_dt.strftime("%Y-%m-%d")


def infer_time_scale(path: Path, probe: dict[str, Any], label_info: dict[str, Any] | None) -> float:
    if label_info and label_info.get("time_scale"):
        return float(label_info["time_scale"])
    m = SCALE_TAG_RE.search(path.name)
    if m:
        return float(m.group(1))
    # Unlabelled iPhone 240fps slo-mo recordings exported at 30fps are 8x slow motion.
    dur = float(probe.get("duration_sec") or 0)
    fps = float(probe.get("fps") or 0)
    if 25 <= fps <= 31 and dur >= 400:
        return 8.0
    if "slow" in path.name.lower():
        return 8.0
    return 1.0


def build_index(media_root: Path, repo: Path = REPO) -> dict[str, Any]:
    labels = load_known_labels(repo)
    continuous: list[dict[str, Any]] = []
    cont_dir = media_root / "sessions" / "continuous"
    if cont_dir.is_dir():
        for p in sorted(cont_dir.iterdir()):
            if not p.is_file() or p.suffix.lower() not in VIDEO_EXTS or p.name.startswith("."):
                continue
            probe = ffprobe_video(p)
            lid = infer_label_id(p.name)
            linfo = labels.get(lid) if lid else None
            scale = infer_time_scale(p, probe, linfo)
            dur = float(probe.get("duration_sec") or 0.0)
            entry: dict[str, Any] = {
                "id": p.stem,
                "alias": lid,
                "date": infer_date_from_path(p, probe),
                "rel_path": str(p.relative_to(media_root)),
                "size_mb": round(p.stat().st_size / (1024 * 1024), 1),
                "duration_sec": dur,
                "real_duration_sec": round(dur / scale, 1) if scale else dur,
                "time_scale": scale,
                "fps": probe.get("fps"),
                "width": probe.get("width"),
                "height": probe.get("height"),
                "codec": probe.get("codec"),
            }
            if linfo:
                entry["label_id"] = linfo["label_id"]
                entry["label_file"] = linfo["label_file"]
                entry["expected_swings"] = linfo["expected_swings"]
                entry["impacts_real_sec"] = linfo["impacts_real_sec"]
            continuous.append(entry)

    auto_clips: list[dict[str, Any]] = []
    auto_dir = media_root / "sessions" / "auto-clips"
    if auto_dir.is_dir():
        for d in sorted(auto_dir.iterdir()):
            if not d.is_dir() or d.name.startswith("."):
                continue
            files = [f for f in d.iterdir() if f.is_file() and not f.name.startswith(".")]
            clips = [
                f for f in files
                if f.suffix.lower() in VIDEO_EXTS and "screenrecording" not in f.name.lower()
            ]
            total_mb = round(sum(f.stat().st_size for f in files) / (1024 * 1024), 1)
            auto_clips.append({
                "id": d.name,
                "date": d.name if ISO_PREFIX_RE.match(d.name) else infer_date_from_path(d),
                "rel_path": str(d.relative_to(media_root)),
                "clip_count": len(clips),
                "size_mb": total_mb,
                "has_diagnostics": (d / "capture-diagnostics.jsonl").is_file(),
                "has_metadata": (d / "metadata.json").is_file() or (d / "metadata 2.json").is_file(),
            })

    fixtures: list[dict[str, Any]] = []
    fix_dir = media_root / "phone-fixtures"
    if fix_dir.is_dir():
        for p in sorted(fix_dir.iterdir()):
            if not p.is_file() or p.suffix.lower() not in VIDEO_EXTS or p.name.startswith("."):
                continue
            probe = ffprobe_video(p)
            dur = float(probe.get("duration_sec") or 0.0)
            scale = infer_time_scale(p, probe, None)
            fixtures.append({
                "id": p.stem,
                "date": infer_date_from_path(p, probe),
                "rel_path": str(p.relative_to(media_root)),
                "size_mb": round(p.stat().st_size / (1024 * 1024), 1),
                "duration_sec": dur,
                "real_duration_sec": round(dur / scale, 1),
                "time_scale": scale,
                "codec": probe.get("codec"),
            })

    index = {
        "schema": 1,
        "updated_at": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "media_root": str(media_root),
        "continuous": continuous,
        "auto_clips": auto_clips,
        "phone_fixtures": fixtures,
    }
    (media_root / "index.json").write_text(json.dumps(index, indent=2) + "\n")
    return index


def load_or_build_index(media_root: Path, repo: Path = REPO) -> dict[str, Any]:
    idx_path = media_root / "index.json"
    if idx_path.is_file():
        try:
            return json.loads(idx_path.read_text())
        except Exception:
            pass
    return build_index(media_root, repo)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def files_identical(a: Path, b: Path) -> bool:
    if a.stat().st_size != b.stat().st_size:
        return False
    if a.stat().st_ino == b.stat().st_ino and a.stat().st_dev == b.stat().st_dev:
        return True
    if quick_file_signature(a) != quick_file_signature(b):
        return False
    return sha256_file(a) == sha256_file(b)


def non_clobbering_destination(src: Path, dst: Path) -> tuple[Path, bool]:
    """Return (target_path, already_identical). Never returns an existing file with different content."""
    if not dst.exists():
        return dst, False
    if files_identical(src, dst):
        return dst, True
    stem, suffix = dst.stem, dst.suffix
    n = 2
    while True:
        cand = dst.with_name(f"{stem}_{n}{suffix}")
        if not cand.exists():
            return cand, False
        if files_identical(src, cand):
            return cand, True
        n += 1


def apfs_clone_or_copy(src: Path, dst: Path, move: bool = False, dry_run: bool = False) -> tuple[Path, str]:
    target, identical = non_clobbering_destination(src, dst)
    if identical:
        note = "skipped (identical already exists; source kept)" if move else "skipped (identical already exists)"
        return target, note
    renamed = target != dst
    suffix = " (renamed to avoid overwrite)" if renamed else ""
    if dry_run:
        return target, f"would {'move' if move else 'clone'}{suffix}"
    target.parent.mkdir(parents=True, exist_ok=True)
    if move:
        shutil.move(str(src), str(target))
        return target, f"moved{suffix}"
    r = subprocess.run(["cp", "-c", str(src), str(target)], capture_output=True)
    if r.returncode != 0:
        shutil.copy2(src, target)
        return target, f"copied{suffix}"
    return target, f"cloned{suffix}"


def is_continuous_video(path: Path, probe: dict[str, Any]) -> bool:
    name = path.name.lower()
    if "screenrecording" in name:
        return False
    if "swingcoach_" in name or "auto_swing" in name:
        return False
    dur = float(probe.get("duration_sec") or 0.0)
    return dur >= 90.0


def sanitize_slug(text: str) -> str:
    slug = re.sub(r"[^a-zA-Z0-9._-]+", "-", text.strip()).strip("-_")
    return slug or "range"


def ingest_paths(
    paths: list[Path],
    media_root: Path,
    date_override: str | None = None,
    label: str | None = None,
    kind: str = "auto",
    move: bool = False,
    dry_run: bool = False,
) -> list[dict[str, str]]:
    actions: list[dict[str, str]] = []
    for raw in paths:
        p = raw.expanduser().resolve()
        if not p.exists():
            actions.append({"src": str(p), "dst": "", "status": "missing"})
            continue

        if p.is_dir():
            files = [f for f in sorted(p.iterdir()) if f.is_file() and not f.name.startswith(".")]
            # Infer session date from first swingcoach clip if present, else dir name/mtime
            session_date = date_override
            if not session_date:
                for f in files:
                    m = SWING_DATE_RE.search(f.name)
                    if m:
                        session_date = f"{m.group(1)}-{m.group(2)}-{m.group(3)}"
                        break
            if not session_date:
                session_date = infer_date_from_path(p)

            auto_dst_dir = media_root / "sessions" / "auto-clips" / session_date
            for f in files:
                ext = f.suffix.lower()
                if ext in VIDEO_EXTS:
                    probe = ffprobe_video(f)
                    as_cont = kind == "continuous" or (kind == "auto" and is_continuous_video(f, probe))
                    if as_cont:
                        slug = sanitize_slug(label or f.stem.lower())
                        dst = media_root / "sessions" / "continuous" / f"{session_date}_{slug}{ext}"
                    else:
                        dst = auto_dst_dir / f.name
                    target, st = apfs_clone_or_copy(f, dst, move=move, dry_run=dry_run)
                    actions.append({"src": str(f), "dst": str(target), "status": st})
                elif ext in SIDE_META_EXTS:
                    dst_name = "metadata.json" if f.name == "metadata 2.json" else f.name
                    dst = auto_dst_dir / dst_name
                    target, st = apfs_clone_or_copy(f, dst, move=move, dry_run=dry_run)
                    actions.append({"src": str(f), "dst": str(target), "status": st})
        else:
            ext = p.suffix.lower()
            if ext not in VIDEO_EXTS and ext not in SIDE_META_EXTS:
                actions.append({"src": str(p), "dst": "", "status": "ignored (not media)"})
                continue
            probe = ffprobe_video(p) if ext in VIDEO_EXTS else {}
            session_date = date_override or infer_date_from_path(p, probe)
            as_cont = kind == "continuous" or (kind == "auto" and ext in VIDEO_EXTS and is_continuous_video(p, probe))
            if as_cont:
                slug = sanitize_slug(label or p.stem.lower())
                dst = media_root / "sessions" / "continuous" / f"{session_date}_{slug}{ext}"
            else:
                dst = media_root / "sessions" / "auto-clips" / session_date / p.name
            target, st = apfs_clone_or_copy(p, dst, move=move, dry_run=dry_run)
            actions.append({"src": str(p), "dst": str(target), "status": st})
    return actions


def discover_downloads_candidates(downloads: Path, days: int, media_root: Path) -> list[Path]:
    cutoff = dt.datetime.now().timestamp() - days * 86400
    known_sigs: set[str] = set()
    for sub in ("sessions/continuous", "sessions/auto-clips"):
        root = media_root / sub
        if root.exists():
            for f in root.rglob("*"):
                if f.is_file() and not f.is_symlink() and f.suffix.lower() in VIDEO_EXTS:
                    try:
                        known_sigs.add(quick_file_signature(f))
                    except OSError:
                        pass

    candidates: list[Path] = []
    if not downloads.is_dir():
        return candidates
    for item in sorted(downloads.iterdir()):
        if item.name.startswith(".") or item.is_symlink():
            continue
        try:
            mtime = item.stat().st_mtime
        except OSError:
            continue
        if mtime < cutoff:
            continue
        if item.is_dir():
            name_l = item.name.lower()
            vids = [f for f in item.iterdir() if f.is_file() and not f.is_symlink() and f.suffix.lower() in VIDEO_EXTS]
            if not vids:
                continue
            looks_like_range = "range" in name_l or "swing" in name_l or any("swingcoach_" in f.name.lower() for f in vids)
            if looks_like_range and any(quick_file_signature(f) not in known_sigs for f in vids):
                candidates.append(item)
        elif item.is_file() and item.suffix.lower() in VIDEO_EXTS:
            if quick_file_signature(item) in known_sigs:
                continue
            name_l = item.name.lower()
            if "screenrecording" in name_l:
                continue
            if "swingcoach_" in name_l or "range" in name_l:
                candidates.append(item)
            elif name_l.startswith("img_") and item.stat().st_size >= 250 * 1024 * 1024:
                candidates.append(item)
    return candidates


def quick_file_signature(path: Path) -> str:
    """Fast content signature: size + SHA-256 of first 64 KB and last 64 KB."""
    sz = path.stat().st_size
    h = hashlib.sha256()
    h.update(str(sz).encode())
    with path.open("rb") as f:
        h.update(f.read(65536))
        if sz > 65536:
            f.seek(max(0, sz - 65536))
            h.update(f.read(65536))
    return h.hexdigest()


def find_duplicates(media_root: Path, repo: Path = REPO) -> list[dict[str, Any]]:
    roots = [
        Path.home() / "Downloads",
        repo / ".detectorTestV3",
        repo / ".verification-artifacts",
        media_root / "sessions",
    ]
    by_size: dict[int, list[Path]] = defaultdict(list)
    seen_inodes: set[tuple[int, int]] = set()
    for root in roots:
        if not root.exists():
            continue
        for dp, dns, fns in os.walk(root):
            dns[:] = [d for d in dns if d not in {".git", "venv", ".venv", "__pycache__"}]
            for fn in fns:
                if Path(fn).suffix.lower() in VIDEO_EXTS:
                    p = Path(dp) / fn
                    if p.is_symlink():
                        continue
                    try:
                        st = p.stat()
                    except OSError:
                        continue
                    inode_key = (st.st_dev, st.st_ino)
                    if inode_key in seen_inodes:
                        continue
                    seen_inodes.add(inode_key)
                    if st.st_size >= 5 * 1024 * 1024:  # ignore tiny <5 MB synthetic clips
                        by_size[st.st_size].append(p)

    groups: list[dict[str, Any]] = []
    for sz, paths in sorted(by_size.items(), key=lambda kv: -kv[0]):
        if len(paths) < 2:
            continue
        by_sig: dict[str, list[Path]] = defaultdict(list)
        for p in paths:
            try:
                by_sig[quick_file_signature(p)].append(p)
            except OSError:
                continue
        for sig, matched in by_sig.items():
            if len(matched) < 2:
                continue
            by_full: dict[str, list[Path]] = defaultdict(list)
            for p in matched:
                try:
                    by_full[sha256_file(p)].append(p)
                except OSError:
                    continue
            for full_hash, exact in by_full.items():
                if len(exact) < 2:
                    continue
                # Prefer SwingCoachMedia copy as canonical
                ordered = sorted(exact, key=lambda x: (0 if str(media_root) in str(x) else 1, str(x)))
                groups.append({
                    "size_mb": round(sz / (1024 * 1024), 1),
                    "reclaimable_mb": round(sz * (len(ordered) - 1) / (1024 * 1024), 1),
                    "canonical": str(ordered[0]),
                    "duplicates": [str(x) for x in ordered[1:]],
                })
    return groups


def resolve_query(
    index: dict[str, Any],
    media_root: Path,
    query: str,
    kind_filter: str | None = None,
) -> tuple[str, dict[str, Any], Path] | None:
    q = query.strip().lower()
    cont = index.get("continuous") or []
    auto = index.get("auto_clips") or []
    fix = index.get("phone_fixtures") or []

    if q == "latest-continuous" and cont:
        item = sorted(cont, key=lambda x: (x.get("date") or "", x["id"]))[-1]
        return ("continuous", item, media_root / item["rel_path"])
    if q == "latest-auto" and auto:
        item = sorted(auto, key=lambda x: (x.get("date") or "", x["id"]))[-1]
        return ("auto_clips", item, media_root / item["rel_path"])
    if q == "latest-fixture" and fix:
        item = sorted(fix, key=lambda x: (x.get("date") or "", x["id"]))[-1]
        return ("phone_fixtures", item, media_root / item["rel_path"])

    buckets: list[tuple[str, list[dict[str, Any]]]] = [
        ("continuous", cont),
        ("phone_fixtures", fix),
        ("auto_clips", auto),
    ]
    if kind_filter:
        norm = kind_filter.replace("-", "_")
        buckets = [b for b in buckets if b[0] == norm]

    # Exact id or alias match first
    for kind, items in buckets:
        for item in items:
            if item["id"].lower() == q or (item.get("alias") or "").lower() == q:
                return (kind, item, media_root / item["rel_path"])
    # Substring match
    for kind, items in buckets:
        for item in items:
            if q in item["id"].lower() or q in (item.get("rel_path") or "").lower():
                return (kind, item, media_root / item["rel_path"])
    return None


def cmd_list(args: argparse.Namespace) -> int:
    media_root = resolve_media_root()
    index = load_or_build_index(media_root)
    if args.json:
        print(json.dumps(index, indent=2))
        return 0

    print(f"Media root: {media_root}")
    if args.type in (None, "continuous"):
        print("\nContinuous range sessions (sessions/continuous/):")
        print(f"  {'ID':28s} {'Date':10s} {'Real':7s} {'Scale':5s} {'Swings':6s} {'Codec':5s} {'Size':8s}")
        for c in index.get("continuous") or []:
            sw = str(c.get("expected_swings")) if c.get("expected_swings") is not None else "-"
            real = f"{c.get('real_duration_sec', 0):.0f}s"
            sc = f"{c.get('time_scale', 1):g}x"
            print(f"  {c['id']:28s} {c['date']:10s} {real:7s} {sc:5s} {sw:6s} {str(c.get('codec') or '-'):5s} {c['size_mb']:6.1f} MB")

    if args.type in (None, "auto-clips"):
        print("\nAuto-captured clip sessions (sessions/auto-clips/):")
        print(f"  {'Session':14s} {'Clips':6s} {'Diag':5s} {'Meta':5s} {'Size':8s}")
        for a in index.get("auto_clips") or []:
            dg = "yes" if a.get("has_diagnostics") else "-"
            mt = "yes" if a.get("has_metadata") else "-"
            print(f"  {a['id']:14s} {a['clip_count']:<6d} {dg:5s} {mt:5s} {a['size_mb']:6.1f} MB")

    if args.type in (None, "phone-fixtures"):
        fix = index.get("phone_fixtures") or []
        print("\nPhone fixtures (phone-fixtures/):")
        if not fix:
            print("  (none yet — use `python3 scripts/media.py push-phone <id> --slice 60` to create & push one)")
        else:
            for f in fix:
                print(f"  {f['id']:32s} {f['real_duration_sec']:.0f}s ({f['time_scale']:g}x)  {f['size_mb']:6.1f} MB")
    return 0


def cmd_find(args: argparse.Namespace) -> int:
    media_root = resolve_media_root()
    index = load_or_build_index(media_root)
    hit = resolve_query(index, media_root, args.query, kind_filter=args.type)
    if not hit:
        print(f"No media matching {args.query!r}", file=sys.stderr)
        return 1
    print(hit[2])
    return 0


def cmd_rebuild_index(_args: argparse.Namespace) -> int:
    media_root = resolve_media_root()
    index = build_index(media_root)
    print(
        f"Rebuilt {media_root / 'index.json'}: "
        f"{len(index['continuous'])} continuous, "
        f"{len(index['auto_clips'])} auto-clip sessions, "
        f"{len(index['phone_fixtures'])} phone fixtures."
    )
    return 0


def cmd_ingest(args: argparse.Namespace) -> int:
    media_root = resolve_media_root()
    targets: list[Path] = [Path(p) for p in args.paths]
    if args.from_downloads:
        dl = Path(args.downloads_dir).expanduser()
        found = discover_downloads_candidates(dl, args.days, media_root)
        if not found:
            print(f"No new range footage found in {dl} from the last {args.days} days.")
            return 0
        print(f"Found {len(found)} candidate(s) in {dl}:")
        for f in found:
            print(f"  - {f}")
        targets.extend(found)

    if not targets:
        print("Provide one or more paths, or pass --from-downloads.", file=sys.stderr)
        return 2

    actions = ingest_paths(
        targets,
        media_root=media_root,
        date_override=args.date,
        label=args.label,
        kind=args.kind,
        move=args.move,
        dry_run=args.dry_run,
    )
    for act in actions:
        print(f"[{act['status']}] {act['src']} -> {act['dst']}")
    if not args.dry_run:
        build_index(media_root)
        print(f"Updated {media_root / 'index.json'}")
    return 0


def cmd_duplicates(args: argparse.Namespace) -> int:
    media_root = resolve_media_root()
    groups = find_duplicates(media_root)
    if args.json:
        print(json.dumps(groups, indent=2))
        return 0
    total_mb = sum(g["reclaimable_mb"] for g in groups)
    print(
        f"Found {len(groups)} duplicate video groups (~{total_mb / 1024:.2f} GB logical duplicates; "
        f"read-only — note APFS clones share blocks until the original is removed):"
    )
    for g in groups:
        print(f"\n  {g['size_mb']:.1f} MB — keep: {g['canonical']}")
        for d in g["duplicates"]:
            print(f"    dup: {d}")
    return 0


def cmd_push_phone(args: argparse.Namespace) -> int:
    media_root = resolve_media_root()
    index = load_or_build_index(media_root)
    hit = resolve_query(index, media_root, args.query)
    if not hit:
        print(f"No media matching {args.query!r}", file=sys.stderr)
        return 1
    kind, item, src_path = hit
    scale = float(item.get("time_scale") or 1.0)
    remote_name = args.name or item["id"]
    push_src = src_path

    if args.slice is not None:
        if not src_path.is_file():
            print("--slice only applies to a single continuous video file, not an auto-clip folder.", file=sys.stderr)
            return 2
        src_slice_sec = args.slice * scale
        fixture_dir = media_root / "phone-fixtures"
        fixture_dir.mkdir(parents=True, exist_ok=True)
        out_name = f"{item['id']}_{int(args.slice)}s_{scale:g}x{src_path.suffix.lower()}"
        fixture_path = fixture_dir / out_name
        stale = (not fixture_path.is_file()) or (src_path.stat().st_mtime > fixture_path.stat().st_mtime)
        if stale or args.force:
            print(f"Creating {args.slice:g}s real-time slice ({src_slice_sec:g}s source) -> {fixture_path}")
            subprocess.run(
                [
                    "ffmpeg",
                    "-y",
                    "-v",
                    "error",
                    "-i",
                    str(src_path),
                    "-t",
                    f"{src_slice_sec:.2f}",
                    "-c",
                    "copy",
                    str(fixture_path),
                ],
                check=True,
            )
            build_index(media_root)
        push_src = fixture_path
        remote_name = fixture_path.stem

    device_id = phone_xcode_id()
    dest_rel = f"Documents/SimMedia/{remote_name}/{push_src.name}" if push_src.is_file() else f"Documents/SimMedia/{remote_name}"
    print(f"Pushing {push_src} -> phone:{dest_rel}")
    subprocess.run(
        [
            "xcrun",
            "devicectl",
            "device",
            "copy",
            "to",
            "--device",
            device_id,
            "--domain-type",
            "appDataContainer",
            "--domain-identifier",
            PHONE_BUNDLE,
            "--source",
            str(push_src),
            "--destination",
            dest_rel,
        ],
        check=True,
    )

    footage_arg = f"SimMedia/{remote_name}"
    launch_cmd = [
        "xcrun",
        "devicectl",
        "device",
        "process",
        "launch",
        "--device",
        device_id,
        "--terminate-existing",
        PHONE_BUNDLE,
        "--",
        "-footage-camera",
        footage_arg,
        "-footage-camera-time-scale",
        f"{scale:g}",
    ]
    if args.sandbox:
        launch_cmd += ["-sandbox-data", args.sandbox]
    impacts = item.get("impacts_real_sec") or []
    if args.use_labels and impacts:
        # Leave a small margin when slicing with -c copy, since stream-copy cuts on keyframes.
        actual_dur = float(ffprobe_video(push_src).get("duration_sec") or 0.0) / scale if args.slice else None
        kept = [t for t in impacts if actual_dur is None or t <= max(0.0, actual_dur - 0.5)]
        if kept:
            launch_cmd += ["-footage-camera-impacts", ",".join(f"{t:.3f}" for t in kept)]

    print("\nLaunch command:")
    print("  " + " ".join(launch_cmd))
    if args.launch:
        subprocess.run(launch_cmd, check=True)
    return 0


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description="SwingCoach local media manager")
    sub = p.add_subparsers(dest="command", required=True)

    pl = sub.add_parser("list", help="List continuous sessions, auto-clip sessions, and phone fixtures")
    pl.add_argument("--type", choices=["continuous", "auto-clips", "phone-fixtures"])
    pl.add_argument("--json", action="store_true")
    pl.set_defaults(func=cmd_list)

    pf = sub.add_parser("find", help="Print the path to a session or fixture by id, alias, date, or latest-*")
    pf.add_argument("query")
    pf.add_argument("--type", choices=["continuous", "auto-clips", "phone-fixtures"], help="Restrict match to one category")
    pf.set_defaults(func=cmd_find)

    pr = sub.add_parser("rebuild-index", help="Rescan SwingCoachMedia and write index.json")
    pr.set_defaults(func=cmd_rebuild_index)

    pi = sub.add_parser("ingest", help="Add new range footage (from Downloads or explicit path) into SwingCoachMedia")
    pi.add_argument("paths", nargs="*")
    pi.add_argument("--from-downloads", action="store_true", help="Scan ~/Downloads for recent range footage")
    pi.add_argument("--downloads-dir", default=str(Path.home() / "Downloads"))
    pi.add_argument("--days", type=int, default=14, help="Lookback window for --from-downloads (default 14)")
    pi.add_argument("--date", help="Override session date (YYYY-MM-DD)")
    pi.add_argument("--label", help="Short label for continuous video filename")
    pi.add_argument("--kind", choices=["auto", "continuous", "auto-clips"], default="auto")
    pi.add_argument("--move", action="store_true", help="Move files instead of APFS-cloning")
    pi.add_argument("--dry-run", action="store_true")
    pi.set_defaults(func=cmd_ingest)

    pd = sub.add_parser("duplicates", help="Report exact duplicate video files across local folders (read-only)")
    pd.add_argument("--json", action="store_true")
    pd.set_defaults(func=cmd_duplicates)

    pp = sub.add_parser("push-phone", help="Push a continuous session (or real-time slice) to iPhone for simulation")
    pp.add_argument("query")
    pp.add_argument("--slice", type=float, help="Optional real-time seconds slice (stream-copied into phone-fixtures/)")
    pp.add_argument("--force", action="store_true", help="Regenerate cached slice in phone-fixtures/")
    pp.add_argument("--name", help="Subfolder name under phone Documents/SimMedia/")
    pp.add_argument("--sandbox", help="Optional sandbox name passed via -sandbox-data (requires a build with sandbox support)")
    pp.add_argument("--use-labels", action="store_true", help="Pass ground-truth -footage-camera-impacts if available")
    pp.add_argument("--launch", action="store_true", help="Launch the app immediately after pushing")
    pp.set_defaults(func=cmd_push_phone)

    return p


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
