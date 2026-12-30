# Watch exercise recognition

One small streaming network turns wrist motion into sets, names and reps. The
same code path runs on the watch and in the command line replay.

## How it works

For a plain-language version with drawings, see [how the watch recognizes your workout](../docs/how-it-works.md).

| Step | Python | Watch |
| --- | --- | --- |
| Turn motion to a common wrist frame | `frames.py` | `WristFrame` |
| Network: is a set under way, which exercise, did a rep just end | `model.py` | `MotionNet.swift` |
| Open and close sets, count reps by rhythm | `decode.py` | `SetTracker.swift` |
| Notice the other arm working after a set | `otherarm.py` | `OtherArm.swift` |
| How the forearm is turned, to tell curls and pushdowns apart | `grip.py` | `Grip` |
| Combine with this person's confirmed sets | | `PersonalMemory.swift` |

Input is total acceleration and rotation at 25 Hz. Output comes every 0.16 s and
uses only past motion. The network has about 1.1 million weights and ships as
`MotionNet.bin`. No raw recordings are included in the app.

A set opens when the network is confident that exercise is under way, and is kept
after four reps. A set that ends after two or three is kept only if its name is likely and
its reps are clear, form a convincing rhythm or took eight seconds, or if it repeats the
previous exercise. Reps from the previous 20 seconds are recovered. Five quiet seconds close
the set.

Counting picks the peaks that form the steadiest sequence, so a weak rep on the beat counts
and a bump between reps doesn't. Two peaks in a row also need similar motion before them.
Lifting and lowering move in opposite directions, so a slow rep with a peak for each half
is still one rep. When a set of five or more closes, the first and last rep are scored by
how well their motion and peak fit the rest, and one is dropped if the two score too low
together. A narrow result is shown as a second possible count.

The name comes from evidence averaged over the set, the last exercise and up to six
confirmed sets per exercise. Below 80% the watch logs its best guess and asks. It also asks
above that if another name has at least 5% and the person never confirmed the first one, or
never confirmed the other and the set matches their own poorly. When the exercise changes, it
also asks if two exercises they confirmed look alike.

The public labels call every curl "Bicep Curl", so gravity picks between Bicep, Hammer and Reverse Curl
by which way the palm faces while the hand is above the elbow. It also counts against names whose grip
doesn't fit, by at most 20 to 1. Cable crunches look like a pulldown to a wrist, and a flat bench press
like a machine press, so those are only offered as a second guess and learned from an answer.

## Accuracy

Hands-free results on people who were not in training. Nobody told the network
when a set began or what it was. "Named" uses its first guess. BigThree100 and CrossFit
files stop on the last rep, so three seconds of a still arm were added to those.

| Source | Sets | Found | Named | Reps exact | Reps within one |
| --- | ---: | ---: | ---: | ---: | ---: |
| BigThree100, Apple Watch barbell lifts | 228 | 100% | 99% | 80% | 98% |
| MM-Fit, whole workouts | 278 | 100% | 97% | 77% | 97% |
| RecoFit, whole gym sessions | 290 | 98% | 92% | 71% | 90% |
| MyoGym, 30 gym exercises | 61 | 100% | 85% | 56% | 83% |
| CrossFit | 61 | 98% | 98% | 61% | 95% |
| uLift, barbell and dumbbell sessions | 306 | 99% | 96% | 84% | 95% |

- False sets: 42 in 34 hours of rest, walking and daily activities, about one an hour. Some
  come from exercise that the datasets don't label.
- Checking the first and last rep raised exact counts from 70% to 74% over all sources, with
  within one at 92 to 93%. About one correction in three makes a count worse.
- The other arm: after 23 one-arm rows and kickbacks the watch noticed it 19 times, with no
  false alarm in 177 other sets. Curls are left out, because they caused all false alarms in
  an earlier version. In a later gym session it noticed none of five one-arm cable raises
  and hammer curls, because the resting arm didn't move.
- Heavy sets: with 534 real sets cut to the first or last few reps, the watch logged 89% of
  triples, 60% of doubles and 4% of singles. These are simulated.
- A set appears on screen a median 9 seconds after it starts.
- When a name is shown instead of a question, it is right 97 to 100% of the time in
  these sources. That happens for 74 to 100% of sets, depending on the source.
- Exercises and grips missing from training are much harder. On 148 sets from one
  unseen Apple Watch lifter doing cable and incline variants, an earlier network named
  55% and counted 73% within one. After learning from each corrected set, naming
  reached about 85%. That lifter is now part of the training data.

The previous detector on the same unseen Apple Watch sets, where it supports the
exercise and with a tap at the start and end of each file:

| Source | Sets | Named, old | Named, new | Named and within one, old | New |
| --- | ---: | ---: | ---: | ---: | ---: |
| BigThree100 | 151 to 152 | 46% | 98% | 38% | 97% |
| Unseen lifter, earlier network | 98 | 22% | 43% | 3% | 36% |

These sources were scored several times during development, so expect somewhat lower
results in your gym. Weights shipped here were finally tuned with sets exported from
this app, which are excluded from the tables.

## Data

Datasets were used as published by their authors. Check permission before a
commercial release, especially where no license is stated.

