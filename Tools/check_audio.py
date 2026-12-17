"""Reproduce Luno's codec and native queue checks with no network or audio output.

Python 3.10+ and pip packages av, numpy and (Windows x64) ziglang==0.14.1.
Run python Tools/check_audio.py. Add --generate to recreate all six synthetic
fixtures. This desktop decoder and C test is separate from iOS.
"""
import ctypes as ct
from hashlib import sha256
from itertools import product
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

import av
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
SAMPLES = ROOT / "LunoTests"
RATE = 44_100
TRACKS = {"Pulse.flac": ("flac", [45, 64, 69, 73, 71]),
          "Coast.m4a": ("alac", [42, 69, 76, 73, 69])}


def original(notes):
    """Two seconds of original pitched plucks, stereo with gentle note panning."""
    t = np.arange(2 * RATE) / RATE
    wave = np.zeros((len(t), 2))
    for pitch, onset, pan in zip(notes, [0, .03, .4, .8, 1.2], [0, -.3, .25, -.2, .3]):
        dt = np.maximum(0, t - onset)
        phase = 2 * np.pi * 440 * 2 ** ((pitch - 69) / 12) * dt
        envelope = (1 - np.exp(-dt * 180)) * np.exp(-dt * (1.8 if pitch < 50 else 4))
        pluck = (np.sin(phase) + .17 * np.sin(2 * phase) + .06 * np.sin(3 * phase))
        wave += (pluck * envelope)[:, None] * np.array([1 - pan, 1 + pan])
    wave *= np.minimum(1, (2 - t) / .12)[:, None]
    return np.rint(wave * (10_000 / np.max(np.abs(wave)))).astype(np.int16)


def encode(path, codec, pcm):
    fmt = {"flac": "s16", "alac": "s16p", "aac": "fltp", "libmp3lame": "fltp"}[codec]
    with av.open(str(path), "w") as file:
        file.metadata.update(title=path.stem, artist="Luno", album="Soundcheck")
        stream = file.add_stream(codec, rate=RATE)
        stream.codec_context.layout, stream.codec_context.format = "stereo", fmt
        samples = pcm.reshape(1, -1) if fmt == "s16" else pcm.T.copy()
        if fmt == "fltp":
            samples = samples.astype(np.float32) / 32768
        frame = av.AudioFrame.from_ndarray(samples, format=fmt, layout="stereo")
        frame.sample_rate = RATE
        for packet in stream.encode(frame):
            file.mux(packet)
        for packet in stream.encode():
            file.mux(packet)


def decode(path):
    with av.open(str(path)) as file:
        stream, = file.streams.audio
        codec = stream.codec_context.name
        assert stream.codec_context.rate == RATE and stream.codec_context.channels == 2, path.name
        chunks = []
        for frame in file.decode(stream):
            data = frame.to_ndarray()
            chunks.append(data.T if frame.format.is_planar else data.reshape(-1, 2))
        assert chunks, path.name
        return codec, np.concatenate(chunks)


def high_resolution():
    # 1/8 s of low-level stereo triangles. Use all low 8 bits of each 24-bit sample.
    x = np.arange(12000, dtype=np.int32)
    left = (np.abs((x + 80) % 320 - 160) - 80) * 973
    right = (np.abs((x + 60) % 240 - 120) - 60) * 617
    return np.column_stack([left, right]) << 8


def generate_controls():
    encode(SAMPLES / "Control.mp3", "libmp3lame", original(TRACKS["Coast.m4a"][1]))
    for name, codec, fmt in (("Tide.flac", "flac", "s32"), ("Orbit.m4a", "alac", "s32p")):
        with av.open(str(SAMPLES / name), "w") as file:
            file.metadata.update(title=Path(name).stem, artist="Luno", album="Luno 96")
            stream = file.add_stream(codec, rate=96000)
            stream.codec_context.layout, stream.codec_context.format = "stereo", fmt
            pcm = high_resolution()
            samples = pcm.reshape(1, -1) if fmt == "s32" else pcm.T.copy()
            frame = av.AudioFrame.from_ndarray(samples, format=fmt, layout="stereo")
            frame.sample_rate = 96000
            for packet in stream.encode(frame):
                file.mux(packet)
            for packet in stream.encode():
                file.mux(packet)


