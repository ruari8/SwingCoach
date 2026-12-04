#!/bin/bash
# Sequential: run one replicate, grade it, next; stop after ${1:-2} replicates so each
# tracked background job stays under its time limit. One Simulator at a time.
cd /private/tmp/claude-501/-Users-ruari-Documents-Startups-SwingCoach/d863f276-88bd-4aad-a2c2-0be870c60925/scratchpad/ablation
done_now=0
for id in $(python3 -c 'import sys; sys.path.insert(0,"harness"); import run; print(" ".join(run.schedule()))'); do
  [ -f grades/$id/result.json ] && continue
  [ "$done_now" -ge "${1:-2}" ] && { echo "PAUSED after $done_now"; exit 0; }
  python3 harness/run.py --only $id
  python3 harness/grade.py $id
  done_now=$((done_now + 1))
done
echo ALL-DONE
