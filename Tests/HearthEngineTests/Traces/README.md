# Mover traces

A mover trace is a consumer's neutral export of what moved in its simulation: per frame, every mover's kind, its
point on the ground plane, its height and its facing. It holds no projection, no draw order and no screen
coordinates. The harness reads one (`MoverTrace`, E-TRACE-1) and converts it to one scene file per frame
(`MoverScenes`, E-TRACE-2); the engine itself reads none.

## The pinned trace

| What | Value |
|---|---|
| File | `peak-wave.json` |
| Source | tower-defence-game, `Traces/peak-wave.json` |
| Source commit | fba0d2a |
| SHA-256 | 576694e690a1e8c9954fafbb28fe3b3af3644c3c4ed9d0ff62b690a19cec234d |
| Size | 561538 bytes |
| Content | wave 18, 90 frames from tick 35474 at 30 ticks per second, the fullest frame 220 movers |

The file is a copy, byte for byte, and is never edited here: a new export is a new copy with its commit and its
hash in this table, in the same commit (E-TRACE-3 holds the file to the hash). The kind ids in it are the
consumer's data; no engine or harness source names one.

## Format, version 1

As the source's `Traces/README.md` states it at that commit (HE-51, Decision of 2026-12-05).

JSON, UTF-8, integers and strings only. The writer emits the fields in the order below, one mover per line:

```
{"version":1,"ticksPerSecond":30,"unitsPerTile":60000,"seed":1,"wave":18,
"kinds":["a","b","c"],
"frames":[
{"tick":29938,"movers":[
[558,2,780000,244000,120000,0],
...
]},
...
]}
```

| Field | Meaning |
|---|---|
| `version` | The format, `1`. A reader refuses any other before it reads the rest |
| `ticksPerSecond` | The run's fixed step: consecutive frames are `1 / ticksPerSecond` s apart |
| `unitsPerTile` | Distance units in one tile, and height units in one level |
| `seed` | The run's seed |
| `wave` | The wave the frames are from, counting from 1 |
| `kinds` | The content's ids of what moves; a mover's `kind` is an index into this list |
| `frames` | In tick order; each is `tick` (the run's tick, consecutive) and `movers` |
| a mover | `[id, kind, x, y, h, facing]`, in spawn order |

A mover's fields:

- `id`: unique in the run and the same from frame to frame, so a mover can be followed across frames. A mover
  that is absent from the next frame has left the run.
- `x`, `y`: the point on the ground plane, in units. `x` runs east, `y` south; the centre of grid cell
  (column `c`, row `r`, from the north-west) is `(c * unitsPerTile, r * unitsPerTile)`, so a cell spans
  `[c * unitsPerTile - unitsPerTile / 2, c * unitsPerTile + unitsPerTile / 2)` on each axis. The pinned trace's
  map is 28 x 28 cells.
- `h`: the height in units, `level * unitsPerTile` on flat ground (levels 0 to 2 in the pinned trace). On a ramp
  it is continuous, linear from the lower level at the ramp's lower edge to the upper level at its upper edge. A
  flier's `h` is the level of the ground under it; how high it is drawn above that is the art's.
- `facing`: the direction of travel, one of 8, clockwise from north: 0 north (`y` decreasing), 1 north-east,
  2 east, 3 south-east, 4 south, 5 south-west, 6 west, 7 north-west.