def codecs():
    for name, codec in (("Tide.flac", "flac"), ("Orbit.m4a", "alac")):
        with av.open(str(SAMPLES / name)) as file:
            stream, = file.streams.audio
            assert stream.codec_context.name == codec and stream.codec_context.rate == 96000
            frames = [f.to_ndarray().T if f.format.is_planar else f.to_ndarray().reshape(-1, 2)
                      for f in file.decode(audio=0)]
            pcm = np.concatenate(frames)
            assert pcm.dtype == np.int32 and (pcm & 0xff00).any()
            np.testing.assert_array_equal(pcm, high_resolution())
            print(f"PASS {name}: exact stereo PCM at 24 bit / 96000 Hz, {len(pcm)} frames")
    for name, (codec, notes) in TRACKS.items():
        actual_codec, pcm = decode(SAMPLES / name)
        assert codec == actual_codec and pcm.dtype == np.int16
        np.testing.assert_array_equal(pcm, original(notes))
        print(f"PASS {name}: {codec}, {len(pcm)} stereo frames, 16 bit / {RATE} Hz, "
              f"exact PCM SHA256 {sha256(pcm.tobytes()).hexdigest()}")
    control, lossy = decode(SAMPLES / "Lossy.m4a")
    expected = original(TRACKS["Coast.m4a"][1])
    assert control == "aac" and len(lossy) >= len(expected)
    # AAC encoders can retain a priming frame. Compare the same 2 seconds on both decoders.
    assert len(lossy) - len(expected) <= 2048
    aligned = max((lossy[i:i + len(expected)] for i in (0, 1024) if i + len(expected) <= len(lossy)),
                  key=lambda data: np.corrcoef(data.ravel(), expected.ravel())[0, 1])
    assert not np.array_equal(expected, np.rint(aligned * 32768).astype(np.int16))
    assert np.corrcoef(aligned.ravel(), expected.ravel())[0, 1] > .95
    print("PASS same .m4a extension, decoded AAC correlates with the source but has different PCM")
    codec, samples = decode(SAMPLES / "Control.mp3")
    assert codec in {"mp3", "mp3float"} and abs(len(samples) - len(expected)) < 1152
    n = min(len(samples), len(expected))
    assert np.corrcoef(samples[:n].ravel(), expected[:n].ravel())[0, 1] > .95
    print(f"PASS MP3, {len(samples)} stereo frames, {RATE} Hz, matching tone sequence")


def compile_queue(tmp):
    src = ROOT / "Luno/Core/QueueCore.c"
    if os.name == "nt":
        import ziglang
        zig = Path(ziglang.__file__).parent / "zig.exe"
        # This pure C module uses no CRT. Compile and link it without a Windows SDK.
        obj, lib = tmp / "queue.obj", tmp / "queue.dll"
        subprocess.run([zig, "clang", "-target", "x86_64-windows-gnu", "-nostdinc",
                        "-isystem", zig.parent / "lib/include", "-ffreestanding",
                        "-O2", "-c", "-o", obj, src], check=True)
        subprocess.run([zig, "lld-link", "/NOENTRY", "/DLL", "/NODEFAULTLIB",
                        "/EXPORT:luno_step", "/EXPORT:luno_restore", "/EXPORT:luno_position",
                        f"/OUT:{lib}", obj], check=True)
    else:
        lib = tmp / "queue.so"
        subprocess.run(["cc", "-shared", "-fPIC", "-O2", src, "-o", lib], check=True)
    return lib


def native(lib):
    q = ct.CDLL(str(lib))
    flags = ct.POINTER(ct.c_uint8)
    q.luno_step.argtypes = [flags] + [ct.c_int32] * 5
    q.luno_restore.argtypes = [flags, ct.c_int32, ct.c_int32]
    q.luno_step.restype = q.luno_restore.restype = ct.c_int32
    q.luno_position.argtypes = [ct.c_double] * 2
    q.luno_position.restype = ct.c_double
    return q


