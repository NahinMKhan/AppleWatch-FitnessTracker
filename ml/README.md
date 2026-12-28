# Watch exercise recognition

Data source: [Microsoft Exercise Recognition from Wearable Sensors](https://github.com/microsoft/Exercise-Recognition-from-Wearable-Sensors).
Morris, Saponas, Guillory and Kelner, *RecoFit: Using a Wearable Sensor to Find,
Recognize, and Count Repetitive Exercises*, CHI 2014.
Microsoft distributes the data under [CDLA Permissive 2.0](https://github.com/microsoft/Exercise-Recognition-from-Wearable-Sensors/blob/main/LICENSE).
Only the trained trees ship with the app. No raw recordings are included.

## Reproduce from the repository root

Use Python 3.14 with NumPy 2.6.0, SciPy 1.18.1 and scikit-learn 1.10.0.
The MAT file is about 1.56 GB. Keep it outside Git.

```sh
mkdir -p data/raw
curl -fL https://media.githubusercontent.com/media/microsoft/Exercise-Recognition-from-Wearable-Sensors/main/exercise_data.50.0000_singleonly.mat -o data/raw/recofit.mat
echo '70eea039362555daccb00065e3775ce37fff421f18d533c60933a9d859f33f8a  data/raw/recofit.mat' | shasum -a 256 -c -
python3 ml/src/recofit.py data/raw/recofit.mat watch-app/FitnessTracker/Watch/RecoFit.json
swiftc -O watch-app/FitnessTracker/Watch/{Recording,AutoDetect}.swift watch-app/Tests/Detection/main.swift -o /tmp/recofit-test
/tmp/recofit-test watch-app/FitnessTracker/Watch/RecoFit.json
```

Append a watch CSV path and optionally an expected exercise name to the test command
to replay a local set. The Swift replay uses sensor values only.

## What the model predicts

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

When the trees abstain, the watch checks for a nearly vertical forearm,
primarily vertical acceleration and repeating up/down motion. The same
two-window confirmation applies. This rule uses Apple's gravity estimate
and is excluded from the RecoFit-only metrics above. Other rhythmic movements
with an upright forearm may look similar. Confirm the exercise at review.

## Elbow movement check

When the forest abstains or suggests a curl, the watch checks for repeated
upright-to-horizontal bends with rotation concentrated around the watch
face normal. Two matching windows are still required. This heuristic was
tuned on a watch replay and depends on grip and forearm position. It is
excluded from the validation table. Separate motion counters estimate reps.
Pass an expected integer count after the expected exercise name in the replay
command to check both recognition and counting.
