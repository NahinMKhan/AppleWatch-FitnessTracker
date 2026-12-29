"""Map every sensor to one frame and one exercise vocabulary.

Canonical frame: Core Motion on a left wrist with the crown toward the hand.
x points to the hand, z out of the watch face. A right arm is mirrored, so
acceleration reflects as a vector and rotation as a pseudovector.
"""
import numpy as np

MIRROR_X = np.array([-1, 1, 1, 1, -1, -1], 'f4')
MIRROR_Y = np.array([1, -1, 1, -1, 1, -1], 'f4')


def rotation_x(degrees):
    c, s = np.cos(np.deg2rad(degrees)), np.sin(np.deg2rad(degrees))
    return np.array([[1, 0, 0], [0, c, -s], [0, s, c]])


def canonical(r):
    x, source = r['x'], r['source']
    if source == 'mmfit' and r['side'] == 'r':
        return x * MIRROR_X
    if source == 'bigthree':   # worn on the right wrist, or equivalently turned
        return x * MIRROR_X
    if source == 'myogym':
        return x * MIRROR_Y
    if source == 'recofit':
        # The forearm band sits rolled about 90 degrees from a watch face.
        m = rotation_x(90).T
        y = x * MIRROR_Y
        return np.hstack([y[:, :3] @ m, y[:, 3:] @ m]).astype('f4')
    return x


# The wrist and direction of wear are not recorded, so training must flip these.
UNKNOWN_WEAR = {'cara', 'wisdm', 'crossfit'}

CLASSES = {
    'Bicep Curl': ['Bicep Curl', 'Biceps Curl (band)', 'Two-arm Dumbbell Curl (both arms, not alternating)',
                   'Alternating Dumbbell Curl', 'bicep_curls', 'myo19', 'myo20', 'myo21', 'myo22', 'myo23',
                   'myo24', 'IDBC', 'AIDBC', 'PREC', 'MPBC', 'ulift ARM_CURL'],
    'Lateral Raise': ['Lateral Raise', 'lateral_shoulder_raises', 'myo26', 'DLR', 'SACLR', 'ulift LATERAL_RAISE'],
    'Front Raise': ['myo27'],
    'Shoulder Press': ['Shoulder Press (dumbbell)', 'Squat Rack Shoulder Press', 'dumbbell_shoulder_press',
                       'myo28', 'DSP', 'MSP', 'KB Press', 'ulift BB_MILITARY_PRESS', 'ulift PUSH_PRESS'],
    'Overhead Tricep Extensions': ['Overhead Triceps Extension', 'Overhead Triceps Extension (label spans both arms)',
                                   'tricep_extensions', 'myo17', 'SAOCTE', 'CGOCTE', 'SAODTE'],
    'Tricep Pushdowns': ['myo15', 'SBCTP'],
    'Skull Crushers': ['Triceps extension (lying down)', 'Triceps extension (lying down) (right arm)', 'myo14'],
    'Tricep Kickbacks': ['Triceps Kickback (knee on bench) (label spans both arms)',
                         'Triceps Kickback (knee on bench) (right arm)', 'myo18'],
    'Chest Press': ['Chest Press (rack)', 'myo7', 'myo9', 'myo12', 'myo13', '30DBP', '45DBP', '30BP', 'MIBP', 'BP',
                    'ulift BENCH_PRESS'],
    'Chest Flies': ['myo8', 'myo10'],
    'Push Ups': ['Pushups', 'Pushup (knee or foot variation)', 'pushups', 'myo11', 'Push ups', 'Pushup', 'PUSH', 'ulift PUSH_UP'],
    'Dips': ['Dip', 'myo16'],
    'Dumbbell Rows': ['Dumbbell Deadlift Row', 'Dumbbell Row (knee on bench) (label spans both arms)',
                      'Dumbbell Row (knee on bench) (right arm)', 'Lawnmower (label spans both arms)',
                      'Lawnmower (right arm)', 'dumbbell_rows', 'myo2', 'myo4', 'myo5', 'MGTBR',
                      'ulift BB_BENT_OVER_ROW'],
    'Lat Rows': ['myo1', 'CGCR', 'NGCR'],
    'Lat Pulldowns': ['myo3', 'myo6', 'SBLP'],
    'Pull Ups': ['Pull ups', 'APULL', 'PULL', 'Pullup'],
    'Rear Delt Flies': ['Seated Back Fly', 'myo30', 'MRF'],
    'Squats': ['Squat', 'Squat (arms in front of body, parallel to ground)', 'Squat (hands behind head)',
               'Squat (kettlebell / goblet)', 'Dumbbell Squat (hands at side)', 'squats', 'Squats', 'SMS', 'SQ',
               'ulift SQUAT', 'ulift BACK_SQUAT'],
    'Deadlifts': ['Dead lifts', 'DL', 'ulift DEADLIFT'],
    'Lunges': ['Lunge (alternating both legs, weight optional)', 'Walking lunge', 'lunges', 'Lunge', 'ulift LUNGE'],
    'Sit Ups': ['Sit-ups', 'Sit-up (hands positioned behind head)', 'Butterfly Sit-up', 'situps'],
    'Ab Crunches': ['Crunch', 'Crunches', 'ulift LEG_RAISED_CRUNCH'],
    'Russian Twists': ['Russian Twist'],
    'Jumping Jacks': ['Jumping Jacks', 'jumping_jacks', 'Jumpingjack', 'ulift JUMPING_JACK'],
    'Kettlebell Swings': ['Kettlebell Swing'],
    'Burpees': ['Burpee', 'Burpees', 'ulift BURPEE'],
    'Wall Balls': ['Wall Ball', 'Wall balls'],
    'Box Jumps': ['Box Jump (on bench)', 'Box jumps'],
    # Rhythmic exercise without a supported name. Counted, never named.
    'Other': ['V-up', 'Squat Jump', 'Medicine Ball Slam', 'Band Pull-Down Row', 'myo25', 'myo29',
              'KB Squat press', 'Fast Alternating Punches', 'MTE', 'DWC', 'ulift GOOD_MORNING'],
}
NAMES = list(CLASSES)
LOOKUP = {raw: i for i, raws in enumerate(CLASSES.values()) for raw in raws}

