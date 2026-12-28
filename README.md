# AppleWatch-FitnessTracker

The goal is to recognize strength exercises, count reps and log sets
offline from Apple Watch motion. The demo should take under three minutes.

## Status

The watch records motion and set labels for reps-in-reserve (RIR) training.
The paired iPhone receives CSVs and exports them through the share sheet.
All 15 Auto Detect exercises show live rep estimates in either mode. Other rep counts and RIR are entered manually. Similar wrist movements can be hard to distinguish,
especially during leg exercises when the wrist stays still.

## Folder guide

- `watch-app/` holds the Xcode project, iPhone app, watch app and bundled RecoFit and MM-Fit model.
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

## Digital Crown

Turn the Crown on the setup screen to select Auto Detect, a lift, Rest or
Walking. The green title is the active choice. Tap **Start set** to record.
Tap the title to browse in a wheel instead. In a wheel, rotate to a value
and tap **Done** to apply it. Swipe back to cancel. The Crown scrolls the
review and session screens and adjusts weight, reps, reps left and stop reason.
Pressing the Crown leaves the app. It does not confirm a selection.

## Auto Detect (beta)

Start a set without choosing a lift. Perform one exercise per set and tap
**End set** when finished. Allow about 7 seconds for the original four movements
and 9 seconds for the other eleven, sometimes longer if the signal is ambiguous.

- Original four: Bicep Curl, Lateral Raise, Shoulder Press, Overhead Tricep Extensions.
- New: Squats, Lunges, Push Ups, Dumbbell Rows, Sit Ups, Jumping Jacks, Chest Press
  (rack), Dips, Kettlebell Swings, Burpees and Russian Twists.

The last stable suggestion
stays visible during rest. If there's no match, choose the exercise at review.
Tap a suggested exercise to correct it. Weight and reps are optional in this mode.
The watch counts all 15 movements from the start and enables taps after
recognition without replaying earlier taps. Changing the label at review
loads that exercise's estimate for complete sets. Confirm or edit the count.
For taps from the first rep, select the exercise in Data Collection.
Heart rate recording disables taps in both modes.
Save confirms the label. Other movements may look similar, so check the guess.

Tap **Data Collection** to return to the full labeling flow below. From
collection, turn the Crown back to **Auto Detect** at the top.
The watch remembers the selected mode. Both modes work offline.

[Training, validation and limitations](ml/README.md)

## Teach the watch

Open **… → My exercises** to add a new name. Select it in Data Collection,
record a set, check the reps, switch on **Teach watch** and save. Repeat with
a second set. Use consistent technique and at least 10 seconds of movement.
You can also teach existing exercises after correcting the label in Auto Detect.
Use **Teach watch** on each example you want to contribute. Saving alone never
trains on an unchecked guess.

The watch compares incoming motion with the closest two examples per label.
It keeps up to six recent summaries per exercise per participant, locally.
For custom exercises, confirmed counts help select a live counter from the eleven
new profiles. The first estimate uses the row counter. Similar movements can
still be confused and counting requires repeated wrist motion. **Forget examples**
resets that participant's learning, preserving names and workouts. Saved workout
CSVs including custom names and raw motion still transfer to the paired phone.

## Data Collection

1. Open the iPhone app once. On the watch, tap **Set 1 …** to see the
   session and participant. The first session is created automatically.
   Use **New workout** at the start of each later workout. Use **Add
   participant** or select a previous ID when switching lifters. This
   starts a new session. The watch shows six-character ID prefixes.
2. Tap the exercise name, choose a lift and tap **Weight**. Turn the
   Digital Crown or tap +/− to adjust in half-pound steps. Use 0 for
   bodyweight. For consistent
   labels use the weight of one dumbbell, total loaded bar weight, or
   the machine's selected weight. The watch remembers each participant's
   last load per lift. Check it before every set.
3. Tap **Start set**. With a new exercise the app prompts for weight
   first. Allow Motion and Workouts when prompted.
   Wait for motion to start. For **Bicep Curl**, lower your watch arm to your side first.
   Curl up past horizontal, then lower fully. The count advances on the return.
   For lateral raises, start with your arm down and return it to your side.
   For overhead tricep extensions, start extended, bend and extend again.
   Shoulder presses use vertical acceleration with an upright forearm.
   Slow presses and partial movements can be missed.
   Use **Edit reps** to correct the estimate before saving. Short movements,
   different arm angles and unrelated wrist movements can affect the count. The watch runs a
   HealthKit session until **End set**, including while your wrist is down.
   Avoid starting another workout at the same time. If the review warns
   about missing motion, repeat the set before using it for training.
4. Tap **Reps** or **Edit reps** and confirm the number of completed reps, excluding any
   failed attempt. Enter your estimated reps left (0–4, 5+ or Unsure),
   select why you stopped and tap **Save**. Choose **Failed next rep** only
   for an actual unsuccessful attempt. A self-reported 0 alone does not
   establish that an attempt failed. Rest and Walking save automatically
   without lifting labels.
5. The set number advances per exercise. The session menu shows rest since
   the last saved lift ended. Time spent reviewing counts toward rest.
   Rest and Walking intervals don't reset it.
6. The phone groups recordings by session. Tap a recording, **Export**
   beside a session, or **Export all**, then AirDrop to your Mac. Keep the
   original CSVs in `data/raw/`. The set menu shows pending deliveries
   and offers retry or resend. Existing watch CSVs also sync. Originals
   remain in the watch's Documents directory after phone receipt.

**Heart rate** is off by default. Enable it in the session menu and grant
read access to include available HealthKit samples in the exported CSV.
The session does not save a workout to Health. Readings may be sparse or
absent. Switching participants turns this option off.

Use physical paired devices for motion and WatchConnectivity file delivery.
A simulator with no motion cannot start recording.
An active set is buffered in memory. After a nonempty set ends, a draft
persists through review until saved or discarded.

## Training CSV

Each nonempty saved interval produces one `<set_id>.csv` with a header and
one row per motion sample. The watch requests 50 Hz. Check actual timing
and gaps with `elapsed_s`. The first eight-column recorder format still
exports, with no RIR labels. New lifting sets use lb. Previously saved
files and drafts retain their original units.

| Columns | Meaning |
| --- | --- |
| `participant_id`, `session_id`, `set_id` | UUIDs for grouping and deduplication |
| `label`, `weight`, `unit`, `set_number` | Activity, external load and set within exercise |
| `start_utc`, `end_utc`, `rest_s` | ISO timestamps and seconds since previous lift, blank for first lift |
| `end_trigger` | manual, motion_gap, motion_error, workout_interrupted, workout_error or legacy background |
| `recording_mode`, `suggested_exercise` | auto or collection and original model suggestion, if any. The label column holds the user-accepted exercise. Older files omit these fields. |
| `completed_reps`, `reported_rir`, `stop_reason` | Set-level labels. Treat 5+ as a lower bound and unknown as missing |
| `uptime_s`, `elapsed_s` | Core Motion timestamp and seconds since set start |
| `ax_g` … `az_g`, `gx_rad_s` … `gz_rad_s` | User acceleration in g and rotation rate in rad/s |
| `gravity_x_g` … `gravity_z_g`, `qx` … `qw` | Gravity in g and Core Motion attitude quaternion |
| `heart_rate_bpm`, `heart_rate_elapsed_s` | Latest available in-set pulse and its time. Repeated timestamps refer to one reading |

Review interrupted sets before training. Keep the outcome columns and full
set duration out of live prediction features. Split by session, or by
participant when testing generalization to new lifters. Back up recordings
separately from Git.
