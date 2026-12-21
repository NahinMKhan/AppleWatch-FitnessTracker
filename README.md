# AppleWatch-FitnessTracker

The goal is to recognize strength exercises, count reps and log sets
offline from Apple Watch motion. The demo should take under three minutes.

## Status

The watch records labeled sets locally. Phone transfer, training and
automatic logging are planned. Similar wrist movements can be hard to distinguish,
especially during leg exercises when the wrist stays still.

## Folder guide

- `watch-app/` holds the Xcode project, iPhone app, watch app and final Core ML model.
- `ml/src/` holds Python training and export scripts.
- `ml/notebooks/` holds exploratory notebooks.
- `data/raw/` stores original recordings locally.
- `data/processed/` stores derived training windows locally.
- `docs/` holds design notes and diagrams.

## How to run

After cloning, run `mkdir -p data/raw data/processed` from the repo root.
Open `watch-app/FitnessTracker/FitnessTracker.xcodeproj`.
Choose your signing team for both apps. Run the iPhone app on your iPhone,
then select the watch app scheme and run it on the paired Apple Watch.
For a simulator check, select the FitnessTracker Watch App scheme and a
watchOS 10 or newer simulator. The companion requires iOS 17 or newer.

## Check the recorder

1. On a physical watch, tap the exercise name and choose Bicep Curl.
   Tap Start set and allow motion access if prompted. Keep the app open
   and move your wrist for 10 seconds.
2. Check that the label stays fixed and the sample count increases. Tap
   End set. The summary should confirm roughly 500 samples saved. The
   requested rate is 50 Hz. Actual timing can vary.
3. Repeat with Rest and Walking under Other activities. Each timer and
   count should restart at zero. Backgrounding the app ends the set
   and saves available samples.
4. Without device motion, including on simulators without sensors, expect
   Timer only and no CSV. A zero count means no samples have arrived.

## Recording format

Watch/SetView.swift controls the timer and exercise picker.
Watch/MotionRecorder.swift buffers the set in memory until it ends, then
writes one UTF-8 CSV per nonempty set in the watch app's Documents
directory. The filename is a UUID. A forced quit can lose an active set.

Each row contains the fixed label, Core Motion timestamp in seconds since
boot, three axes of user acceleration in g (gravity removed), and three
axes of rotation rate in radians per second. Subtract the first timestamp
to get elapsed sample time. Check for gaps before training.

The phone does not receive files yet. Once export is available, keep
original CSVs in `data/raw/` and derived windows in `data/processed/`.

Manual labels are for training. The eventual workout mode should infer
the exercise automatically. Keep entire sessions together when splitting
training and test data. Back up recordings separately from Git.
