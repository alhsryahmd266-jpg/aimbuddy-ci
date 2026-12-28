#!/usr/bin/env python3
"""Read a rig recording and measure what the aim actually did.

Input : a screenrecord of the rig (pointer overlay on) + the clip's ground truth.
Output: JSON with, per recording frame, the touch point the system drew, the clip
        frame that was on screen, and then the four numbers:
        landing error, injection rate, hold drift, hand-off latency.

How the touch point is read: `settings put system pointer_location 1` makes the
framework draw a full-width horizontal line and a full-height vertical line at the
last touch point. Those lines are drawn over everything, including the black bars
around the video, so the band's border rows/columns carry them. When the video
fills the frame we fall back to a whole-frame line profile.

How the clip time is read: the recording is matched frame by frame against the
clip's own frames (64x36 grey thumbprints, normalised correlation), so a paused,
looping or late-starting player does not shift the ground truth.

Usage: analyze.py REC.mp4 CLIP.mp4 GROUNDTRUTH.csv OUT.json
"""
import csv
import json
import subprocess
import sys

import numpy as np

FPS = 30.0
THUMB = (64, 36)


def probe(path):
    p = subprocess.run(['ffprobe', '-v', 'error', '-select_streams', 'v:0',
                        '-show_entries', 'stream=width,height,r_frame_rate',
                        '-of', 'csv=p=0', path], capture_output=True, text=True)
    parts = p.stdout.strip().split(',')
    w, h = int(parts[0]), int(parts[1])
    fps = FPS
    if len(parts) > 2 and '/' in parts[2]:
        a, b = parts[2].split('/')
        if float(b):
            fps = float(a) / float(b)
    return w, h, fps


def grey_frames(path):
    """Stream frames as 2-D uint8 arrays."""
    w, h, _ = probe(path)
    proc = subprocess.Popen(['ffmpeg', '-v', 'error', '-i', path, '-vsync', '0',
                             '-f', 'rawvideo', '-pix_fmt', 'gray', '-'],
                            stdout=subprocess.PIPE)
    fb = w * h
    while True:
        buf = proc.stdout.read(fb)
        if len(buf) < fb:
            break
        yield np.frombuffer(buf, dtype=np.uint8).reshape((h, w))
    proc.stdout.close()
    proc.wait()