# Labelled time that is not a strength set.
IDLE = {'Non-Exercise', 'Rest', 'Device on Table', 'Walk', 'Running (treadmill)', 'Elliptical machine',
        'Static stretch', 'Static Stretch (at your own pace)', 'Dynamic Stretch (at your own pace)',
        'Arm Band Adjustment', 'Tap Left Device', 'Tap Right Device', 'Tap IMU Device', '<Initial Activity>',
        'Brushinghair', 'Drinkingwater', 'Hammering', 'Ironing', 'Pickingup', 'Playingcajon', 'Pouringwater',
        'Readingnewspaper', 'Rollingflour', 'Stirring', 'Vacuuming', 'Bouncingball', 'Boxing', 'Brushingteeth',
        'Clapping', 'Cutting', 'Drumming', 'Dusting', 'Grating', 'Grooming', 'Hanginglaundry', 'Jumpshot',
        'Packing', 'Painting', 'Peeling', 'Playingbadminton', 'Playingpiano', 'Playingukulele', 'Puttingclothes',
        'Puttingdishes', 'Sawing', 'Scooping', 'Slicing', 'Spreading', 'Sweeping', 'Typing', 'Usingchopsticks',
        'Walking', 'Washingdishes', 'Waving', 'Wrenching', 'Writing'}

# The label counts both arms but the sensor only sees one.
HALF = {'Dumbbell Row (knee on bench) (label spans both arms)', 'Lawnmower (label spans both arms)',
        'Triceps Kickback (knee on bench) (label spans both arms)',
        'Overhead Triceps Extension (label spans both arms)', 'Alternating Dumbbell Curl'}


def split(r):
    """Whole people only. Never let one person appear on both sides."""
    person, source = r['person'], r['source']
    n = int(person.lstrip('rwyakcbPu'))
    if source == 'recofit':
        return ['test', 'val', 'train', 'train', 'train'][r['row'] % 5]
    if source == 'mmfit':   # unseen_test people from the MM-Fit authors
        return 'test' if n in (0, 5, 12, 13, 20) else 'val' if n in (14, 15, 19) else 'train'
    if source == 'myogym':
        return 'test' if n in (5, 10) else 'val' if n == 1 else 'train'
    if source == 'applewatch':
        return 'test'
    if source == 'crossfit':  # recordings are numbered in session order
        return 'test' if n >= 660 else 'val' if n >= 610 else 'train'
    return ['test', 'val', 'train', 'train', 'train'][n % 5]
