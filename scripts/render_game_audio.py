"""Render original PCM game audio. Run from repo root with NumPy and SciPy."""
from pathlib import Path

import numpy as np
from scipy import signal
from scipy.io import wavfile

RATE = 22050
DEST = Path("Sources/ChessCore/Resources")
rng = np.random.default_rng(301)


def timeline(seconds):
    return np.arange(round(seconds * RATE)) / RATE


def save(name, samples):
    pcm = np.rint(samples * (26000 / np.max(np.abs(samples)))).astype("<i2")
    assert np.std(pcm) > 900
    if name == "quiet-files":
        assert abs(int(pcm[0]) - int(pcm[-1])) < 500
    wavfile.write(DEST / (name + ".wav"), RATE, pcm)
    print(name, len(pcm) / RATE, "seconds, RMS", round(np.std(pcm)))


def keys():
    # Quiet Files, 4/4 at 60 bpm. Wrap all ringing tails into the next cycle.
    track = np.zeros(32 * RATE)
    t = timeline(5)
    for bar, (bass, third, fifth, seventh, melody) in enumerate([
        (38, 53, 57, 60, 76), (43, 53, 59, 62, 74),
        (36, 52, 55, 59, 71), (41, 52, 57, 60, 69),
        (38, 53, 57, 60, 72), (40, 55, 59, 62, 71),
        (33, 52, 55, 60, 69), (45, 55, 61, 64, 67),
    ]):
        for beat, note, gain in [
            (0, bass, .75), (.5, fifth, .34), (1, seventh, .29),
            (1.5, third, .28), (2, bass + 12, .28), (2.5, fifth, .24),
            (3.5, seventh, .18), (.25 if bar % 2 else 1, melody, .36),
            (2.75, melody + (2 if bar % 2 else -3), .16),
        ]:
            phase = 2 * np.pi * 440 * 2 ** ((note - 69) / 12) * t
            tone = np.sin(phase + .45 * np.sin(2.003 * phase) * np.exp(-5 * t))
            tone += .22 * np.sin(phase * 2.001) + .08 * np.sin(phase * 3)
            envelope = (1 - np.exp(-90 * t)) * np.exp(-1.25 * t) * np.minimum(1, 5 - t)
            track[(round((bar * 4 + beat) * RATE) + np.arange(len(t))) % len(track)] += gain * envelope * tone
    return track + .17 * np.roll(track, round(.375 * RATE)) + .08 * np.roll(track, round(.75 * RATE))


def room(samples):
    t = timeline(.31)
    impulse = rng.normal(size=len(t)) * np.exp(-18 * t) * .022
    impulse[0] = 1
    return signal.fftconvolve(samples, impulse)


def laugh():
    # Offset voices with descending bursts of voiced /a/ and breathy /h/ attacks.
    crowd = np.zeros(2 * RATE)
    for voice, pitch in enumerate([235, 155, 310, 185, 260, 204, 330, 170]):
        start = rng.uniform(.02, .32)
        scale = (pitch / 200) ** .25
        for syllable in range(6):
            duration = rng.uniform(.135, .215)
            t = timeline(duration)
            x = t / duration
            frequency = pitch * (1.25 - .055 * syllable + .19 * np.sin(5 * x)) * rng.uniform(.93, 1.07)
            phase = 2 * np.pi * np.cumsum(frequency) / RATE
            source = signal.sawtooth(phase, .85) * np.minimum(1, x * 4)
            source += rng.normal(size=len(x)) * (.08 + .9 * np.exp(-10 * x))
            vowel = np.zeros_like(t)
            for formant, width, gain in [(740, 150, 1), (1190, 170, .7), (2600, 240, .24)]:
                b, a = signal.iirpeak(formant * scale, formant / width, fs=RATE)
                vowel += gain * signal.lfilter(b, a, source)
            i = round(start * RATE)
            crowd[i:i + len(t)] += vowel * np.sin(np.pi * x) ** 1.5 * (1 - syllable * .125) / (1 + voice * .3)
            start += duration + rng.uniform(.008, .035)
    return room(crowd[:round(1.7 * RATE)])


def applause():
    crowd = np.zeros(2 * RATE)
    t = timeline(.095)
    for _ in range(34):
        start = rng.uniform(.01, .4)
        cadence = rng.uniform(.20, .36)
        center = rng.uniform(760, 1750)
        while start < 1.8:
            noise = rng.normal(size=len(t))
            b, a = signal.iirpeak(center, 2, fs=RATE)
            clap = (.16 * noise + signal.lfilter(b, a, noise)) * np.exp(-64 * t)
            i = round(start * RATE)
            crowd[i:i + len(t)] += clap * rng.uniform(.35, 1) * min(1, (1.8 - start) * 2)
            start += cadence * rng.uniform(.85, 1.15)
    return room(crowd)


if __name__ == "__main__":
    save("quiet-files", keys())
    save("laugh", laugh())
    save("applause", applause())
