#!/usr/bin/env bash
# desc: Generate glitchy robot "A K" producer tags as WAV files; an optional prompt steers the sound via Gemini
# usage: ak_tag [--count N] [--out DIR] [--seed N] [--recipe FILE] [--check] [--dry-run] [prompt...]
# deps: uv ffmpeg
# deps-optional: node
#
# How it works:
#   1. A recipe per tag (voice + effect chain + intro + tail) comes from one of three places:
#      a prompt (Gemini picks from a fixed effect list), --recipe FILE, or a random generator.
#   2. A Python engine (numpy/scipy via uv, macOS `say`, ffmpeg) renders each recipe to a 24-bit WAV.
#      Every tag mixes a dry consonant layer back in ("clarity") so the letters A K stay clear.
#   3. --check runs Whisper on each tag and re-renders failures with more clarity.
# The prompt path needs node and an ak-gemini checkout (ak-ai-wrappers) with Google Cloud
# Application Default Credentials (gcloud auth application-default login).

set -euo pipefail

NAME="ak_tag"

usage() {
    cat <<EOF
Usage: $NAME [--count N] [--out DIR] [--seed N] [--recipe FILE] [--check] [--dry-run] [prompt...]

Generate glitchy robot "A K" producer tags as 24-bit / 44.1 kHz WAV files.

Arguments:
  prompt          Optional. Describes the sound you want, for example:
                    $NAME "evil 80s arcade boss, crushed and huge"
                  With a prompt, Gemini designs the tags. Without one, recipes are random.

Options:
  --count N       Number of tags. Default: 6
  --out DIR       Output folder. Default: ./ak_tags_<timestamp>
  --seed N        Seed for random recipes and glitch patterns. Default: random (printed)
  --recipe FILE   Render a recipes.json from an earlier run. Ignores prompt and --count.
  --check         Test each tag with Whisper speech-to-text. Re-render failures with more clarity.
                  First use downloads a ~460 MB model.
  --dry-run       Print the recipes JSON to stdout. Render nothing.
  -h, --help      Show this help.

Output:
  One WAV path per line on stdout. The folder also gets recipes.json, which --recipe accepts.

Environment:
  AK_AI_WRAPPERS_DIR     ak-ai-wrappers checkout. Default: \$HOME/code/ak-ai-wrappers
  MODEL                  Gemini model for the prompt path. Default: the ak-gemini default.
  GOOGLE_CLOUD_PROJECT   Vertex project. Default: from Application Default Credentials.
  AK_TAG_WHISPER_MODEL   Whisper model for --check. Default: small.en
EOF
}

die() { echo "$NAME: $*" >&2; exit 1; }
usage_error() { echo "$NAME: $*" >&2; usage >&2; exit 2; }
log() { echo "$*" >&2; }

