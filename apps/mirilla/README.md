# Mirilla

The phone's screen on the glasses, Game Boy style: four shades of one
colour, each pixel drawn four times as big. Meant for a video in full
screen and landscape, YouTube say, with the sound on the phone or its
headphones.

Apps > Mirilla. Frame only. Started on the phone: Menu > Mirilla > Start,
which Android asks about first.

## Screens

On Frame, before the phone sends anything:

![Frame](screens/frame.png)

A frame of 128 x 72 pixels, drawn 512 x 288 in the middle of what the
wearer sees, in green:

![Frame, a picture](screens/frame-picture.png)

The same in amber (Menu > Mirilla > Colours):

![Frame, amber](screens/frame-amber.png)

## How it works

The phone captures its own screen with Android's MediaProjection
(`MirillaService.kt`), crops it to 16:9, shrinks it to 128 x 72 or 96 x 54
by averaging, stretches its levels between the 2nd and 98th percentile and
dithers it to four shades with a 4 x 4 Bayer matrix, keeping a pixel's
shade unless it moved clearly past a step, so still parts do not flicker
(`MirillaQuantizer.java`).

The module asks for pictures with `MIRILLA` `[1]` when it comes on screen,
again every 3 s until it hears from the phone, and says `[0]` when it goes.
The phone (`lib/services/mirilla.dart`) answers with `MODULE_CALL`
`mirilla`:

- `f` `seq` `w` `h` `pal` `mask` `rows`: a frame. `w` is bytes a row, two
  pixels a byte, a nibble each, the left pixel in its high two bits; `h`
  rows; `pal` the palette offset (shades 1..3 are palette entries
  `pal + 1` .. `pal + 3`, 0 is black); `mask` is `(h + 7) // 8` bytes, a bit
  a row from the high bit of the first; then the rows whose bit is set,
  only those that changed since the last frame the glasses took.
- `s` `text`: words instead of a picture.

The glasses keep the picture, draw the rows they got with
`frame.display.bitmap` at four times the size, and answer
`[2, seq]`. The phone sends the next frame only then, or after 1.5 s
without an answer, all rows again: frames the glasses cannot keep up with
are skipped, never queued. A tap clears the picture and asks again.

While a picture is on screen the module stays open; with none for a
minute it closes as other apps do, and it closes after 30 minutes without
a tap.

Tests: [`test_mirilla.py`](test_mirilla.py).
