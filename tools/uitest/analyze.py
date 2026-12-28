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

Usage: analyze.py REC.mp4 CLIP.mp4 GROUNDTRUTH.csv OUT.json [CLIP_NAME]

CLIP_NAME picks one clip's rows out of a ground-truth file that covers several
(the hand-drawn real-clip file has a `clip` column).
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
    if not (1 <= fps <= 120):
        fps = FPS
    return w, h, fps


def grey_frames(path, colour=False):
    """Stream frames as 2-D grey (or 3-D rgb) uint8 arrays."""
    w, h, _ = probe(path)
    pix = 'rgb24' if colour else 'gray'
    proc = subprocess.Popen(['ffmpeg', '-v', 'error', '-i', path, '-vsync', '0',
                             '-f', 'rawvideo', '-pix_fmt', pix, '-'],
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    fb = w * h * (3 if colour else 1)
    while True:
        buf = proc.stdout.read(fb)
        if len(buf) < fb:
            break
        a = np.frombuffer(buf, dtype=np.uint8)
        yield a.reshape((h, w, 3)) if colour else a.reshape((h, w))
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
    """(x, y) of the pointer overlay cross, or None.

    The overlay draws a full-width row and a full-height column at the last touch.
    Outside the video band those lines are the only bright thing in an otherwise
    black bar, which makes them unambiguous. When the video fills the frame we fall
    back to a profile: a line pixel is much brighter than the pixels 3 px either side
    of it, on every row it crosses.
    """
    h, w = a.shape
    f = a.astype(np.int16)

    def from_bars():
        x0, y0, x1, y1 = band
        rows = list(range(max(0, y0 - 12), max(0, y0 - 1))) + list(range(y1 + 1, min(h, y1 + 12)))
        cols = list(range(max(0, x0 - 12), max(0, x0 - 1))) + list(range(x1 + 1, min(w, x1 + 12)))
        if len(rows) < 4 or len(cols) < 4:
            return None
        colscore = f[rows, :].max(axis=0)
        rowscore = f[:, cols].max(axis=1)
        cx, ry = int(np.argmax(colscore)), int(np.argmax(rowscore))
        if colscore[cx] < 70 or rowscore[ry] < 70:
            return None
        return cx, ry

    def from_profile():
        # a 1 px white line: bright, and brighter than the pixels 3 px either side,
        # on nearly every row it crosses
        mid = f[:, 3:-3]
        side = np.maximum(f[:, :-6], f[:, 6:])
        cs = ((mid >= 185) & ((mid - side) >= 15)).mean(axis=0)
        mid2 = f[3:-3, :]
        side2 = np.maximum(f[:-6, :], f[6:, :])
        rs = ((mid2 >= 185) & ((mid2 - side2) >= 15)).mean(axis=1)
        if cs.max() < 0.5 or rs.max() < 0.5:
            return None
        return int(np.argmax(cs)) + 3, int(np.argmax(rs)) + 3

    if band and (band[0] > 2 or band[1] > 2 or band[2] < w - 2 or band[3] < h - 2):
        p = from_bars()
        if p:
            return p
    return from_profile()


def load_gt(path, clip_w, clip_h, only_clip=None):
    rows = []
    with open(path, newline='', encoding='utf-8') as f:
        lines = [ln for ln in f if not ln.lstrip().startswith('#')]
    rdr = csv.DictReader(lines)
    for r in rdr:
        if only_clip and r.get('clip') and r['clip'] != only_clip:
            continue
        if 'nx1' in r and r.get('nx1'):
            nx1, ny1, nx2, ny2 = (float(r['nx1']), float(r['ny1']), float(r['nx2']), float(r['ny2']))
        else:
            w = float(r.get('W') or clip_w)
            h = float(r.get('H') or clip_h)
            nx1, ny1 = float(r['x1']) / w, float(r['y1']) / h
            nx2, ny2 = float(r['x2']) / w, float(r['y2']) / h
        rows.append({'t': float(r.get('time_s') or r['t_s']), 'target': r.get('target', 'T'),
                     'nbox': (nx1, ny1, nx2, ny2)})
    rows.sort(key=lambda r: r['t'])
    return rows


def main():
    rec, clip, gt_path, out_path = sys.argv[1:5]
    only_clip = sys.argv[5] if len(sys.argv) > 5 else None
    rw, rh, rfps = probe(rec)
    cw, ch, cfps = probe(clip)
    band = find_band(rec)

    clip_thumbs = np.array([thumb(a) for a in grey_frames(clip)])
    clip_t = np.arange(len(clip_thumbs)) / cfps

    gt = load_gt(gt_path, cw, ch, only_clip)

    frames = []
    for i, a in enumerate(grey_frames(rec, colour=True)):
        g = a.mean(axis=2).astype(np.uint8)
        p = touch_point(g, band)
        r, gg, b = a[:, :, 0].astype(np.int16), a[:, :, 1].astype(np.int16), a[:, :, 2].astype(np.int16)
        red = int(((r > 170) & (gg < 90) & (b < 90)).sum())
        blue = int(((b > 150) & (r < 90) & (gg < 90)).sum())
        frames.append({'i': i, 't': round(i / rfps, 3),
                       'touch': list(p) if p else None,
                       'red_px': red, 'blue_px': blue,
                       'th': thumb(g)})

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
        # several targets can share a moment (the clip has C at the crosshair and D far
        # right at 20-24 s). The aim's job is the nearest target to the aim zone, so when
        # a moment has more than one, score against the one nearest the frame centre.
        cand = [r for r in gt if abs(r['t'] - t) <= 0.25]
        if not cand:
            return None
        near = min(abs(r['t'] - t) for r in cand)
        cand = [r for r in cand if abs(r['t'] - t) <= near + 0.02]
        if len(cand) > 1:
            cand.sort(key=lambda r: ((r['nbox'][0] + r['nbox'][2]) / 2 - 0.5) ** 2
                      + ((r['nbox'][1] + r['nbox'][3]) / 2 - 0.5) ** 2)
        return cand[0]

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

    # hold drift: per contiguous run of injections against the same labelled target
    runs, cur = [], []
    for f in inj:
        g = gt_at(f['clip_t'])
        if not g:
            continue
        if cur and (f['i'] - cur[-1][0]['i'] > 3 or g['target'] != cur[-1][1]['target']):
            runs.append(cur)
            cur = []
        cur.append((f, g))
    if cur:
        runs.append(cur)

    hold = []
    for r in runs:
        if len(r) < 3:
            continue
        dx = [(f['touch_n'][0] - (g['nbox'][0] + g['nbox'][2]) / 2) * cw for f, g in r]
        dy = [(f['touch_n'][1] - (g['nbox'][1] + g['nbox'][3]) / 2) * ch for f, g in r]
        hold.append({'target': r[0][1]['target'], 'frames': len(r),
                     'from_clip_t': r[0][0]['clip_t'], 'to_clip_t': r[-1][0]['clip_t'],
                     'drift_x_px': round(max(dx) - min(dx), 1),
                     'drift_y_px': round(max(dy) - min(dy), 1),
                     'std_px': round(float((np.std(dx) ** 2 + np.std(dy) ** 2) ** 0.5), 1)})

    # hand-off: the clip's own target change, and how long until the touch sits on the new one
    changes = []
    for a, b in zip(gt, gt[1:]):
        if a['target'] != b['target']:
            changes.append((b['t'], b['target']))
    handoff = []
    tol = 0.05 * cw
    for t0, tgt in changes:
        after = [f for f in inj if f['clip_t'] >= t0]
        settled = None
        for k, f in enumerate(after):
            g = gt_at(f['clip_t'])
            if not g or g['target'] != tgt:
                continue
            cx, cy = (g['nbox'][0] + g['nbox'][2]) / 2, (g['nbox'][1] + g['nbox'][3]) / 2
            d = (((f['touch_n'][0] - cx) * cw) ** 2 + ((f['touch_n'][1] - cy) * ch) ** 2) ** 0.5
            if d <= tol:
                nxt = after[k:k + 3]
                ok = True
                for f2 in nxt:
                    g2 = gt_at(f2['clip_t'])
                    if not g2:
                        continue
                    c2 = ((g2['nbox'][0] + g2['nbox'][2]) / 2, (g2['nbox'][1] + g2['nbox'][3]) / 2)
                    d2 = (((f2['touch_n'][0] - c2[0]) * cw) ** 2 + ((f2['touch_n'][1] - c2[1]) * ch) ** 2) ** 0.5
                    if d2 > tol:
                        ok = False
                        break
                if ok:
                    settled = f['clip_t']
                    break
        handoff.append({'target_change_at_clip_t': round(t0, 3), 'new_target': tgt,
                        'settled_at_clip_t': settled,
                        'latency_s': round(settled - t0, 3) if settled is not None else None})

    # lock time: from the first frame the app drew a detection box to the first injection
    first_red = next((f for f in frames if f.get('red_px', 0) > 200), None)
    first_inj = inj[0] if inj else None
    lock = None
    if first_red and first_inj:
        lock = round(first_inj['clip_t'] - first_red['clip_t'], 3)

    # how far one injection moves the point from the one before it
    moves = []
    for a, b in zip(inj, inj[1:]):
        if b['i'] - a['i'] > 6:
            continue
        dx = (b['touch_n'][0] - a['touch_n'][0]) * cw
        dy = (b['touch_n'][1] - a['touch_n'][1]) * ch
        moves.append(round((dx * dx + dy * dy) ** 0.5, 1))

    window = [f for f in frames if gt_at(f['clip_t'])]
    # the app's own drawing: a red box round a detection, a blue box round the track
    det = [f for f in frames if f.get('red_px', 0) > 200]
    track = [f for f in frames if f.get('blue_px', 0) > 200]
    gt_frames = [f for f in frames if gt_at(f['clip_t'])]
    res = {
        'recording': {'w': rw, 'h': rh, 'fps': rfps, 'frames': len(frames), 'band': band},
        'app_drawing': {'frames_with_red_box': len(det), 'frames_with_blue_box': len(track),
                        'detection_rate_on_gt_frames': round(len([f for f in gt_frames if f.get('red_px', 0) > 200]) / len(gt_frames), 3) if gt_frames else None,
                        'median_red_px': int(np.median([f.get('red_px', 0) for f in frames])) if frames else 0},
        'clip': {'w': cw, 'h': ch, 'fps': cfps, 'frames': len(clip_thumbs)},
        'frames_with_touch': sum(1 for f in frames if f.get('touch')),
        'injections': len(inj),
        'gt_frames_in_recording': len(window),
        'injection_rate': round(len(inj) / len(window), 3) if window else None,
        'lock': {'first_detection_clip_t': first_red['clip_t'] if first_red else None,
                 'first_injection_clip_t': first_inj['clip_t'] if first_inj else None,
                 'lock_time_s': lock},
        'movement': {'n': len(moves),
                     'median_px': round(float(np.median(moves)), 1) if moves else None,
                     'max_px': max(moves) if moves else None},
        'hold': hold,
        'handoff': handoff,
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
    print(json.dumps({k: res[k] for k in ('recording', 'app_drawing', 'clip', 'frames_with_touch',
                                          'injections', 'gt_frames_in_recording', 'injection_rate',
                                          'lock', 'movement', 'hold', 'handoff')}, indent=1)[:3000])
    print('landing:', json.dumps({k: v for k, v in res['landing'].items() if k != 'per_frame'}))


if __name__ == '__main__':
    main()