# Fails unless the flag in $1 has a value in $2. Call it directly, not in $( ), so the exit stops the script.
need_value() {
    [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || usage_error "$1 needs a value"
}

# Fails with an install hint if a command is missing. List the same commands in "# deps:".
need() {
    command -v "$1" >/dev/null 2>&1 || die "missing dependency '$1'. Run tools/doctor.sh for install hints."
}

write_engine() {
    cat >"$1" <<'PY'
"""ak_tag render engine. Subcommands: spec | random | normalize | render."""
import argparse
import json
import random
import re
import subprocess
import sys
import tempfile
import warnings
from pathlib import Path

import numpy as np
from scipy.io import wavfile
from scipy.ndimage import uniform_filter1d
from scipy.signal import butter, fftconvolve, lfilter, sosfilt

# ffmpeg-written WAVs carry a LIST chunk scipy does not parse; audio data is unaffected.
warnings.filterwarnings("ignore", message="Chunk \\(non-data\\) not understood")
SR = 44100
TMP = Path(tempfile.mkdtemp())
rng = np.random.default_rng(0)  # reseeded per recipe in render()


def log(*a):
    print(*a, file=sys.stderr)


# Each voice passed a Whisper "A K" test with no effects, using the text shown.
VOICES = {
    "samantha": ("Samantha", "A. K.", "US female, neutral"),
    "daniel": ("Daniel", "A. K.", "UK male, newsreader"),
    "karen": ("Karen", "A. K.", "Australian female"),
    "moira": ("Moira", "A. K.", "Irish female"),
    "tessa": ("Tessa", "A. K.", "South African female, crisp"),
    "rishi": ("Rishi", "A, K", "Indian English male"),
    "whisper": ("Whisper", "A, K", "breathy whisper, ghostly"),
    "cellos": ("Cellos", "A, K", "sung by a cello-like novelty voice, musical"),
    "eddy_us": ("Eddy (English (US))", "A. K.", "US male, young"),
    "eddy_uk": ("Eddy (English (UK))", "A. K.", "UK male, young"),
    "reed_us": ("Reed (English (US))", "A. K.", "US male, adult"),
    "reed_uk": ("Reed (English (UK))", "A. K.", "UK male, adult"),
    "rocko_us": ("Rocko (English (US))", "A. K.", "US male, deep"),
    "rocko_uk": ("Rocko (English (UK))", "A, K", "UK male, deep"),
    "shelley": ("Shelley (English (US))", "A. K.", "US female, bright"),
    "sandy": ("Sandy (English (US))", "A. K.", "US female, warm"),
    "flo": ("Flo (English (US))", "A, K", "US female, young"),
    "grandma": ("Grandma (English (US))", "A. K.", "US elderly female"),
    "grandpa": ("Grandpa (English (US))", "A. K.", "US elderly male"),
}

# name: ({param: (lo, hi, default)}, description). Core steps run in order on the voice.
CORE = {
    "pitch": ({"ratio": (0.7, 1.35, 1.0)}, "pitch shift with formants kept; <1 deeper, >1 higher"),
    "robot": ({"f0": (60, 260, 110)}, "monotone robot voice at f0 Hz"),
    "vocoder": ({"glide": (-12, 12, 0)}, "vocoder on a synth chord; also takes notes=[Hz,...] (1-6 notes, 40-1000) "
                "and wave=saw|square; glide = semitones the chord bends across the K"),
    "ring": ({"freq": (20, 400, 60), "mix": (0, 0.6, 0.35)}, "ring modulator, metallic and alien"),
    "comb": ({"freq": (80, 400, 180), "feedback": (0.5, 0.92, 0.85), "mix": (0, 0.6, 0.4)},
             "metal tube resonance at freq Hz"),
    "sub": ({"mix": (0, 0.6, 0.4)}, "adds a sub-octave layer, huge and dark"),
    "drive": ({"amount": (1, 5, 2)}, "saturation / distortion"),
    "fold": ({"amount": (1.5, 4, 2.5)}, "wavefolder, buzzy cyborg"),
    "crush": ({"bits": (5, 12, 8), "down": (1, 6, 1)}, "bit depth and sample-rate reduction, lo-fi / 8-bit"),
    "band": ({"lo": (150, 800, 300), "hi": (2500, 6000, 3400)}, "band-pass, telephone / radio"),
    "whisper": ({"mix": (0, 0.7, 0.4)}, "adds a whispered noise layer"),
    "vibrato": ({"rate": (2, 12, 6), "depth": (0.1, 0.6, 0.35)}, "pitch wobble"),
    "tremolo": ({"rate": (2, 20, 10), "depth": (0.1, 0.7, 0.4)}, "smooth volume wobble"),
    "gate": ({"rate": (4, 32, 16), "depth": (0, 0.6, 0.4)}, "square-wave volume chop, stuttery"),
    "phaser": ({"speed": (0.2, 3, 1.5)}, "phaser sweep"),
    "flanger": ({"speed": (0.2, 2, 0.6), "depth": (1, 8, 3)}, "jet flanger"),
    "chorus": ({"depth": (0.1, 1.0, 0.5)}, "chorus, wide and thick"),
    "echo": ({"ms": (20, 400, 120), "decay": (0.1, 0.5, 0.3)}, "one echo"),
    "reverb": ({"sec": (0.3, 3, 1.2), "mix": (0, 0.5, 0.2)}, "room / hall"),
}
# Intro plays before the clean read. At most one.
INTRO = {
    "stutter": ({"times": (2, 6, 3), "len_ms": (30, 120, 70)}, "A-A-A blips"),
    "roll": ({"steps": (4, 12, 8), "pitch": (-0.05, 0.1, 0.07)},
             "beat-repeat roll on the A that gets faster; pitch = pitch change per step"),
    "spinup": ({}, "tape spin-up"),
    "swell": ({"sec": (1, 3, 2)}, "reversed reverb swell, a riser"),
    "scramble": ({}, "chopped, reordered packets of A and K"),
    "arp": ({}, "arpeggio of A blips; takes ratios=[pitch ratios 0.5-2.5]"),
    "static": ({"sec": (0.1, 0.6, 0.25)}, "radio hiss lead-in"),
}
# Tail plays after the clean read. At most one.
TAIL = {
    "freeze": ({"sec": (0.5, 2.5, 1.4)}, "the K freezes and rings out"),
    "grains": ({"size_ms": (10, 40, 20)}, "the K shatters into decaying grains"),
    "tapestop": ({}, "a copy slows to a stop"),
    "dive": ({"depth": (0.2, 0.6, 0.35)}, "a copy dives down in pitch, powering down"),
    "morse": ({"freq": (500, 2500, 1200)}, "Morse code beeps for AK"),
    "sinewave": ({"keep": (3, 10, 6)}, "whistling sine-wave echo"),
    "echoes": ({"ms": (120, 400, 200)}, "ping-pong stereo echoes"),
}
TOP = {"rate": (130, 200, 160), "clarity": (0.3, 1.0, 0.6), "width": (0, 20, 0)}
INTS = {"bits", "down", "times", "steps", "len_ms", "ms", "size_ms", "keep"}
ORDER = list(CORE)  # random recipes run core steps in this order


# ---------- recipes ----------
def spec():
    def table(d):
        return {k: {"params": {p: list(v) for p, v in ps.items()}, "desc": desc} for k, (ps, desc) in d.items()}
    return {
        "voices": {k: v[2] for k, v in VOICES.items()},
        "core": table(CORE), "intro": table(INTRO), "tail": table(TAIL),
        "top": {k: list(v) for k, v in TOP.items()},
        "params": sorted({p for d in (CORE, INTRO, TAIL) for ps, _ in d.values() for p in ps}),
    }


def clamp(where, key, val, lo, hi):
    if not isinstance(val, (int, float)):
        raise ValueError(f"{where}: {key} must be a number, got {val!r}")
    if val < lo or val > hi:
        log(f"  note: {where}: {key}={val} out of range, clamped to [{lo}, {hi}]")
        val = min(max(val, lo), hi)
    return int(round(val)) if key in INTS else float(val)


def norm_step(where, step, table):
    if not isinstance(step, dict) or "fx" not in step:
        raise ValueError(f"{where}: each step needs an 'fx' key, got {step!r}")
    fx = step["fx"]
    if fx not in table:
        raise ValueError(f"{where}: unknown fx '{fx}'. Known: {', '.join(table)}")
    params, _ = table[fx]
    out = {"fx": fx}
    for p, (lo, hi, default) in params.items():
        out[p] = clamp(f"{where}/{fx}", p, step.get(p, default), lo, hi)
    if fx == "vocoder":
        notes = step.get("notes") or [110, 130.81, 164.81, 196]
        out["notes"] = [clamp(f"{where}/vocoder", "notes", float(n), 40, 1000) for n in notes[:6]]
        wave = step.get("wave", "saw")
        if wave not in ("saw", "square"):
            raise ValueError(f"{where}/vocoder: wave must be saw or square, got {wave!r}")
        out["wave"] = wave
    if fx == "arp":
        ratios = step.get("ratios") or [1, 1.26, 1.5, 2]
        out["ratios"] = [clamp(f"{where}/arp", "ratios", float(r), 0.5, 2.5) for r in ratios[:8]]
    return out


def normalize(r, i):
    where = f"tag {i + 1}"
    if r.get("voice") not in VOICES:
        raise ValueError(f"{where}: unknown voice {r.get('voice')!r}. Known: {', '.join(VOICES)}")
    name = re.sub(r"[^a-z0-9_]+", "_", str(r.get("name") or "tag").lower()).strip("_")[:40] or "tag"
    out = {"name": name, "voice": r["voice"]}
    for k, (lo, hi, d) in TOP.items():
        out[k] = clamp(where, k, r.get(k, d), lo, hi)
    out["rate"] = int(round(out["rate"]))  # say -r takes whole words per minute
    out["seed"] = int(r.get("seed", random.randrange(1 << 30)))
    out["core"] = [norm_step(where, s, CORE) for s in r.get("core") or []]
    out["intro"] = norm_step(where, r["intro"], INTRO) if r.get("intro") else None
    out["tail"] = norm_step(where, r["tail"], TAIL) if r.get("tail") else None
    return out


def rand_step(rnd, fx, table):
    params, _ = table[fx]
    s = {"fx": fx}
    for p, (lo, hi, _) in params.items():
        s[p] = rnd.uniform(lo, hi)
    if fx == "vocoder":
        root = rnd.choice([55, 65.41, 73.42, 82.41, 98, 110])
        chord = rnd.choice([[0, 3, 7, 10, 14], [0, 4, 7, 11], [0, 7, 12, 15], [0, 5, 7, 12], [0, 4, 7, 14]])
        s["notes"] = [root * 2 ** ((n + 12) / 12) for n in chord]
        s["wave"] = rnd.choice(["saw", "square"])
    if fx == "arp":
        s["ratios"] = rnd.choice([[1, 1.26, 1.5, 2], [2, 1.68, 1.5, 1.19, 1], [1, 1.5, 2, 1.5], [1, 1.19, 1.5, 1.78]])
    return s


def random_recipe(rnd):
    core = sorted(rnd.sample(ORDER, rnd.choice([1, 2, 2, 3])), key=ORDER.index)
    return {
        "name": "_".join(core),
        "voice": rnd.choice(list(VOICES)),
        "rate": rnd.uniform(145, 175),
        "clarity": rnd.uniform(0.5, 0.9),
        "width": rnd.choice([0, 0, rnd.uniform(5, 15)]),
        "seed": rnd.randrange(1 << 30),
        "core": [rand_step(rnd, fx, CORE) for fx in core],
        "intro": rand_step(rnd, rnd.choice(list(INTRO)), INTRO) if rnd.random() < 0.5 else None,
        "tail": rand_step(rnd, rnd.choice(list(TAIL)), TAIL) if rnd.random() < 0.5 else None,
    }


# ---------- io ----------
def read(path):
    sr, x = wavfile.read(path)
    if sr != SR:
        raise RuntimeError(f"{path}: sample rate {sr}, expected {SR}")
    if x.dtype == np.int16:
        x = x.astype(np.float32) / 32768.0
    return x.astype(np.float32)


_voice_list = None


def say(text, voice, rate):
    global _voice_list
    if _voice_list is None:
        _voice_list = subprocess.run(["say", "-v", "?"], check=True, capture_output=True, text=True).stdout
    if not any(line.startswith(voice + " ") for line in _voice_list.splitlines()):
        raise RuntimeError(f"macOS voice '{voice}' is not installed. Add it in System Settings > "
                           "Accessibility > Spoken Content > System Voice > Manage Voices.")
    path = TMP / "say.wav"
    subprocess.run(["say", "-v", voice, "-r", str(rate), "-o", str(path), "--file-format=WAVE",
                    "--data-format=LEI16@44100", text], check=True)
    return trim(read(path))


def ff(x, af):
    i, o = TMP / "in.wav", TMP / "out.wav"
    wavfile.write(i, SR, x.astype(np.float32))
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(i), "-af", af,
                    "-ar", str(SR), "-c:a", "pcm_f32le", str(o)], check=True)
    return read(o)


