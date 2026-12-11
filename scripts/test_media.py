#!/usr/bin/env python3
"""Unit tests for scripts/media.py."""
from __future__ import annotations

import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import sys
sys.path.insert(0, str(Path(__file__).resolve().parent))
import media  # noqa: E402


class MediaScriptTests(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.media_root = self.root / "SwingCoachMedia"
        (self.media_root / "sessions" / "continuous").mkdir(parents=True)
        (self.media_root / "sessions" / "auto-clips").mkdir(parents=True)
        (self.media_root / "phone-fixtures").mkdir(parents=True)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_infer_label_id_and_dates(self) -> None:
        self.assertEqual(media.infer_label_id("2026-08-30_v3-test15.mp4"), "test15")
        self.assertEqual(media.infer_label_id("2026-05-29_v3-test04.mp4"), "test4")
        self.assertEqual(media.infer_label_id("2026-08-31_unseen-test19.mp4"), "test19")
        self.assertIsNone(media.infer_label_id("2026-11-06_range.mov"))

        p = self.root / "swingcoach_001_dtl_20261115_132242.mp4"
        p.write_bytes(b"x")
        self.assertEqual(media.infer_date_from_path(p), "2026-11-15")

        p2 = self.root / "2026-11-06_range.mov"
        p2.write_bytes(b"x")
        self.assertEqual(media.infer_date_from_path(p2), "2026-11-06")

    def test_ingest_classifies_mixed_range_folder(self) -> None:
        dl = self.root / "Downloads" / "20:12_range_session"
        dl.mkdir(parents=True)
        clip = dl / "swingcoach_001_dtl_20261220_101500.mp4"
        clip.write_bytes(b"clip-bytes")
        long_mov = dl / "IMG_9999.MOV"
        long_mov.write_bytes(b"long-bytes")
        meta = dl / "metadata 2.json"
        meta.write_text("{}")
        diag = dl / "capture-diagnostics.jsonl"
        diag.write_text("{}\n")

        def fake_probe(path: Path):
            if "img_9999" in path.name.lower():
                return {"duration_sec": 1200.0, "fps": 30.0, "width": 1920, "height": 1080, "codec": "hevc"}
            return {"duration_sec": 23.2, "fps": 28.0, "width": 1920, "height": 1080, "codec": "h264"}

        with mock.patch.object(media, "ffprobe_video", side_effect=fake_probe):
            actions = media.ingest_paths([dl], media_root=self.media_root)
            idx = media.build_index(self.media_root, repo=self.root)

        self.assertEqual(len(actions), 4)
        self.assertTrue((self.media_root / "sessions/continuous/2026-12-20_img_9999.mov").is_file())
        self.assertTrue((self.media_root / "sessions/auto-clips/2026-12-20/swingcoach_001_dtl_20261220_101500.mp4").is_file())
        self.assertTrue((self.media_root / "sessions/auto-clips/2026-12-20/metadata.json").is_file())
        self.assertTrue((self.media_root / "sessions/auto-clips/2026-12-20/capture-diagnostics.jsonl").is_file())

        self.assertEqual(len(idx["continuous"]), 1)
        self.assertEqual(idx["continuous"][0]["time_scale"], 8.0)
        self.assertEqual(len(idx["auto_clips"]), 1)
        self.assertEqual(idx["auto_clips"][0]["clip_count"], 1)
        self.assertTrue(idx["auto_clips"][0]["has_diagnostics"])
        self.assertTrue(idx["auto_clips"][0]["has_metadata"])

    def test_resolve_query_aliases_and_latest(self) -> None:
        c1 = self.media_root / "sessions/continuous/2026-08-30_v3-test15.mp4"
        c2 = self.media_root / "sessions/continuous/2026-11-06_range.mov"
        c1.write_bytes(b"a")
        c2.write_bytes(b"b")
        a1 = self.media_root / "sessions/auto-clips/2026-11-15"
        a1.mkdir()
        (a1 / "swingcoach_001_dtl_20261115_130000.mp4").write_bytes(b"c")

        with mock.patch.object(media, "ffprobe_video", return_value={"duration_sec": 600.0, "fps": 30.0}):
            idx = media.build_index(self.media_root, repo=self.root)

        hit_alias = media.resolve_query(idx, self.media_root, "test15")
        self.assertIsNotNone(hit_alias)
        self.assertEqual(hit_alias[2], c1)

        hit_latest = media.resolve_query(idx, self.media_root, "latest-continuous")
        self.assertIsNotNone(hit_latest)
        self.assertEqual(hit_latest[2], c2)

        hit_auto = media.resolve_query(idx, self.media_root, "latest-auto")
        self.assertIsNotNone(hit_auto)
        self.assertEqual(hit_auto[2], a1)

    def test_discover_downloads_skips_already_ingested(self) -> None:
        dl = self.root / "Downloads"
        dl.mkdir()
        already = dl / "IMG_1111.MOV"
        already.write_bytes(b"same-size-bytes")
        (self.media_root / "sessions/continuous/2026-12-10_old.mov").write_bytes(b"same-size-bytes")

        short_img = dl / "IMG_2222.MOV"
        short_img.write_bytes(b"tiny-personal-clip")

        fresh = dl / "12:12_range_session"
        fresh.mkdir()
        (fresh / "swingcoach_001_dtl_20261212_120000.mp4").write_bytes(b"brand-new-clip-data")

        cands = media.discover_downloads_candidates(dl, days=7, media_root=self.media_root)
        self.assertEqual(cands, [fresh])

    def test_resolve_media_root_env_override(self) -> None:
        with mock.patch.dict(os.environ, {"SWINGCOACH_MEDIA_ROOT": str(self.media_root)}):
            self.assertEqual(media.resolve_media_root(repo=self.root), self.media_root.resolve())


if __name__ == "__main__":
    unittest.main()
