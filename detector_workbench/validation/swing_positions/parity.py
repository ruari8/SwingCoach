#!/usr/bin/env python3
"""Compare the app's swing positions (harness.swift JSON) with the training
pipeline on the same clips: Vision pose on every frame (detectSwings
vision_pose_extract), dataset.py features, PyTorch tcn_body_v3, monotonic
decode. Run with the detectSwings venv; build the harness as harness.swift's header says.

  parity.py <detectSwings dir> <vision_pose_extract binary> <harness out-dir> <timeScale> <clip.mp4>...
"""
import json
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np
import torch

detect_swings, extractor, harness_out, time_scale = Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3]), float(sys.argv[4])
sys.path.insert(0, str(detect_swings / "event_model"))
from dataset import build_features, resample_indices  # noqa: E402
from model import TCNSpotter, decode_monotonic  # noqa: E402

nets = []  # the shipped model averages three
for state in torch.load(detect_swings / "event_model/runs/tcn_body_v3/ens.pt", map_location="cpu", weights_only=False)["states"]:
    hidden, in_dim, _ = state["proj.weight"].shape
    nets.append(TCNSpotter(in_dim=in_dim, hidden=hidden))
    nets[-1].load_state_dict(state)
    nets[-1].eval()

for clip in sys.argv[5:]:
    with tempfile.NamedTemporaryFile(suffix=".bin") as tmp:
        subprocess.run([extractor, clip, tmp.name], check=True, capture_output=True)
        raw = np.fromfile(tmp.name, dtype=np.float32).reshape(-1, 19, 3)
    lm = np.zeros((len(raw), 19, 4), np.float32)
    lm[:, :, :2] = raw[:, :, :2]
    lm[:, :, 3] = raw[:, :, 2]
    # Resample first, as the app does: speeds are per 30 fps slot.
    idx = resample_indices(len(raw), 30.0, time_scale)
    feats = build_features({"lm": lm[idx], "ok": raw[idx, :, 2].max(axis=1) > 0})
    with torch.no_grad():
        x = torch.from_numpy(feats[:, :in_dim]).unsqueeze(0)
        logits = torch.stack([net(x)[0] for net in nets]).mean(0).numpy()
    reference = [int(x) for x in decode_monotonic(logits)]
    app = json.load(open(harness_out / f"{Path(clip).stem}.json"))["positions"]
    app_slots = [round(p["clipTime"] / time_scale * 30) for p in app]
    print(Path(clip).name)
    print("  training pipeline:", reference)
    print("  app              :", app_slots)
    print("  difference       :", [a - b for a, b in zip(app_slots, reference)])