def write(dst, x):
    x = trim(x)
    x = x / (np.max(np.abs(x)) + 1e-9) * 0.89
    n_in, n_out = int(0.012 * SR), int(0.015 * SR)  # soft vowel onset: a hard click makes "A" read as "B"
    env = np.ones(len(x), dtype=np.float32)
    env[:n_in] = np.linspace(0, 1, n_in)
    env[-n_out:] = np.linspace(1, 0, n_out)
    x = x * (env[:, None] if x.ndim == 2 else env)
    tmp = TMP / "final.wav"
    wavfile.write(tmp, SR, x.astype(np.float32))
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", str(tmp), "-c:a", "pcm_s24le", str(dst)], check=True)
    return len(x) / SR


# ---------- dsp ----------
def mono(x):
    return x.mean(axis=1) if x.ndim == 2 else x


def trim(x, thresh=0.01):
    m = np.abs(mono(x))
    idx = np.where(m > thresh * (m.max() + 1e-9))[0]
    if len(idx) == 0:
        return x
    a, b = max(idx[0] - int(0.005 * SR), 0), min(idx[-1] + int(0.02 * SR), len(x))
    return x[a:b]


def norm(x):
    return (x / (np.max(np.abs(x)) + 1e-9)).astype(np.float32)


def pad(x, n):
    if len(x) >= n:
        return x[:n]
    return np.concatenate([x, np.zeros((n - len(x),) + x.shape[1:], dtype=x.dtype)])


