# AppleWatch-FitnessTracker

The goal is to recognize strength exercises, count reps and log sets
offline from Apple Watch motion. The demo should take under three minutes.

## Status

Start a workout once and lift. The watch finds each set, names the exercise,
counts reps and times rest, all offline. When it isn't sure of a name it logs its
best guess with a **?** and asks. Workouts can be saved to Apple Health. The paired
iPhone keeps a workout history, shows progress per exercise and exports the raw CSVs.
No wrist sensor is right every time. See [how it works](docs/how-it-works.md), with
drawings, and [measured accuracy](ml/README.md#accuracy).

## Folder guide

- `watch-app/` holds the Xcode project, iPhone app, watch app and the bundled motion network.
- `ml/src/` holds Python training and export scripts.
- `ml/notebooks/` holds exploratory notebooks.
- `data/raw/` stores original recordings locally.
- `data/processed/` stores derived training windows locally.
- `docs/` holds design notes and diagrams.

## How to run

After cloning, run `mkdir -p data/raw data/processed` from the repo root.
Open `watch-app/FitnessTracker/FitnessTracker.xcodeproj`.
Choose your signing team for all three targets (iPhone app, watch app and Live Activity). Run the iPhone app on your iPhone,
then select the watch app scheme and run it on the paired Apple Watch.
For a simulator check, select the FitnessTracker Watch App scheme and a
watchOS 10 or newer simulator. The companion requires iOS 17 or newer.

## Digital Crown

In **Data Collection**, turn the Crown on the setup screen to select a lift, Rest or
Walking. The green title is the active choice. Tap **Start set**.
Tap the title to browse in a wheel instead. In a wheel, rotate to a value
and tap **Done** to apply it. Swipe back to cancel. The Crown scrolls the
review and session screens and adjusts weight, reps, reps left and stop reason.
Pressing the Crown leaves the app. It does not confirm a selection.

## Hands-free workout

1. Tap **Start workout**, or ask Siri to start one. Allow Motion, Health and
   notifications the first time.
2. Lift. The exercise name and rep count appear after about four reps. Earlier
   reps in the set are included. The count can change by a rep as the rhythm
   becomes clear.
3. Stop. About five seconds after the last rep the set is logged and rest starts
   timing. Tap the rest time to change the alert for that exercise. **Settings → Rest alert**
   (the gear on the start screen) sets it for all others.
4. Swipe right and tap **End**. Check the sets, then tap **✓** to save. Swiping left shows what's playing.

Nothing between start and end needs a tap. While resting you can correct a set:

- **−** and **+** change the reps. An orange "or 9?" means the watch was torn between two
  counts, usually because the first or last movement may not have been a rep. Tap the number to
  take the other one. Otherwise a tap on it opens a dial.
- Tap the name to change it. The likely names come first, and one tap picks.
- **Last time** shows the reps and weight of the same set in your previous workout while
  lifting, and **Next** shows it for the coming set while resting. Sets still marked **?** when you saved, and
  later changes on the iPhone, are not included.

The strong taps differ, so you don't need to look:

| Taps | Meaning |
| --- | --- |
| One | Set logged |
| Two | Set logged with a best guess. If the name on the green button is right, tap it. Otherwise tap another one |
| Three | Rest is over |
| Four | Tracking stopped. Look at the watch |

You can feel each of them under **Settings → Try the taps**.

The same question isn't tapped twice in a row, because one answer usually settles both
sets. An unanswered guess stays in your workout with a **?**. You can settle it in the
summary or later on the iPhone. Every name you pick, confirm or correct teaches the
watch how you perform that exercise. Names you leave alone never do.

- **Weight** can't be sensed, so the watch reuses your last weight for each lift. While it says
  **Add weight** in green, one entry fills every set of that exercise.
- **Each side** is for one arm at a time, when the other arm does the same reps. The reps are
  shown as "10 a side" and count twice in the totals. Your choice is remembered for the next
  sets of that exercise. After rows, kickbacks and similar lifts the watch often notices the
  other arm by itself: it shows **Other arm…**, turns Each side on and starts your rest when
  that arm is done. It can't notice an arm that rests completely still, as in one-arm cable
  raises or curls, so tap **Each side** once for those.
- **Reps left?** notes how many more you could have done. The watch can't measure that. It
  does tell you when your last reps were clearly slower, which often means you were close.
- **Other wrist?** If you lend the watch to someone who wears it on the other arm, swipe right
  and tap **Left wrist** to change it. An orange hint reminds you after a few minutes.
- **Not tracking** means the motion sensors stopped. The app keeps restarting them.
- **Leg press** and other lifts that keep the wrist still are added with **Add set**, one swipe to the right.
- **Heavy sets** of two or three reps are usually logged. Singles usually have to be added.
- **Forgot to stop?** The watch asks after 15 quiet minutes. After 30 it ends and saves
  the workout with the time of your last set. **Keep going** starts the wait again.
- **Crashes** don't lose sets. Finished sets are kept on disk until you save.

In **Settings** you can turn on a light tap for every rep, or turn off **Save to Apple
Health**. Heart rate recording for CSVs disables the taps for reps.

The network knows 28 exercises. How your forearm is turned also tells hammer and reverse
curls from bicep curls. Cable crunches feel like a pulldown to the watch, so tap the name
once and it learns yours. Chest press variants share one name, as do other grips and
machines that move the wrist the same way. Exercises that keep the wrist
still, such as leg press, can't be detected.

[Training, accuracy and limitations](ml/README.md)

## iPhone

**Home** lists every workout with its sets, total weight and records. Tap a set
to fix its name, reps or weight, or add a set you missed. A weight also fills the exercise's other
sets without one, and a new name can go to all of them. **Confirm** beside a name marked **?** says
the guess was right. Swipe a set left to delete it. Names you change or confirm are sent back to
the watch, which learns from them. Typing a weight confirms nothing.

During a workout on the watch, Home shows the current exercise, reps and rest, and you can
fix finished sets there. If you open the iPhone app during the workout, the lock screen shows
it too. The watch reports changes at once and otherwise once a minute.

**+ → Log on iPhone** is for a workout without the watch. What you type is kept until you
save it, also when the app closes.

**Profile** has your training time and, under **Exercise progress**, a chart of top weight, most
reps or volume for each exercise. The watch gives each lifter an ID, and a new one after its
app was installed again. The iPhone asks whose workouts they are. Tap your name to change the answer.

**Profile → Recording exports** has the raw motion files. Exports include your
corrections. **Whole workouts** has everything the watch recorded, including sets it missed, with a
log of how the sensors behaved. Share one if tracking went wrong.
Deleting the files there keeps your history. The watch removes its own copy 30 days
after the phone confirms receiving it.

## Teach the watch

Open **Settings → My exercises** to add a new name. In a hands-free workout, pick that
name for a set to teach it. Or select it in Data Collection, record a set of at
least 10 seconds, check the reps, switch on **Teach watch** and save.

The watch keeps up to six recent summaries per exercise per participant, locally,
and compares each new set with the closest two. An app update with a new network
starts this learning again. In Data Collection, confirmed counts help select a
live counter for custom exercises. **Forget examples** resets that participant's
learning, preserving names and workouts. Saved workout CSVs including custom names
and raw motion still transfer to the paired phone.

## Data Collection

Open it under **Settings → Advanced**. The arrow beside the weight leads back.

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
   Wait for motion to start. For curls, lower your watch arm to your side first.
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
6. On the phone, **Profile → Recording exports** groups files by session. Tap a recording, **Export**
   beside a session, or **Export all**, then AirDrop to your Mac. Keep the
   original CSVs in `data/raw/`. The set menu shows pending deliveries
   and offers retry or resend. Existing watch CSVs also sync.

**Heart rate** is off by default. Enable it in the session menu and grant
read access to include available HealthKit samples in the exported CSV.
Data Collection does not save a workout to Health. Readings may be sparse or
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
| `end_trigger` | manual, motion_gap, motion_error, workout_interrupted, workout_error, auto (found in a hands-free workout) or legacy background |
| `recording_mode`, `suggested_exercise` | auto, collection or manual, and original model suggestion, if any. A manual set was added by hand and has one row without motion. The label column holds the user-accepted exercise. Older files omit these fields. |
| `label_confirmed` | 1 if the person chose the name, 0 if an automatic name was never checked, blank in Data Collection |
| `name_sure` | 1 if the watch was confident in an automatic name, 0 if it was guessing |
| `each_side` | 1 if the other arm did the same number of reps, blank in Data Collection |
| `last_reps_slower_percent` | How much longer the last two reps took than the early ones, blank when it isn't clear |
| `completed_reps`, `reported_rir`, `stop_reason` | Set-level labels. Treat 5+ as a lower bound and unknown as missing |
| `uptime_s`, `elapsed_s` | Core Motion timestamp and seconds since set start |
| `ax_g` … `az_g`, `gx_rad_s` … `gz_rad_s` | User acceleration in g and rotation rate in rad/s |
| `gravity_x_g` … `gravity_z_g`, `qx` … `qw` | Gravity in g and Core Motion attitude quaternion |
| `heart_rate_bpm`, `heart_rate_elapsed_s` | Latest available in-set pulse and its time. Repeated timestamps refer to one reading |

Review interrupted sets before training. Don't train on names with
`label_confirmed` 0. Reps in hands-free sets may also be uncorrected estimates. Keep the outcome columns and full
set duration out of live prediction features. Split by session, or by
participant when testing generalization to new lifters. Back up recordings
separately from Git.
