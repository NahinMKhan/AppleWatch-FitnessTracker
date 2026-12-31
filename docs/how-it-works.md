# How the watch recognizes your workout

The watch measures how your wrist moves. A small neural network turns that motion
into three answers, about six times a second:

- Is a set happening?
- Did a rep just finish?
- Which exercise is it?

Everything runs on the watch, with no internet connection.

## A set of curls, as the model sees it

![Wrist motion, the score for a set being under way, and ten rep spikes](curl-set.svg)

This is a real recording of 10 bicep curls, with still seconds added before and after.
The model counted all 10 and was 91% sure of "Bicep Curl". It is a best case, because
this recording was also used in training. See [measured accuracy](../ml/README.md#accuracy)
for results on people the model had never seen.

## From motion to a logged set

1. **Read the motion.** Acceleration and rotation, in three directions each, make six
   signals. They are adjusted for which wrist you wear the watch on.
2. **Spot the set.** When the "set happening" score stays high, a set opens. Reps from the
   20 seconds before that are recovered.
3. **Count the reps.** The app picks the spikes that form the steadiest rhythm. A weak rep
   on the beat still counts, and a bump between reps doesn't. It also compares the motion
   before each spike with the motion before the last one. Lifting and lowering go in
   opposite directions, so the two halves of a slow rep aren't counted as two. When the set
   ends, the first and last rep are compared with the others, and one that doesn't fit is
   dropped. That is often you getting into position.
4. **Name the exercise.** Evidence is averaged over the whole set, so one odd rep matters
   less. The previous exercise gets a small boost, because people usually repeat it.
5. **Close the set.** After about five quiet seconds the set is logged. If the name is less
   than 80% certain, the watch logs its best guess with a **?** and asks you. It also asks
   when the name is new to you and another is possible, or when two exercises you do feel
   the same at your wrist.
6. **Listen for the other arm.** After rows and other lifts often done one arm at a time, a
   smaller movement at the same pace means the other arm is working. It isn't logged as a new
   set, and rest starts when it stops.

A set normally needs four reps. Two or three count only when the name is likely and the
reps are clear, steady or slow, or when they repeat the previous exercise.

## When the watch can't see

- **The sensors stop.** The app checks every second that new motion arrives, and restarts
  the sensors if it doesn't. If that fails, the screen says **Not tracking** and the watch
  taps you, instead of showing a rest timer.
- **It's on the other wrist.** A resting arm hangs down. If it seems to point up for a
  while, the app asks whether the watch changed wrists.
- **A set is missed anyway.** The whole workout's motion is kept, so a missed set can be
  studied later. You find it on the iPhone in **Profile → Recording exports**, under **Whole workouts**.

## Inside the network

![The network's layers, from six motion signals to three answers](network.svg)

Time runs left to right. The lines show which earlier moments feed the newest answer.

- **Two input layers** compress the motion into about six moments a second, each
  described by 160 numbers the network learned to compute.
- **Ten blocks** each compare a moment with two earlier ones. The gap doubles from block to
  block, so early blocks can catch quick changes and later ones the rhythm of several
  reps. Together they reach back about 20 seconds.
- **Three outputs** share all of that work, which keeps the network small.

It has about 1.1 million learned numbers and only ever looks back, never ahead. It keeps
earlier results instead of redoing all 20 seconds each time, which saves work. This
design is called a temporal convolutional network.

The drawing is simplified. Each dot stands for all 160 numbers at that moment, and the
shortcuts that carry each block's input past it are left out.

## How it learns

**Before it reaches your watch**, the network is trained on labeled sets from public
datasets and our own recordings. It knows 28 exercises, plus "Other".
[The training guide](../ml/README.md) lists the sources and commands.

**On your watch**, each name you confirm or correct saves a short summary of that set, up
to six per exercise. New sets are compared with those summaries, so naming adapts to you.
Guesses you never confirmed are not used, so mistakes can't reinforce themselves. The
network itself changes only when it is retrained.

## What it finds hard

- **Lifts that keep the wrist still**, such as leg press. Add these by hand.
- **Exercises that feel alike at the wrist**, such as cable crunches and pulldowns. For curls
  the watch also uses gravity, which shows whether your palm or your thumb points up.
- **Very heavy sets.** Two or three reps are sometimes missed, and singles nearly always.
- **The end of a set.** Putting the weight back can look like one more rep.
- **One arm or two.** The lifting arm does the same in both. The watch can only notice what
  happens afterwards, so it finds nothing if the other arm went first.
- **Exercises it never trained on**, until you have named them a few times.

## Where the code is

| Part | Training (Python) | Watch (Swift) |
| --- | --- | --- |
| Network | [`model.py`](../ml/src/seamless/model.py) | [`MotionNet.swift`](../watch-app/FitnessTracker/Watch/MotionNet.swift) |
| Finding sets and counting reps | [`decode.py`](../ml/src/seamless/decode.py) | [`SetTracker.swift`](../watch-app/FitnessTracker/Watch/SetTracker.swift) |
| Noticing the other arm | [`otherarm.py`](../ml/src/seamless/otherarm.py) | [`OtherArm.swift`](../watch-app/FitnessTracker/Watch/OtherArm.swift) |
| Wrist adjustment, combining it all | [`frames.py`](../ml/src/seamless/frames.py) | [`WorkoutEngine.swift`](../watch-app/FitnessTracker/Watch/WorkoutEngine.swift) |
| Telling curls apart by the turn of the forearm | [`grip.py`](../ml/src/seamless/grip.py) | [`WorkoutEngine.swift`](../watch-app/FitnessTracker/Watch/WorkoutEngine.swift) |
| Learning from your corrections | | [`PersonalMemory.swift`](../watch-app/FitnessTracker/Watch/PersonalMemory.swift) |