def mix(*xs):
    n = max(len(x) for x in xs)
    return sum(pad(x, n) for x in xs)


def sil(sec):
    return np.zeros(int(sec * SR), dtype=np.float32)


def t_axis(n):
    return np.arange(n) / SR


def bp(x, lo, hi):
    return sosfilt(butter(4, [lo, hi], btype="band", fs=SR, output="sos"), x, axis=0).astype(np.float32)


def hp(x, f):
    return sosfilt(butter(4, f, btype="high", fs=SR, output="sos"), x, axis=0).astype(np.float32)


def lp(x, f):
    return sosfilt(butter(4, f, btype="low", fs=SR, output="sos"), x, axis=0).astype(np.float32)


def split_ak(x):
    env = uniform_filter1d(np.abs(x), int(0.02 * SR))
    a, b = len(x) // 3, 2 * len(x) // 3
    cut = a + int(np.argmin(env[a:b]))
    return x[:cut], x[cut:]


def ring(x, f):
    return (x * np.sin(2 * np.pi * f * t_axis(len(x)))).astype(np.float32)


def crush(x, bits=8, down=1):
    y = np.repeat(x[::down], down)[: len(x)] if down > 1 else x
    q = 2 ** (bits - 1)
    return (np.round(y * q) / q).astype(np.float32)


def comb(x, freq, g):
    d = int(SR / freq)
    a = np.zeros(d + 1)
    a[0], a[d] = 1, -g
    return lfilter([1], a, x).astype(np.float32)


def varispeed(x, rate):
    pos = np.cumsum(rate)
    pos = pos[pos < len(x) - 1]
    return np.interp(pos, np.arange(len(x)), x).astype(np.float32)


def resample_pitch(x, ratio):
    return varispeed(x, np.full(int(len(x) / ratio) + 1, ratio))


def stft(x, n=1024, hop=256):
    w = np.hanning(n)
    x = np.concatenate([np.zeros(n), x, np.zeros(n)])
    return np.fft.rfft(np.array([x[i:i + n] * w for i in range(0, len(x) - n, hop)]), axis=1)


def istft(X, n=1024, hop=256, length=None):
    w = np.hanning(n)
    frames = np.fft.irfft(X, n=n, axis=1) * w
    y = np.zeros(hop * len(frames) + n)
    wsum = np.zeros_like(y)
    for k, f in enumerate(frames):
        y[k * hop:k * hop + n] += f
        wsum[k * hop:k * hop + n] += w ** 2
    y = (y / np.maximum(wsum, 1e-3))[n:]
    return (y[:length] if length else y).astype(np.float32)


