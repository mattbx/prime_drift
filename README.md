# prime_drift

tape loop drifter for norns - four softcut loops at prime lengths that never line up, drifting slowly through the stereo field.

prime_drift records a sound into four tape loops and lets them overdub themselves. Each loop length is rounded to a prime number of samples, so the four loops share no common factor and only line up again after a very long time: the mix keeps shifting and never repeats audibly. Blur bleeds each loop into its partner on the other side, slow LFOs bent by a Lorenz attractor drift the loops around the stereo field, and one space knob opens up norns' reverb. Freeze holds everything as it is, clear wipes it, and auto record grabs new bits of the source on its own.

![prime_drift on norns](prime_drift.png)

**work in progress** - playable and stable in testing, the sound and controls are still being tuned.

## requirements

- norns
- the [space](https://github.com/mattbx/space) library (one-knob reverb), installed alongside
- optional: a line or mic input. Without one it plays a sound file (norns' own `tehn/whirl1.aif` by default, or any file you pick)

## install

```
;install https://github.com/mattbx/space
;install https://github.com/mattbx/prime_drift
```

## controls

- E1 - feedback (how much of each pass survives)
- E2 - blur (each loop bleeds into its partner on the other side)
- E3 - speed (tape speed, -50% to +100%)
- K2 - record on / off
- K3 - reverse
- hold K1:
  - E1 - space (one-knob reverb)
  - E2 - drift (how far the loops wander in stereo)
  - E3 - tone (a lowpass on the loops; with the worn path it darkens every pass)
  - K2 - freeze (nothing decays, nothing new comes in)
  - K3 - clear

With an arc, rings 1-3 do the same as E1-E3 (hold K1 for the second layer), and ring 4 adds a fourth knob. One full turn covers the whole range.

| ring | turn | hold K1 + turn |
|---|---|---|
| 1 | feedback | space |
| 2 | blur | drift |
| 3 | speed | tone |
| 4 | record level | chaos |

Pushing (any ring, or the single key on newer arcs) turns record on or off, like K2. Each ring also shows its own loop: ring 1 is the shortest. A bright dot runs round with the loop and drags a tail that gets longer as feedback goes up, and a dim bar from the top shows the ring's value (speed grows clockwise for faster, anticlockwise for slower). The bar lights up while you turn. The tails stop when frozen, and the dots dim when record is off.

On the screen, the four loops are rings around one centre, shortest inside. Each head drags a tail that gets longer as feedback goes up. Your values sit on the right, and the row you're turning lights up. The top right shows what's happening: rec, frz, clear, auto, rev.

## params

- **feedback, blur, drift, space, speed, tone** - as on the encoders
- **chaos** - how much the Lorenz attractor bends the drift (also arc ring 4 with K1)
- **size** - S, M or L sets of prime loop lengths
- **reverse, record, freeze** - as on the keys
- **auto record** - switches record on and off at random times, so the loops keep catching new material
- **auto gap** - the average time between takes (each wait is 0.4 to 1.6 times this, takes are about a third as long)
- **seam fade** - the crossfade at each loop's join (10, 50 or 150 ms)
- **feedback path** - exact keeps each pass sample-true; worn sends it back through the input, so it darkens and smears a little every time round
- **wet level** - the loops in the output
- **source** - file, input or both
- **file** - any sound file (up to 60 s is used)
- **record level** - how loud the source is written into the loops (also arc ring 4)
- **dry level** - the file straight to the output
- **clear loops** - the same as K1 + K3

## how it works

Each loop is a softcut voice that plays and records over itself, so the loop length is the delay time and feedback is the overdub level. Loops 1 and 2 record the left side of the source, 3 and 4 the right. Blur mixes each pair as a rotation (each loop keeps feedback × cos and sends feedback × sin to its partner, one way positive and the other negative), so turning blur up mixes without adding energy and the loops can't run away. Drift moves each pan on its own slow LFO, never across the centre. A slowed-down Lorenz attractor bends the LFO rates, and the whole field sways on two prime periods.

Clear runs an erase pass, not just a buffer wipe: it stops writing for one full trip round the longest loop, so sound already in flight can't sneak back in.

## credits

- the drift-looper idea was sparked by reading [DriftStation](https://github.com/danikoenig/DriftStation) by danikoenig, a plugin inspired by the Cosmos drifting memory station pedal by [SOMA Laboratory](https://somasynths.com). Ideas only: no code came from either, and prime_drift's loops, blur and drift are written from scratch for softcut.
- space reverb: [mattbx/space](https://github.com/mattbx/space) (MIT)

prime_drift is an unofficial take, not affiliated with or endorsed by DriftStation or SOMA Laboratory.

## how it was made

Claude (Anthropic's AI) and I made this together. I'd love to say I wrote every line myself, but that would be a bit of a fib: Claude did the heavy lifting, and I planned, steered and listened with real ears. Every change was run through a stubbed norns in plain Lua before I played it. I had fun, and so can you.

## licence

MIT, see `LICENSE`.
