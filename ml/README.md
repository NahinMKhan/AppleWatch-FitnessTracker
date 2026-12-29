# Watch exercise recognition

One small streaming network turns wrist motion into sets, names and reps. The
same code path runs on the watch and in the command line replay.

## How it works

| Step | Python | Watch |
| --- | --- | --- |
| Turn motion to a common wrist frame | `frames.py` | `WristFrame` |
| Network: is a set under way, which exercise, did a rep just end | `model.py` | `MotionNet.swift` |
| Open and close sets, count reps by rhythm | `decode.py` | `SetTracker.swift` |
| Combine with this person's confirmed sets | | `PersonalMemory.swift` |

Input is total acceleration and rotation at 25 Hz. Output comes every 0.16 s and
uses only past motion. The network has about 0.7 million weights and ships as
`MotionNet.bin`. No raw recordings are included in the app.

A set opens when the network is confident that exercise is under way, and is kept
only after four reps. Reps from the previous five seconds are recovered. Counting
picks the peaks that form the steadiest sequence, so a weak rep on the beat counts
and a bump between reps doesn't. Five quiet seconds close the set.

The name comes from evidence averaged over the set, the last exercise and up to six
confirmed sets per exercise. Below 80% the watch asks.

## Accuracy

Hands-free results on people who were not in training. Nobody told the network
when a set began or what it was. "Named" uses its first guess.

| Source | Sets | Found | Named | Reps exact | Reps within one |
| --- | ---: | ---: | ---: | ---: | ---: |
| BigThree100, Apple Watch barbell lifts | 228 | 100% | 99% | 51% | 97% |
| MM-Fit, whole workouts | 278 | 100% | 98% | 74% | 97% |
| RecoFit, whole gym sessions | 252 | 96% | 85% | 62% | 86% |
| MyoGym, 30 gym exercises | 57 | 100% | 82% | 51% | 85% |
| CrossFit | 55 | 96% | 96% | 0% | 65% |

- False sets: 13 in 27.7 hours of rest, walking and daily activities.
- A set appears on screen a median 8.5 seconds after it starts.
- When a name is shown instead of a question, it is right 90 to 99% of the time in
  these sources.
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
# Repeat for each source: recofit mmfit myogym applewatch bigthree crossfit cara wisdm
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

The first two networks here were trained with an earlier version of the
augmentation, so a rerun will be close but not identical.

## Check the watch code

```sh
W=watch-app/FitnessTracker/Watch
swiftc $W/{Recording,ExerciseLibrary}.swift watch-app/Tests/main.swift -o /tmp/unit-test
/tmp/unit-test
swiftc -O $W/{Recording,MotionNet,SetTracker,PersonalMemory,WorkoutEngine}.swift \
  watch-app/Tests/Workout/main.swift -o /tmp/workout-test
/tmp/workout-test $W/MotionNet.bin path/to/set.csv
```

The second command replays any exported CSV through the hands-free workout and
prints what the watch would have logged.

## Limitations

- Different exercises can move the wrist the same way. An incline dumbbell press
  looks like a shoulder press until the watch has learned yours.
- Exercises that keep the wrist still, such as leg press or planks, are not detected.
- Counts are most often off by one at the first or last rep, where getting into
  position looks like a rep.
- Sets of fewer than four reps are not logged. Use Data Collection for heavy singles.
- Alternating arms count the reps of the wrist wearing the watch.