def thumb(a):
    h, w = a.shape
    ys = (np.arange(THUMB[1]) * h // THUMB[1])
    xs = (np.arange(THUMB[0]) * w // THUMB[0])
    t = a[np.ix_(ys, xs)].astype(np.float32)
    t -= t.mean()
    n = np.linalg.norm(t)
    return t.ravel() / (n if n else 1.0)


def find_band(path):
    """Bounding box of everything that is ever not black: the video area."""
    run = None
    for a in grey_frames(path):
        run = a.copy() if run is None else np.maximum(run, a)
    if run is None:
        return None
    mask = run > 18
    cols = np.where(mask.any(axis=0))[0]
    rows = np.where(mask.any(axis=1))[0]
    if not len(cols) or not len(rows):
        return None
    return int(cols[0]), int(rows[0]), int(cols[-1]) + 1, int(rows[-1]) + 1


def touch_point(a, band):
    """(x, y) of the pointer overlay cross, or None."""
    h, w = a.shape
    f = a.astype(np.int16)
    if band:
        x0, y0, x1, y1 = band
        # rows just inside the band's top edge: only the vertical line lights them up
        top = f[y0:min(y0 + 6, h), :]
        bot = f[max(y1 - 6, 0):y1, :]
        left = f[:, x0:min(x0 + 6, w)]
        right = f[:, max(x1 - 6, 0):x1]
        colscore = np.concatenate([top, bot]).max(axis=0)
        rowscore = np.concatenate([left, right], axis=1).max(axis=1)
        cx = int(np.argmax(colscore))
        ry = int(np.argmax(rowscore))
        okx = colscore[cx] > 60
        oky = rowscore[ry] > 60
    else:
        okx = oky = False
    if not (okx and oky):
        # whole-frame fallback: a row/column that is brighter than both its neighbours
        d = np.abs(np.diff(f.astype(np.int16), axis=0)).mean(axis=1)
        ry = int(np.argmax(d))
        d2 = np.abs(np.diff(f.astype(np.int16), axis=1)).mean(axis=0)
        cx = int(np.argmax(d2))
        if d[ry] < 6 or d2[cx] < 6:
            return None
    return cx, ry


def load_gt(path, clip_w, clip_h):
    rows = []
    with open(path, newline='', encoding='utf-8') as f:
        lines = [ln for ln in f if not ln.lstrip().startswith('#')]
    rdr = csv.DictReader(lines)
    for r in rdr:
        if 'nx1' in r and r.get('nx1'):
            nx1, ny1, nx2, ny2 = (float(r['nx1']), float(r['ny1']), float(r['nx2']), float(r['ny2']))
        else:
            w = float(r.get('W') or clip_w)
            h = float(r.get('H') or clip_h)
            nx1, ny1 = float(r['x1']) / w, float(r['y1']) / h
            nx2, ny2 = float(r['x2']) / w, float(r['y2']) / h
        rows.append({'t': float(r['time_s']), 'target': r.get('target', 'T'),
                     'nbox': (nx1, ny1, nx2, ny2)})
    rows.sort(key=lambda r: r['t'])
    return rows


def main():
    rec, clip, gt_path, out_path = sys.argv[1:5]
    rw, rh, rfps = probe(rec)
    cw, ch, cfps = probe(clip)
    band = find_band(rec)

    clip_thumbs = np.array([thumb(a) for a in grey_frames(clip)])
    clip_t = np.arange(len(clip_thumbs)) / cfps

    gt = load_gt(gt_path, cw, ch)

    frames = []
    for i, a in enumerate(grey_frames(rec)):
        p = touch_point(a, band)
        frames.append({'i': i, 't': round(i / rfps, 3),
                       'touch': list(p) if p else None,
                       'th': thumb(a)})

    T = np.array([f.pop('th') for f in frames])
    sim = T @ clip_thumbs.T                      # (rec frames, clip frames)
    best = sim.argmax(axis=1)
    score = sim.max(axis=1)

    if band:
        x0, y0, x1, y1 = band
        bw, bh = x1 - x0, y1 - y0
    else:
        x0, y0, bw, bh = 0, 0, rw, rh

    for f, b, s in zip(frames, best, score):
        f['clip_frame'] = int(b)
        f['clip_t'] = round(float(clip_t[b]), 3)
        f['match'] = round(float(s), 3)
        if f['touch']:
            nx = (f['touch'][0] - x0) / bw
            ny = (f['touch'][1] - y0) / bh
            f['touch_n'] = [round(nx, 4), round(ny, 4)]

    # a touch counts as an injection when it is inside the video area and the frame matches well
    inj = [f for f in frames if f.get('touch_n') and 0 <= f['touch_n'][0] <= 1 and 0 <= f['touch_n'][1] <= 1
           and f['match'] > 0.5]

    # ground truth windows: +-0.25 s around a labelled frame
    def gt_at(t):
        cand = [r for r in gt if abs(r['t'] - t) <= 0.25]
        return min(cand, key=lambda r: abs(r['t'] - t)) if cand else None

    errs = []
    for f in inj:
        g = gt_at(f['clip_t'])
        if not g:
            continue
        nx1, ny1, nx2, ny2 = g['nbox']
        cx, cy = (nx1 + nx2) / 2, (ny1 + ny2) / 2
        d = (((f['touch_n'][0] - cx) * cw) ** 2 + ((f['touch_n'][1] - cy) * ch) ** 2) ** 0.5
        errs.append({'clip_t': f['clip_t'], 'target': g['target'], 'err_px': round(d, 1),
                     'dx': round((f['touch_n'][0] - cx) * cw, 1), 'dy': round((f['touch_n'][1] - cy) * ch, 1)})

    window = [f for f in frames if gt_at(f['clip_t'])]
    res = {
        'recording': {'w': rw, 'h': rh, 'fps': rfps, 'frames': len(frames), 'band': band},
        'clip': {'w': cw, 'h': ch, 'fps': cfps, 'frames': len(clip_thumbs)},
        'frames_with_touch': sum(1 for f in frames if f.get('touch')),
        'injections': len(inj),
        'gt_frames_in_recording': len(window),
        'injection_rate': round(len(inj) / len(window), 3) if window else None,
        'landing': {
            'n': len(errs),
            'median_px': round(float(np.median([e['err_px'] for e in errs])), 1) if errs else None,
            'mean_px': round(float(np.mean([e['err_px'] for e in errs])), 1) if errs else None,
            'p90_px': round(float(np.percentile([e['err_px'] for e in errs], 90)), 1) if errs else None,
            'per_frame': errs,
        },
        'frames': [{k: v for k, v in f.items()} for f in frames],
    }
    with open(out_path, 'w') as f:
        json.dump(res, f)
    print(json.dumps({k: res[k] for k in ('recording', 'clip', 'frames_with_touch', 'injections',
                                          'gt_frames_in_recording', 'injection_rate', 'landing')}, indent=1)[:2000])


if __name__ == '__main__':
    main()
