"""How the forearm was turned while the hand was above the elbow, from gravity on the wrist.
Grip in WorkoutEngine.swift is a line-by-line port.

The network learned from labels that call every curl "Bicep Curl" and saw few pushdowns, so it
mixes them up. Which way the palm faces tells them apart. The numbers come from real wrists:
barbell curls 11 degrees (-21 to 48, 137 sets), curls with the thumb up 61 to 97, extensions
behind the head -58 (-99 to -43, 98), raises to the side 173 (153 to 203, 88), pushdowns 139 to 154 (4).
MyoGym and RecoFit used a band near the elbow, which hardly turns with the hand, so they don't count.
"""
import numpy as np

MOST = 3.0                   # log odds a wrong grip takes off at most, about 20 to 1
SLOPE = 7.0                  # degrees per unit of log odds
LEAST = 10                   # frames, 1.6 s
THUMB_UP, PALM_DOWN = 65.0, 120.0    # where one curl becomes another. Half-turned dumbbells are near 45
BLUR = 5.0                   # degrees
CLEAR = 2.5                  # log odds between curls. A new name stays below 95%, so it is asked about once
# The usual turn of the forearm, and how far from it is still normal.
USUAL = {'Bicep Curl': (95, 130), 'Tricep Pushdowns': (155, 75), 'Lateral Raise': (155, 75),
         'Skull Crushers': (-45, 105), 'Overhead Tricep Extensions': (-45, 105)}      # palm up with a straight bar


def grip(gravity, reps):
    """Degrees (0 palm up, 90 thumb up, 180 palm down, 270 or -90 thumb down) and whether the hand was up
    before the first repetition. None when the hand was hardly above the elbow.

    gravity: one direction per network frame, in the canonical wrist frame. reps: frames that end a repetition."""
    if len(reps) < 2 or reps[0] < 0 or reps[-1] >= len(gravity):
        return None
    g = np.asarray(gravity, float)[reps[0]:reps[-1] + 1]
    side = g[(g[:, 0] > -.8) & (g[:, 0] < 0), 1:]
    y, z = (side / np.linalg.norm(side, axis=1, keepdims=True)).sum(0)
    if len(side) < LEAST or np.hypot(y, z) <= .5 * len(side):
        return None
    start = max(0, 2 * reps[0] - reps[1])
    before = sorted(gravity[i][0] for i in range(max(0, start - 19), start))      # 3 s
    return float(np.degrees(np.arctan2(y, z))), bool(before) and before[len(before) // 2] < 0


def against(degrees):
    return min(MOST, max(0, degrees) / SLOPE)


def weigh(log, turn, raised):
    """Adds what the grip says to the log probability of each name."""
    log = dict(log)
    for name, (center, spread) in USUAL.items():
        if name in log:
            log[name] -= against(abs((turn - center + 180) % 360 - 180) - spread)
    if 'Bicep Curl' not in log:
        return log
    turn = turn + 360 if turn < -90 else turn
    # Curls start with the arm hanging, except with the palm up on a preacher bench. Pushdowns don't.
    curl = log['Bicep Curl'] - (against(turn - 80) if raised else 0)

    def share(start):
        x = min(CLEAR, (turn - start) / BLUR)
        return -np.log(1 + np.exp(x)), -np.log(1 + np.exp(-x))       # below, above
    thumb, palm = share(THUMB_UP), share(PALM_DOWN)
    log['Bicep Curl'] = curl + thumb[0]
    log['Hammer Curl'] = curl + thumb[1] + palm[0]
    log['Reverse Curl'] = curl + thumb[1] + palm[1]
    return log