def robotize(x, f0, n=1024):
    hop = int(SR / f0)
    w = np.hanning(n)
    y = np.zeros(len(x) + n)
    for i in range(0, len(x) - n, hop):
        mag = np.abs(np.fft.rfft(x[i:i + n] * w))
        y[i:i + n] += np.fft.fftshift(np.fft.irfft(mag, n)) * w
    return norm(y[: len(x)])


def whisperize(x, n=512, hop=64):
    X = stft(x, n, hop)
    return norm(istft(np.abs(X) * np.exp(1j * rng.uniform(0, 2 * np.pi, X.shape)), n, hop, len(x)))


def vocode(mod, carrier, n=1024, hop=256, smooth=10):
    carrier = pad(carrier, len(mod))
    M, C = stft(mod, n, hop), stft(carrier, n, hop)
    em = uniform_filter1d(np.abs(M), smooth, axis=1)
    ec = uniform_filter1d(np.abs(C), smooth, axis=1)
    return norm(istft(C * em / (ec + 1e-6), n, hop, len(mod)))


def spectral_peaks(x, keep, n=2048, hop=256):
    X = stft(x, n, hop)
    mag = np.abs(X)
    thr = -np.sort(-mag, axis=1)[:, keep - 1:keep]
    return norm(istft(np.where(mag >= thr, X, 0), n, hop, len(x)))


def freeze(x, at, sec, n=4096, hop=512):
    i = min(int(at * len(x)), max(len(x) - n, 0))
    seg = pad(x[i:i + n], n)
    mag = np.abs(np.fft.rfft(seg * np.hanning(n)))
    frames = int(sec * SR / hop)
    y = istft(mag[None, :] * np.exp(1j * rng.uniform(0, 2 * np.pi, (frames, len(mag)))), n, hop)
    return norm(y) * np.linspace(1, 0, len(y)).astype(np.float32) ** 2


def reverb(x, sec, wet, damp=3000):
    n = int(sec * SR)
    ir = lp((rng.standard_normal(n) * np.exp(-6.9 * t_axis(n) / sec)).astype(np.float32), damp)
    tail = norm(fftconvolve(x, ir).astype(np.float32))
    return pad(x, len(tail)) * (1 - wet) + tail * wet


def morse(code, f, dot=0.045):
    out = []
    for c in code:
        if c == " ":
            out.append(sil(dot * 3))
            continue
        n = int((dot if c == "." else dot * 3) * SR)
        tone = np.sign(np.sin(2 * np.pi * f * t_axis(n))) * 0.5 + np.sin(2 * np.pi * f * t_axis(n))
        env = np.minimum(1, np.minimum(np.arange(n), np.arange(n)[::-1]) / (0.003 * SR))
        out += [(tone * env).astype(np.float32), sil(dot)]
    return np.concatenate(out)


def hiss(sec):
    return bp(rng.standard_normal(int(sec * SR)).astype(np.float32), 800, 5000)


def shift(x, ratio, formant="preserved"):
    return ff(x, f"rubberband=pitch={ratio}:formant={formant}")


# ---------- render ----------
def core_step(s, y, dry):
    fx = s["fx"]
    if fx == "pitch":
        return shift(y, s["ratio"]), shift(dry, s["ratio"])
    if fx == "robot":
        y = robotize(y, s["f0"])
    elif fx == "vocoder":
        n = len(y)
        bend = 2 ** (s["glide"] / 12 * np.clip((np.arange(n) / n - 0.5) * 4, 0, 1))
        car = np.zeros(n)
        for f in s["notes"]:
            ph = np.cumsum(f * bend) / SR
            car += (2 * (ph % 1) - 1) if s["wave"] == "saw" else np.sign(np.sin(2 * np.pi * ph))
        y = vocode(y, (car + 0.03 * rng.standard_normal(n)).astype(np.float32))
    elif fx == "ring":
        y = norm(y) + s["mix"] * norm(ring(y, s["freq"]))
    elif fx == "comb":
        y = norm(y) + s["mix"] * norm(comb(y, s["freq"], s["feedback"]))
    elif fx == "sub":
        y = mix(norm(y), s["mix"] * norm(lp(shift(y, 0.5, "shifted"), 400)))
    elif fx == "drive":
        y = np.tanh(s["amount"] * norm(y))
    elif fx == "fold":
        y = np.sin(s["amount"] * norm(y))
    elif fx == "crush":
        y = crush(norm(y), s["bits"], s["down"])
    elif fx == "band":
        y = bp(y, s["lo"], s["hi"])
    elif fx == "whisper":
        y = norm(y) + s["mix"] * whisperize(y)
    elif fx == "vibrato":
        y = ff(y, f"vibrato=f={s['rate']}:d={s['depth']}")
    elif fx == "tremolo":
        y = ff(y, f"tremolo=f={s['rate']}:d={s['depth']}")
    elif fx == "gate":
        g = (np.sin(2 * np.pi * s["rate"] * t_axis(len(y))) > 0) * s["depth"] + (1 - s["depth"])
        y = y * g.astype(np.float32)
    elif fx == "phaser":
        y = ff(y, f"aphaser=type=t:speed={s['speed']}:decay=0.5")
    elif fx == "flanger":
        y = ff(y, f"flanger=delay=2:depth={s['depth']}:speed={s['speed']}:regen=40")
    elif fx == "chorus":
        d = s["depth"]
        y = ff(y, f"chorus=0.7:0.9:25|40:{0.4 * d:.3f}|{0.3 * d:.3f}:0.3|0.5:2|1.5")
    elif fx == "echo":
        y = ff(y, f"aecho=0.8:0.8:{s['ms']}:{s['decay']}")
    elif fx == "reverb":
        y = reverb(y, s["sec"], s["mix"])
    return norm(y.astype(np.float32)), dry


