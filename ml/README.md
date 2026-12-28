# Watch exercise recognition

Data source: [Microsoft Exercise Recognition from Wearable Sensors](https://github.com/microsoft/Exercise-Recognition-from-Wearable-Sensors).
Morris, Saponas, Guillory and Kelner, *RecoFit: Using a Wearable Sensor to Find,
Recognize, and Count Repetitive Exercises*, CHI 2014.
Microsoft distributes the data under [CDLA Permissive 2.0](https://github.com/microsoft/Exercise-Recognition-from-Wearable-Sensors/blob/main/LICENSE).
Only trained model parameters ship with the app. No raw recordings are included.

## Reproduce from the repository root

Use Python 3.14 with NumPy 2.6.0, SciPy 1.18.1 and scikit-learn 1.10.0.
The MAT file is about 1.56 GB. Keep it outside Git.

```sh
mkdir -p data/raw
curl -fL https://media.githubusercontent.com/media/microsoft/Exercise-Recognition-from-Wearable-Sensors/main/exercise_data.50.0000_singleonly.mat -o data/raw/recofit.mat
echo '70eea039362555daccb00065e3775ce37fff421f18d533c60933a9d859f33f8a  data/raw/recofit.mat' | shasum -a 256 -c -
python3 ml/src/recofit.py data/raw/recofit.mat watch-app/FitnessTracker/Watch/RecoFit.json
# Extract the MM-Fit archive under data/raw/mm-fit first.
python3 ml/src/expanded.py data/raw/recofit.mat data/raw/mm-fit watch-app/FitnessTracker/Watch/RecoFit.json
swiftc -O watch-app/FitnessTracker/Watch/{Recording,AutoDetect}.swift watch-app/Tests/Detection/main.swift -o /tmp/recofit-test
/tmp/recofit-test watch-app/FitnessTracker/Watch/RecoFit.json
```

Append a watch CSV path and optionally an expected exercise name to the test command
to replay a local set. The Swift replay uses sensor values only.

## Expanded detector

The second training step also uses both wrists from workouts w00–w20 of
[MM-Fit](https://mmfit.github.io/), David Strömbäck, Sangxia Huang and Valentin
Radu, [MM-Fit: Multimodal Deep Learning for Automatic Exercise Logging across
Sensing Devices](https://doi.org/10.1145/3432701), 2020. Keep each workout's
labels CSV alongside its sw_l and sw_r acc and gyr arrays. Verify dataset
permissions before commercial release.

The network standardizes log-transformed features, applies two ReLU layers
and predicts 15 movements plus Other. Training reached the 120-iteration cap.
Of 30,889 windows, 9,621 came from MM-Fit. Held-out windows (RecoFit subject
or MM-Fit workout index divisible by five, both wrists together) gave 89%
accuracy across 6,846 windows, including Other. Workouts may share participants.

The watch first checks personal matches, then applies watch-specific rules
when rotation is sufficient. Confident new classes take precedence over the
legacy forest. The network threshold is 0.60. New classes require four
consecutive matching windows, others two. The original eleven added counters detect
reversals of smoothed acceleration or rotation magnitude with excursion and
minimum interval selected for low mean absolute count error on training sets.

Before the push-up revision, Swift replay on 314 held-out labelled clips of the eleven additions with
positive rep labels found 265 correct final suggestions, 234 counts within
one rep given the true exercise, and 205 satisfying both. These are isolated
clips, with total acceleration and no separate Apple gravity estimate.
The replay cannot evaluate gravity-based overrides or original counters.
Dips (4/10 within one rep), Russian twists (2/7) and rack chest press (4/8)
need more watch testing. Short sets may end before confirmation. Alternating
arms, grips, tempo and limited wrist movement affect counts.

## Original four-class detector

A 48-tree Extra Trees classifier uses 45 rotation-invariant summary statistics
from 300 samples at 50 Hz. It includes acceleration magnitude, rotation speed,
their absolute dot product and differences at three time lags. The watch adds
gravity back to user acceleration. Training converts degrees/s to radians/s.
The single-activity file has 94 subject rows. See GROUPS for included columns.
The background class includes non-exercise, rest, walking and other movements.
Training uses up to 30 seconds of window starts per clip at two-second strides
(four for Other). The watch scores every second and needs two matching
predictions in a row. A top score below 0.55 or a mean angular speed at most
0.15 rad/s yields no suggestion. Scores are not calibrated probabilities.

## Development validation

75 participant rows supplied 15,286 training windows. The remaining 19 rows
(zero-based index divisible by five) supplied 4,114 validation windows.
These rows informed model selection. The figures below measure individual
windows with the rejection rule and do not measure whole-set accuracy.

| Exercise | Precision | Recall | Windows |
|---|---:|---:|---:|
| Bicep Curl | 96% | 76% | 328 |
| Lateral Raise | 65% | 31% | 70 |
| Shoulder Press | 60% | 63% | 139 |
| Overhead Tricep Extensions | 99% | 60% | 139 |
| Other | 94% | 98% | 3,438 |

Overlapping windows are correlated. Other dominates the validation set.
Results may differ on Apple Watch, particularly with different wrist placement,
speed or equipment. The model has no automatic set boundary detection.
Evaluate whole sets on fresh watch users before expanding the supported list.
Keep the initial suggestion separate from the confirmed label and exclude
uncorrected predictions from ground truth. No automatic retraining occurs.

## Watch shoulder press fallback

The watch checks for a nearly vertical forearm,
primarily vertical acceleration and repeating up/down motion. The same
two-window confirmation applies. This rule uses Apple's gravity estimate
and is excluded from the RecoFit-only metrics above. Other rhythmic movements
with an upright forearm may look similar. Confirm the exercise at review.

## Elbow movement check

The watch checks for repeated
upright-to-horizontal bends with rotation concentrated around the watch
face normal. Two matching windows are still required. This heuristic was
tuned on a watch replay and depends on grip and forearm position. It is
excluded from the validation table. Separate motion counters estimate reps.
Pass an expected integer count after the expected exercise name in the replay
command to check both recognition and counting.

Push-ups now require a tilt and return with the forearm near vertical. This uses Apple gravity data and needs further testing with different hand placements.
