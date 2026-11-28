#!/bin/bash
# Regenerate shared/golden/*.json from the Swift core. Run after changing FollowCam/Core,
# then port the same change to android/.../core and run the Android unit tests.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BIN="$(mktemp -d)/golden"
swiftc -O -o "$BIN" "$ROOT/shared/tools/golden/main.swift" \
  "$ROOT/FollowCam/Core/CropSolver.swift" "$ROOT/FollowCam/Core/Smoothing.swift" \
  "$ROOT/FollowCam/Core/MotionEnergy.swift" "$ROOT/FollowCam/Core/BeatDetector.swift"
"$BIN" "$ROOT/shared/golden"