def intro_part(s, y):
    fx = s["fx"]
    a, k = split_ak(y)
    if fx == "stutter":
        blip = crush(a[: int(s["len_ms"] / 1000 * SR)], 8)
        return 0.55 * np.concatenate([np.concatenate([blip, sil(0.035)]) for _ in range(s["times"])])
    if fx == "roll":
        out, L = [], int(0.14 * SR)
        for i in range(s["steps"]):
            out.append(resample_pitch(a[:L], max(0.4, 1 + i * s["pitch"])) * (0.3 + i * 0.04))
            L = max(int(L * 0.8), int(0.025 * SR))
        return np.concatenate(out)
    if fx == "spinup":
        return 0.3 * lp(varispeed(y, np.linspace(0.03, 1, len(y)) ** 1.5), 1500)
    if fx == "swell":
        return 0.4 * norm(reverb(y, s["sec"], 1.0)[::-1])
    if fx == "scramble":
        seq = [k[: len(k) // 4], a[: len(a) // 3], k[: len(k) // 4][::-1], a[: len(a) // 4],
               resample_pitch(a[: len(a) // 3], 1.5)]
        return 0.6 * crush(np.concatenate(seq), 10)
    if fx == "arp":
        seg = a[: int(0.065 * SR)]
        return np.concatenate([0.5 * resample_pitch(seg, r) for r in s["ratios"]])
    if fx == "static":
        return 0.15 * norm(hiss(s["sec"]))
    raise ValueError(fx)


def tail_part(s, y):
    fx = s["fx"]
    _, k = split_ak(y)
    if fx == "freeze":
        return 0.5 * freeze(k, 0.1, s["sec"])
    if fx == "grains":
        g = int(s["size_ms"] / 1000 * SR)
        grains = [k[i:i + g] for i in range(0, len(k) - g, g)][:6]
        if not grains:
            raise RuntimeError("K segment too short for grains")
        return 0.45 * crush(np.concatenate([gr * (0.65 ** j) for j, gr in enumerate(grains * 2)]), 6, 3)
    if fx == "tapestop":
        return np.concatenate([sil(0.06), 0.4 * lp(varispeed(y, np.linspace(1, 0.03, 2 * len(y)) ** 1.5), 3000)])
    if fx == "dive":
        d = varispeed(y, np.linspace(1.0, s["depth"], int(len(y) * 1.6)))
        d = d * np.sin(2 * np.pi * np.cumsum(np.linspace(700, 25, len(d))) / SR)
        return np.concatenate([sil(0.06), 0.35 * d.astype(np.float32)])
    if fx == "morse":
        return np.concatenate([sil(0.05), 0.35 * morse(".- -.-", s["freq"])])
    if fx == "sinewave":
        return np.concatenate([sil(0.06), 0.3 * spectral_peaks(y, s["keep"])])
    if fx == "echoes":
        return None  # stereo, applied in render()
    raise ValueError(fx)


def render(r):
    global rng
    rng = np.random.default_rng(r["seed"])
    voice, text, _ = VOICES[r["voice"]]
    x = say(text, voice, r["rate"])
    y, dry = norm(x), norm(x)
    for s in r["core"]:
        y, dry = core_step(s, y, dry)
    c = r["clarity"]
    y = norm(mix(norm(y), 0.8 * c * norm(hp(dry, 2800)), 0.5 * c * dry))  # dry consonants keep A K clear
    out = y
    if r["intro"]:
        out = np.concatenate([intro_part(r["intro"], y), sil(0.06), out])
    tail = tail_part(r["tail"], y) if r["tail"] else None
    if tail is not None:
        out = np.concatenate([out, tail])
    if r["tail"] and r["tail"]["fx"] == "echoes":
        d = r["tail"]["ms"] / 1000
        L = mix(out, 0.3 * lp(np.concatenate([sil(d), out]), 4000))
        R = mix(out, 0.2 * lp(np.concatenate([sil(2 * d), out]), 4000))
        out = np.stack([pad(L, max(len(L), len(R))), pad(R, max(len(L), len(R)))], axis=1)
    elif r["width"] > 0:
        R = np.concatenate([sil(r["width"] / 1000), out])
        out = np.stack([pad(out, len(R)), R], axis=1)
    return ff(out.astype(np.float32), "acompressor=threshold=-20dB:ratio=4:attack=3:release=80:makeup=3")


# ---------- whisper check ----------
class Judge:
    def __init__(self, model):
        from faster_whisper import WhisperModel
        log(f"loading Whisper model {model} ...")
        self.m = WhisperModel(model, device="cpu", compute_type="int8")

    def hear(self, path):
        raw = subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-ac", "1", "-ar", "16000", "-f", "f32le", "-"],
                             check=True, capture_output=True).stdout
        x = np.frombuffer(raw, dtype=np.float32)
        z = np.zeros(8000, dtype=np.float32)
        outs = []
        for audio in (x, np.concatenate([z, x, z])):
            segs, _ = self.m.transcribe(audio, language="en", beam_size=5, vad_filter=False,
                                        condition_on_previous_text=False)
            outs.append(" ".join(s.text.strip() for s in segs))
        # letters A then K; repeated Ks are fine (grain tails), "aka" / "okay" are not
        ok = all(re.search(r"(^|[^a-z])a[^a-z]*k+([^a-z]|$)", o.lower()) for o in outs)
        return ok, outs


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("spec")
    p = sub.add_parser("random")
    p.add_argument("--count", type=int, required=True)
    p.add_argument("--seed", type=int, required=True)
    p = sub.add_parser("normalize")
    p.add_argument("--recipes", required=True)
    p.add_argument("--seed", type=int, required=True)
    p = sub.add_parser("render")
    p.add_argument("--recipes", required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--check", action="store_true")
    p.add_argument("--whisper-model", default="small.en")
    a = ap.parse_args()

    if a.cmd == "spec":
        print(json.dumps(spec()))
        return
    if a.cmd == "random":
        rnd = random.Random(a.seed)
        print(json.dumps({"tags": [random_recipe(rnd) for _ in range(a.count)]}, indent=1))
        return
    if a.cmd == "normalize":
        random.seed(a.seed)
        data = json.loads(Path(a.recipes).read_text())
        tags = data["tags"] if isinstance(data, dict) else data
        print(json.dumps({"tags": [normalize(t, i) for i, t in enumerate(tags)]}, indent=1))
        return

    tags = json.loads(Path(a.recipes).read_text())["tags"]
    if not tags:
        raise SystemExit("no tags in recipes")
    out = Path(a.out)
    judge = Judge(a.whisper_model) if a.check else None
    failed = 0
    for i, r in enumerate(tags):
        dst = out / f"ak_{i + 1:02d}_{r['name']}.wav"
        steps = " > ".join([r["intro"]["fx"]] if r["intro"] else []) or ""
        chain = " + ".join(s["fx"] for s in r["core"]) or "dry"
        log(f"[{i + 1}/{len(tags)}] {dst.name}  voice={r['voice']}  "
            f"{(steps + ' > ') if steps else ''}{chain}{(' > ' + r['tail']['fx']) if r['tail'] else ''}")
        for attempt in range(3):
            dur = write(dst, render(r))
            if not judge:
                break
            ok, heard = judge.hear(dst)
            log(f"    whisper: {'PASS' if ok else 'FAIL'}  heard {heard[0]!r} | {heard[1]!r}  (clarity {r['clarity']:.2f})")
            if ok:
                break
            if attempt == 0:
                r["clarity"] = min(1.0, r["clarity"] + 0.25)
            elif attempt == 1:
                r["clarity"] = 1.0
                if r["intro"]:
                    log(f"    retry: removing intro '{r['intro']['fx']}'")
                    r["intro"] = None
        else:
            failed += 1
        print(dst, flush=True)
    (out / "recipes.json").write_text(json.dumps({"tags": tags}, indent=1))
    if judge and failed:
        log(f"{failed} of {len(tags)} tags still fail the Whisper check after retries (files kept).")


if __name__ == "__main__":
    main()
PY
}

write_ai() {
    cat >"$1" <<'JS'
// Asks Gemini (via ak-gemini) for tag recipes. Inputs come from env vars. Prints JSON to stdout.
import { pathToFileURL } from 'node:url';
import path from 'node:path';

console.debug = () => {};
const dir = process.env.AK_AI_WRAPPERS_DIR;
const { Message } = await import(pathToFileURL(path.join(dir, 'ak-gemini', 'index.js')).href);
const spec = JSON.parse(process.env.AK_TAG_SPEC);
const count = Number(process.env.AK_TAG_COUNT);

const num = { type: 'number' };
const stepProps = { fx: { type: 'string' } };
for (const p of spec.params) stepProps[p] = num;
stepProps.notes = { type: 'array', items: num };
stepProps.ratios = { type: 'array', items: num };
stepProps.wave = { type: 'string', enum: ['saw', 'square'] };
const step = { type: 'object', properties: stepProps, required: ['fx'] };
const schema = {
  type: 'object',
  properties: {
    tags: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          name: { type: 'string' },
          voice: { type: 'string', enum: Object.keys(spec.voices) },
          rate: num, clarity: num, width: num,
          core: { type: 'array', items: step },
          intro: step,
          tail: step,
        },
        required: ['name', 'voice', 'core', 'clarity'],
      },
    },
  },
  required: ['tags'],
};

const systemPrompt = `You design short robot voice tags for a music producer named AK (said as the letters "A K").
A local audio engine renders each tag from your JSON recipe. Use ONLY the voices and effects in this spec.
Numbers in [lo, hi, default] form are the allowed range and default.

SPEC:
${JSON.stringify(spec, null, 1)}

Recipe fields:
- name: short snake_case label for the sound.
- voice: one voice id. Pick voices whose description fits the prompt.
- rate: speaking rate (words per minute).
- core: 1 to 4 steps, applied in order to the voice. Each step is {"fx": name, ...its params}.
- intro: optional one step from "intro". tail: optional one step from "tail". Omit them when not needed.
- clarity: how much dry consonant sound is mixed back in. The letters A K must stay easy to understand.
  Use 0.5 or more. Use 0.7 or more when the core uses robot, vocoder, fold, crush below 7 bits, or pitch below 0.8.
- width: stereo width in ms (0 = mono).
Make every tag clearly different from the others: vary voice, effects, intro and tail.`;

const msg = new Message({
  ...(process.env.MODEL ? { modelName: process.env.MODEL } : {}),
  vertexai: true,
  location: 'global',
  logLevel: 'none',
  systemPrompt,
  responseSchema: schema,
});
const res = await msg.send(`Make exactly ${count} tags for this brief: ${process.env.AK_TAG_PROMPT}`);
process.stdout.write(JSON.stringify(res.data));
JS
}