def queue_cases(q):
    assert q.luno_step(None, 1, 0, 1, 0, 0) == q.luno_restore(None, 1, 0) == -1
    steps = restores = 0
    for n in range(7):
        for bits in product([0, 1], repeat=n):
            flags = (ct.c_uint8 * n)(*bits)
            valid = [i for i in range(n) if bits[i]]
            for i in range(-1, n + 1):
                start = i if 0 <= i < n else 0
                expected = next((v for v in valid if v >= start), valid[0] if valid else -1)
                assert q.luno_restore(flags, n, i) == expected
                restores += 1
                if not 0 <= i < n:
                    assert q.luno_step(flags, n, i, 1, 1, 1) == -1
                    continue
                for d, mode, ended in product([-1, 1], range(3), [0, 1]):
                    ordered = valid[::d]
                    edge = ordered[0] if mode == 1 and valid else -1
                    expected = next((v for v in ordered if (v - i) * d > 0), edge)
                    if mode == 2 and ended and i in valid:
                        expected = i
                    assert q.luno_step(flags, n, i, d, mode, ended) == expected
                    steps += 1
    for bad in [-1, 0, 2, 4, float("nan"), float("inf"), -float("inf")]:
        assert q.luno_position(bad, 2) == 0
    assert q.luno_position(.75, 2) == q.luno_position(.75, 0) == .75
    print(f"PASS QueueCore.c: {steps} transitions, {restores} restores, "
          "null pointers, invalid cursors and invalid times")


def offline(q, state):
    # Two local files, a server-only track and a duplicate queue occurrence.
    names = ["Pulse.flac", "remote-only", "Coast.m4a", "Pulse.flac"]
    flags = (ct.c_uint8 * len(names))(*[(SAMPLES / name).is_file() for name in names])
    assert list(flags) == [1, 0, 1, 1]
    cursor, sequence = 0, []
    while cursor != -1 and len(sequence) < len(names):
        codec, pcm = decode(SAMPLES / names[cursor])
        sequence.append(codec)
        if cursor == 2:
            state.write_text(json.dumps(dict(entries=names, cursor=cursor, seconds=.75)))
        cursor = q.luno_step(flags, len(names), cursor, 1, 0, 1)
    assert sequence == ["flac", "alac", "flac"] and cursor == -1
    print("PASS offline decode order FLAC -> ALAC -> FLAC, remote-only entry skipped")


def restart(q, state):
    saved = json.loads(state.read_text())
    paths = [SAMPLES / item for item in saved["entries"]]
    flags = (ct.c_uint8 * len(paths))(*[p.is_file() for p in paths])
    cursor = q.luno_restore(flags, len(paths), saved["cursor"])
    assert cursor == 2
    codec, pcm = decode(paths[cursor])
    offset = int(q.luno_position(saved["seconds"], len(pcm) / RATE) * RATE)
    assert codec == "alac" and offset == 33_075
    np.testing.assert_array_equal(pcm[offset:], original(TRACKS["Coast.m4a"][1])[33_075:])
    print("PASS new Python process + QueueCore.c: restored ALAC at 0.75 s from JSON")


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Run the tests without Python -O")
    if sys.argv[1:2] == ["--child"]:
        q, state = native(sys.argv[2]), Path(sys.argv[3])
        if sys.argv[4] == "restart":
            restart(q, state)
        else:
            codecs()
            queue_cases(q)
            offline(q, state)
    else:
        if sys.argv[1:] == ["--generate"]:
            SAMPLES.mkdir(exist_ok=True)
            for name, (codec, notes) in TRACKS.items():
                encode(SAMPLES / name, codec, original(notes))
            encode(SAMPLES / "Lossy.m4a", "aac", original(TRACKS["Coast.m4a"][1]))
            generate_controls()
        elif sys.argv[1:]:
            sys.exit("Usage: python Tools/check_audio.py [--generate]")
        # Subprocesses release the DLL before Windows cleans the temporary folder.
        with tempfile.TemporaryDirectory() as folder:
            tmp = Path(folder)
            lib = compile_queue(tmp)
            command = [sys.executable, __file__, "--child", lib, tmp / "state.json"]
            subprocess.run(command + ["save"], check=True)
            subprocess.run(command + ["restart"], check=True)
