"""生成两段可分辨的原创测试音频。只在重新制作资源时需要 Python 和 ffmpeg。"""
import array
import math
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
rate = 24000
for name, triad in [('dawn', (60, 64, 67)), ('dusk', (67, 63, 60))]:
    pcm = array.array('h')
    for i in range(12 * rate):
        beat, t = divmod(i / rate, 0.75)
        freq = 440 * 2 ** ((triad[int(beat) % 3] - 69) / 12)
        phase = 2 * math.pi * freq * t
        envelope = min(1, t / .025) * math.exp(-4 * t) * min(1, (.75 - t) / .09)
        pcm.append(round(4200 * envelope * (math.sin(phase) + .18 * math.sin(2 * phase))))
    if sys.byteorder != 'little':
        pcm.byteswap()
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-f', 's16le', '-ar', str(rate), '-ac', '1', '-i', 'pipe:0',
                    '-c:a', 'aac', '-b:a', '48k', '-movflags', '+faststart', str(root / f'AnhePlayer/Resources/{name}.m4a')],
                   input=pcm.tobytes(), check=True)
