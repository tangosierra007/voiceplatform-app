"""How loud the app was, from a recording that is deleted afterwards."""

import array
import math
import sys
from pathlib import Path


def _dbfs(value: float) -> float:
    return round(20 * math.log10(max(value, 1) / 32768), 1)


def measure(path: Path) -> dict | None:
    """Seconds, RMS and peak in dBFS; None if nothing was recorded.

    Reads 16-bit mono WAV by hand: FreeSWITCH fills in the header's lengths
    only when it closes the file, and this is used while a call is up too.
    """
    try:
        data = path.read_bytes()
    except OSError:
        return None
    body = data.find(b"data", 12)
    if data[:4] != b"RIFF" or body < 0:
        return None
    rate = int.from_bytes(data[24:28], "little")
    samples = array.array("h", data[body + 8:len(data) - (len(data) - body) % 2])
    if sys.byteorder == "big":
        samples.byteswap()
    if not samples:
        return None
    # In small parts, so that this thread lets the relay's carry the sound on time.
    total = peak = 0
    for i in range(0, len(samples), 4000):
        part = samples[i:i + 4000]
        total += sum(s * s for s in part)
        peak = max(peak, max(part), -min(part))
    rms = math.sqrt(total / len(samples))
    return {"seconds": round(len(samples) / rate, 1), "rmsDbfs": _dbfs(rms),
            "peakDbfs": _dbfs(peak)}
