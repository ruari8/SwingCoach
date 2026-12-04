# Detector Modeling Tools

These scripts prepare and inspect the golf-object model training data.

Typical flow from the repository root:

```bash
tools/venv/bin/python detector_workbench/modeling/build_swing_frame_dataset.py
tools/venv/bin/python detector_workbench/modeling/mlx_sam3_relabel_frame_dataset.py --resume
tools/venv/bin/python detector_workbench/modeling/build_detector_training_dataset.py --overwrite
```

The relabel step runs MLX SAM3 from a clone, which brings its own packages (mlx, torchvision and others) on top of `tools/requirements.txt`:

```bash
git clone https://github.com/Deekshith-Dade/mlx_sam3.git detector_model/mlx_sam3
tools/venv/bin/pip install -e detector_model/mlx_sam3
```

The scripts read and write ignored artifacts under `detector_model/`; the scripts themselves are tracked because they define the reproducible modeling pipeline.

## Live model training record

`SwingCoach/MLModels/SwingObjectsYOLO11n.mlpackage` is the YOLO11n run `swing_objects_yolo11n_v1_960`, trained on a Mac (Apple MPS) with Ultralytics `8.4.54`, image size 960, batch 4, conservative augmentation.

Dataset `detector_model/yolo_swing_objects_v1` (from `build_detector_training_dataset.py`): 708 frames from 59 videos, split by source video (train 528 / 44, val 108 / 9, test 72 / 6). Three classes: `club_shaft`, `clubhead`, `golf_ball_candidate`. Ball boxes under 100 px or above mid-frame were dropped, at most 5 per frame; the dataset never picks the addressed ball.

| Split | Precision | Recall | mAP50 | mAP50-95 | Ball recall |
| --- | ---: | ---: | ---: | ---: | ---: |
| Validation | 0.975 | 0.886 | 0.941 | 0.770 | 0.754 |
| Held-out test | 0.973 | 0.928 | 0.960 | 0.829 | 0.896 |

The labels are SAM3 pseudo-labels, not hand labels, so these numbers are optimistic. The model finds balls; which ball is addressed is the detector's job.

The app uses the raw 960 × 960 Core ML export (`best_960_raw.mlpackage`, output `(1, 7, 18900)`) with no embedded NMS; `GolfObjectDetector.swift` letterboxes the frame, decodes boxes and runs NMS. A YOLOv8n run on the same data (test mAP50-95 0.766) was kept as a compatibility fallback and is not used.
