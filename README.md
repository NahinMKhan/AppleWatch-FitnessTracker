# AppleWatch-FitnessTracker

The goal is to recognize strength exercises, count reps and log sets
offline from Apple Watch motion. The demo should take under three minutes.

## Status

The watch app has an exercise picker and a set timer. The phone shows an
empty recordings screen. Recording, training and automatic logging are planned. Similar wrist movements can be hard to distinguish,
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

## Try the timer

Pick Biceps curl and tap Start set. Check that the label stays fixed and
the time advances. Tap End set. Pick Rest, then Walking, and repeat.
Each interval should start at zero. Ending a set discards its timer.

## How it works

- Watch/WatchApp.swift opens SetView as the watch's first screen.
- Watch/SetView.swift keeps the selected label and an optional start date
  in SwiftUI state. A missing date means idle. Starting sets the date,
  so SwiftUI replaces the picker with a timer. Ending clears the date.
- Phone/PhoneApp.swift opens the companion's empty recordings screen.
- FitnessTracker.xcodeproj/project.pbxproj assigns each Swift file to its
  target and embeds the watch app inside the phone app.

## How to record data (planned)

1. Choose an exercise, rest or walking on the watch.
2. Tap Start set, perform the activity, then tap End set.
3. Share the CSV from the iPhone to your Mac and save it in `data/raw/`.
4. Keep original files intact. Write processed windows to `data/processed/`.

Manual labels are for training. The eventual workout mode should infer
the exercise automatically. Keep entire sessions together when splitting
training and test data. Back up recordings separately from Git.