| Dataset | People | Used for | License |
| --- | --- | --- | --- |
| [RecoFit](https://github.com/microsoft/Exercise-Recognition-from-Wearable-Sensors) | 94 | Whole gym sessions | CDLA Permissive 2.0 |
| [MM-Fit](https://mmfit.github.io) | See authors' split | 21 whole workouts, both wrists | None stated for sensor data |
| [MyoGym](https://core.ac.uk/works/9929794) | 10 | 30 gym exercises | None stated |
| [CrossFit, Soro et al.](https://doi.org/10.3390/s19030714) | Not given | 10 functional exercises | None stated |
| [BigThree100](https://digital-media-lab.uni-bremen.de/BigThree100/) | 98 | Barbell lifts on Apple Watch | CC BY 4.0 |
| [CaRa](https://github.com/bbvisual/CaRaCount) | 10 | Extra rep counts | CC BY 4.0 |
| [Gym Workout IMU](https://www.kaggle.com/datasets/shakthisairam123/gym-workout-imu-dataset) | 1 | 21 exercises on Apple Watch | MIT, per its listing |
| [uLift](https://github.com/JeiKeiLim/uLift-dataset) | 35 | Barbell and dumbbell sets, no gyroscope | None stated |
| [WISDM](https://archive.ics.uci.edu/dataset/507) | 51 | Daily activities, so they aren't counted | Check the UCI page |

Most sources are split by person. The CrossFit files don't identify lifters, so
the same person may appear on both sides of that split.
Rep positions aren't labelled in any dataset. `align.py` finds them from the count
alone. `realign.py` and `agree.py` then refine them with two trained networks and
leave out sets where the two disagree by a whole rep.

## Train

Use Python 3.12 with NumPy 2.6.0, SciPy 1.18.1, pandas 3.1.2 and PyTorch 2.16.0.
Keep all data outside Git. An Apple M1 Max trains one network in about 20 minutes.
From `ml/src/seamless`, with `D` as the data folder:

```sh
# Repeat for each source: recofit mmfit myogym applewatch bigthree crossfit cara wisdm ulift
python sources.py recofit $D/raw/multi.mat $D/recofit.pkl
python prepare.py $D recofit mmfit myogym applewatch bigthree crossfit cara wisdm
# First pass. The first network also finds where barbell sets begin.
python align.py $D/all.pkl $D/reps0.pkl
python train.py $D/all.pkl $D/first.pt --reps $D/reps0.pkl --steps 2000
python align.py $D/all.pkl $D/reps.pkl $D/first.pt
# Two networks, then the positions they agree on.
python train.py $D/all.pkl $D/a.pt --reps $D/reps.pkl --steps 5000
python train.py $D/all.pkl $D/b.pt --reps $D/reps.pkl --steps 9000 --width 128 --seed 1
python realign.py $D/all.pkl $D/reps.pkl $D/a.pt $D/reps_a.pkl
python realign.py $D/all.pkl $D/reps.pkl $D/b.pt $D/reps_b.pkl
python agree.py $D/reps_a.pkl $D/reps_b.pkl $D/reps_ab.pkl
# Release network, with sets exported from the app in $D/own.
python own.py $D/all.pkl $D/reps_ab.pkl $D/a.pt $D/own $D/release.pkl $D/reps_own.pkl
python realign.py $D/release.pkl $D/reps_own.pkl $D/a.pt $D/reps_release.pkl applewatch,own
python train.py $D/release.pkl $D/release.pt --reps $D/reps_release.pkl --splits train,val --also applewatch --width 128 --steps 9000
python train.py $D/release.pkl $D/final.pt --reps $D/reps_release.pkl --splits train,val --also applewatch,own --width 128 --steps 1500 --init $D/release.pt
python export.py $D/final.pt $D/all.pkl ../../../watch-app/FitnessTracker/Watch/MotionNet.bin
```

`tune.py` chooses the constants in `decode.py` on validation people. Copy changes to
`SetTracker.Tuning`. `evaluate.py` reports held-out results.

The network shipped now is wider and also saw uLift. Prepare that source too, then:

```sh
python train.py $D/all.pkl $D/wide.pt --reps $D/reps_ab.pkl --width 160 --steps 14000
python train.py $D/release.pkl $D/release.pt --reps $D/reps_release.pkl --splits train,val --also applewatch --width 160 --steps 5000 --init $D/wide.pt
python train.py $D/release.pkl $D/final.pt --reps $D/reps_release.pkl --splits train,val --also applewatch,own --width 160 --steps 1500 --init $D/release.pt
```

The first two networks here were trained with an earlier version of the
augmentation, so a rerun will be close but not identical.

## Check the watch code

```sh
W=watch-app/FitnessTracker/Watch
A=watch-app/FitnessTracker
swiftc $W/{Recording,ExerciseLibrary}.swift watch-app/Tests/main.swift -o /tmp/unit-test
/tmp/unit-test
swiftc $A/Exercises.swift $A/Phone/History.swift $W/Recording.swift \
  watch-app/Tests/History/main.swift -o /tmp/history-test
/tmp/history-test
swiftc -O $W/{Recording,MotionNet,SetTracker,OtherArm,PersonalMemory,WorkoutEngine,SetLog,MotionWatch,MotionArchive}.swift \
  $A/Exercises.swift watch-app/Tests/Workout/main.swift -o /tmp/workout-test
/tmp/workout-test $W/MotionNet.bin path/to/set.csv
```

The last command replays any exported CSV or whole-workout `.motion` file through the
hands-free workout and prints what the watch would have logged.

## Limitations

- Different exercises can move the wrist the same way. An incline dumbbell press
  looks like a shoulder press until the watch has learned yours.
- The turn of the forearm assumes the watch sits on the back of the wrist. Worn on the inside,
  curls and pushdowns are asked about more often. The angle for hammer curls rests on two labeled
  sets and unlabeled thumb-up curls in MM-Fit, and reverse curls have no real example yet.
- Exercises that keep the wrist still, such as leg press or planks, are not detected.
- Counts are most often off by one at the first or last rep, where getting into
  position looks like a rep.
- Heavy sets of two or three reps are sometimes missed and singles nearly always. Add them by hand.
- Alternating arms count the reps of the wrist wearing the watch.
