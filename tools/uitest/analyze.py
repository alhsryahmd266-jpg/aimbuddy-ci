#!/usr/bin/env python3
"""Read a screen recording of the rig and pull out where the aim went.

The system pointer overlay draws a full-width horizontal line and a full-height
vertical line at the last touch point, so the intersection of the two strongest
line rows/columns in a frame is that point. Nothing here needs the app to log
anything.

Usage: analyze.py REC.mp4 GROUNDTRUTH.csv OUT.json
"""
import csv, json, os, subprocess, sys, tempfile

import numpy as np
from PIL import Image


def frames(video, workdir, fps=30, limit=None):
    """Yield (index, ndarray) for each frame of the recording."""
    cmd = ['ffmpeg', '-v', 'error', '-i', video, '-vsync', '0', '-f', 'rawvideo',
           '-pix_fmt', 'rgb24', '-']
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE)
    size = None
    idx = 0
    while True:
        head = proc.stdout.read(4)
        if not head:
            break
        # probe size once from the stream
        if size is None:
            probe = subprocess.run(['ffprobe', '-v', 'error', '-select_streams', 'v:0',
                                    '-show_entries', 'stream=width,height', '-of', 'csv=p=0', video],
                                   capture_output=True, text=True)
            w, h = probe.stdout.strip().split(',')
            size = (int(w), int(h))
            frame_bytes = size[0] * size[1] * 3
        buf = head + proc.stdout.read(frame_bytes - 4)
        if len(buf) < frame_bytes:
            break
        arr = np.frombuffer(buf, dtype=np.uint8).reshape((size[1], size[0], 3))
        yield idx, arr
        idx += 1
        if limit and idx >= limit:
            break
    proc.stdout.close()
    proc.wait()


def touch_point(arr):
    """Intersection of the pointer overlay's two lines, or None."""
    h, w, _ = arr.shape
    f = arr.astype(np.int16)
    # the overlay lines are drawn brighter than what is behind them
    row_med = np.median(f, axis=2)
    # a line row: a long run of pixels well above the row's own median
    rowscore = (row_med > np.median(row_med) + 18).sum(axis=1)
    colscore = (row_med > np.median(row_med) + 18).sum(axis=0)
    ry = int(np.argmax(rowscore))
    cx = int(np.argmax(colscore))
    if rowscore[ry] < w * 0.5 or colscore[cx] < h * 0.5:
        return None
    return cx, ry


def main():
    rec, gt_path, out_path = sys.argv[1], sys.argv[2], sys.argv[3]
    gt = []
    with open(gt_path, newline='') as f:
        for row in csv.DictReader(f):
            gt.append({'frame': int(row['frame']), 'time': float(row['time_s']), 'target': row['target'],
                       'cx': float(row['cx']), 'cy': float(row['cy'])})
    points = []
    with tempfile.TemporaryDirectory() as td:
        for i, arr in frames(rec, td):
            p = touch_point(arr)
            points.append({'frame': i, 'time': round(i / 30.0, 3), 'x': p[0] if p else None, 'y': p[1] if p else None})
    with open(out_path, 'w') as f:
        json.dump({'points': points, 'groundtruth': gt}, f)
    seen = [p for p in points if p['x'] is not None]
    print(f"frames {len(points)}, with a touch point {len(seen)}")
    if seen:
        print(f"first touch at frame {seen[0]['frame']} ({seen[0]['time']}s), last at {seen[-1]['frame']}")


if __name__ == '__main__':
    main()
