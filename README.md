# scope

xy / ms oscilloscope for [norns](https://monome.org/docs/norns/)

CRT phosphor beam. listens to hardware input, master output, or both. analysis only — no audio out.

## requirements

- norns
- **SYSTEM > RESTART after first install** so `Engine_Scope` compiles

## controls

| control | function |
|---------|----------|
| **K1** | MS / XY / WAVE |
| **K2** | freeze (E1 still trims) |
| **K3** | random cheat mode + amount (no chrome) |
| **E1** | gain (trim; auto-gain on by default) |
| **E2** | timebase (3ms–11s window) |
| **E3** | fade (0 = this frame only) |

source defaults to **I+O**. change it in PARAMS > source. boot prompt ("waiting for audio / or play the tape") clears on signal or any key/enc.

PARAMS > **coupling**: **ac** (default, LeakDC) or **dc** (slow CV / LFO). norns line ins are still hardware-AC-ish; dc mode stops the software high-pass.

PARAMS > display: **circle** and **axes** (off by default), **fade** 0–1 (default 0).

PARAMS > cheat (display only, audio unchanged):

| cheat | what it does |
|-------|----------------|
| **off** | real L/R |
| **quad** | mid vs delayed mid. mono sine → ellipse/circle |
| **bloom** | delayed L mixed into R. fake width on dual-mono |
| **mirror** | 4-fold reflection |
| **kaleido** | 4-fold rotation |
| **spin** | slow rotation. **cheat amt** = speed |

**cheat amt** = delay (quad/bloom) or spin rate.

### modes

| mode | display |
|------|---------|
| **MS** | goniometer. mid vertical, side horizontal. mono = upright line. out-of-phase = flat. stereo = bloom. |
| **XY** | classic lissajous. L → X, R → Y. in-phase mono = diagonal. |
| **WAVE** | triggered oscilloscope for synth audio and CV. L over R if both live; one channel fills the screen if the other is silent. rising-edge trigger. Hz / period in chrome. no cheat. |

default: **MS**, source **I+O**, auto-gain on, fade 0.

### source

JACK tap into `SuperCollider:in`. restored to input on unload.

| source | tap |
|--------|-----|
| **in** | hardware ADC |
| **out** | master mix (monitor + engine + softcut + tape + fx) |
| **both** | input + output summed |

auto-gain and display gain live in lua. engine stores raw samples, so freeze then twist E1 still zooms the frame.

## install

```text
rsync -va --exclude .git . norns.local:~/dust/code/scope/
```

then **SYSTEM > RESTART** after engine changes (`Engine_Scope.sc`). lua-only edits: reload the script.