main() {
    local count=6 out="" seed="" recipe="" check=0 dry_run=0
    local -a args=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help) usage; exit 0 ;;
            --count) need_value "$@"; count="$2"; shift 2 ;;
            --out) need_value "$@"; out="$2"; shift 2 ;;
            --seed) need_value "$@"; seed="$2"; shift 2 ;;
            --recipe) need_value "$@"; recipe="$2"; shift 2 ;;
            --check) check=1; shift ;;
            --dry-run) dry_run=1; shift ;;
            --) shift; args+=("$@"); break ;;
            -*) usage_error "unknown option: $1" ;;
            *) args+=("$1"); shift ;;
        esac
    done

    [[ "$count" =~ ^[1-9][0-9]*$ && "$count" -le 50 ]] || usage_error "--count must be 1 to 50"
    [[ -z "$seed" || "$seed" =~ ^[0-9]+$ ]] || usage_error "--seed must be a non-negative integer"
    [[ -z "$recipe" || -f "$recipe" ]] || usage_error "--recipe file not found: $recipe"
    local prompt=""
    if [[ ${#args[@]} -gt 0 ]]; then prompt="${args[*]}"; fi
    [[ -n "$seed" ]] || seed=$((RANDOM * 32768 + RANDOM))

    need uv
    need ffmpeg
    need say
    [[ -n "$recipe" || -z "$prompt" ]] || need node

    local tmp
    tmp="$(mktemp -d)"
    # shellcheck disable=SC2064  # expand $tmp now, at trap definition
    trap "rm -rf '$tmp'" EXIT
    export TMPDIR="$tmp"
    write_engine "$tmp/engine.py"

    local -a py=(uv run -q --no-project --with numpy --with scipy)
    if [[ $check -eq 1 ]]; then py+=(--with faster-whisper); fi
    py+=(python "$tmp/engine.py")

    local raw="$tmp/raw.json" recipes="$tmp/recipes.json"
    if [[ -n "$recipe" ]]; then
        log "recipes: $recipe"
        cp "$recipe" "$raw"
    elif [[ -n "$prompt" ]]; then
        local wrappers="${AK_AI_WRAPPERS_DIR:-$HOME/code/ak-ai-wrappers}"
        [[ -f "$wrappers/ak-gemini/index.js" ]] || die "ak-gemini not found at $wrappers/ak-gemini (set AK_AI_WRAPPERS_DIR)"
        write_ai "$tmp/ai.mjs"
        log "asking Gemini for $count tag recipes: $prompt"
        AK_AI_WRAPPERS_DIR="$wrappers" AK_TAG_SPEC="$("${py[@]}" spec)" AK_TAG_COUNT="$count" AK_TAG_PROMPT="$prompt" \
            node "$tmp/ai.mjs" >"$raw" || die "Gemini request failed (check: gcloud auth application-default login)"
    else
        log "random recipes, seed $seed"
        "${py[@]}" random --count "$count" --seed "$seed" >"$raw"
    fi
    "${py[@]}" normalize --recipes "$raw" --seed "$seed" >"$recipes"

    if [[ $dry_run -eq 1 ]]; then
        cat "$recipes"
        exit 0
    fi

    [[ -n "$out" ]] || out="$PWD/ak_tags_$(date +%Y%m%d_%H%M%S)"
    mkdir -p "$out"
    local -a render=(render --recipes "$recipes" --out "$out")
    if [[ $check -eq 1 ]]; then render+=(--check --whisper-model "${AK_TAG_WHISPER_MODEL:-small.en}"); fi
    "${py[@]}" "${render[@]}"
    log "done: $out (recipes.json saved; re-render with --recipe $out/recipes.json)"
}

main "$@"
