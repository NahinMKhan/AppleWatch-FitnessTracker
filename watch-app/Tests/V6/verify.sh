#!/bin/bash
# From the repo root on a Mac, optionally pass local .motion or .csv files for replay.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../../.."
A=watch-app/FitnessTracker
W="$A/Watch"
B="$(mktemp -d "${TMPDIR:-/tmp}/watchml-v6.XXXXXXXX")"
trap 'rm -rf "$B"' EXIT
echo "Building local V6 tests in $B"
echo "8e31ed0046b087e0605f245bae798face2f6b724ce0af93ba8b72bf99db97568  $W/MotionNet.bin" | shasum -a 256 -c -
xcrun swiftc -O "$W/Recording.swift" "$W/ExerciseLibrary.swift" watch-app/Tests/main.swift -o "$B/unit"
"$B/unit"
xcrun swiftc -O "$A/Exercises.swift" "$A/LiveStatus.swift" "$A/Phone/History.swift" "$W/Recording.swift" \
  watch-app/Tests/History/main.swift -o "$B/history"
"$B/history"
xcrun swiftc -O "$W/SetTracker.swift" "$W/SetRecount.swift" watch-app/Tests/V3B/main.swift -o "$B/v3b-parity"
"$B/v3b-parity"
xcrun swiftc -O "$W/SetTracker.swift" "$W/SetRecount.swift" watch-app/Tests/V6/main.swift -o "$B/v6-parity"
"$B/v6-parity"
xcrun swiftc -O "$W"/{Recording,MotionNet,SetTracker,SetRecount,OtherArm,PersonalMemory,WorkoutEngine,SetLog,MotionWatch,MotionArchive}.swift \
  "$A/Exercises.swift" watch-app/Tests/Workout/main.swift -o "$B/workout"
"$B/workout" "$W/MotionNet.bin" "$@"
echo "WatchML V6 checks passed."
