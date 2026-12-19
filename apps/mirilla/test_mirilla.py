"""Mirilla (apps/mirilla/mirilla.lua): the phone's screen in four shades, as
the phone captures and sends it (apps/mirilla/README.md). The module asks
the phone for the picture (MIRILLA [1]), asks again while the phone is
silent, draws the rows of each frame four times the size -- shade 0 black,
shades 1..3 the palette indices after the frame's offset -- centred in what
the wearer sees, answers every frame with its seq (MIRILLA [2, seq]), shows
the phone's words instead of a picture, and says it is done (MIRILLA [0])
when it closes. A picture on screen keeps it open without taps, but not
past half an hour. Frame only: it has no Halo part.
"""
import pytest

from glasses import APP_START, MODULE_CALL, MENU_OPEN

pytestmark = pytest.mark.module("mirilla")

MIRILLA = 0x31
WANT, DONE = bytes([MIRILLA, 1]), bytes([MIRILLA, 0])

SCALE = 4
GREEN, AMBER, BLUE = 8, 5, 11            # palette offsets: shades pal+1..+3
DARKGREEN, LIGHTGREEN = 9, 11            # shade 1 and shade 3 in green
BROWN, YELLOW = 6, 8                     # shade 1 and shade 3 in amber


def origin(w_px: int, h: int) -> tuple[int, int]:
    """The picture's top left, 1-based, centred in 640x340."""
    return 1 + (640 - w_px * SCALE) // 2, 1 + (340 - h * SCALE) // 2


def row(shades: list[int]) -> bytes:
    """A row of shades 0..3, two pixels a byte, the left in the high bits."""
    assert len(shades) % 2 == 0
    return bytes((shades[i] << 2) | shades[i + 1]
                 for i in range(0, len(shades), 2))


def frame_msg(seq: int, rows: dict[int, bytes], w_px: int = 128,
              h: int = 72, pal: int = GREEN) -> bytes:
    """'f' seq w h pal mask rows."""
    mask = bytearray((h + 7) // 8)
    body = b""
    for r in sorted(rows):
        mask[r >> 3] |= 0x80 >> (r & 7)
        body += rows[r]
    return b"f" + bytes([seq, w_px // 2, h, pal]) + bytes(mask) + body


def mirilla(glasses, payload: bytes):
    """The phone calls the module (MODULE_CALL 'mirilla'), binary and all."""
    glasses.send(MODULE_CALL, b"mirilla\n" + payload)
    glasses.advance(0.2)


def pixel(glasses, x: int, y: int) -> int:
    """The palette index shown at 1-based (x, y)."""
    return glasses.emu.display.front[(y - 1) * 640 + (x - 1)]


def shade_at(glasses, col: int, r: int, w_px: int = 128, h: int = 72):
    """The palette index of picture pixel (col, r), at each of the 4x4
    screen pixels it is drawn as; one value if they all agree."""
    x0, y0 = origin(w_px, h)
    seen = {pixel(glasses, x0 + SCALE * col + dx, y0 + SCALE * r + dy)
            for dx in range(SCALE) for dy in range(SCALE)}
    assert len(seen) == 1, seen
    return seen.pop()


def lit(glasses) -> int:
    return sum(1 for p in glasses.emu.display.front if p)


def opened(glasses):
    glasses.clear_sent()
    glasses.open_app("mirilla")
    return glasses


RAMP = row([0, 1, 2, 3] * 32)            # 128 pixels: the four shades
FULL = row([3] * 128)


# ---------------------------------------------------------------- devices

def test_only_frame_has_it(tmp_path):
    from sandbox import modules
    assert "mirilla" in modules("frame")
    assert "mirilla" not in modules("halo")


# ---------------------------------------------------------------- opening

def test_opens_full_screen_and_asks_the_phone(glasses):
    opened(glasses)
    assert glasses.sent(APP_START)
    assert glasses.sent(MIRILLA) == [WANT]
    text = glasses.screen_text()
    assert "waiting for the phone" in text
    assert "Mirilla" not in text                 # no top bar, no crumbs
    glasses.assert_ok()


def test_asks_again_every_few_seconds_while_the_phone_is_silent(glasses):
    opened(glasses)
    glasses.advance(10)
    wants = glasses.sent(MIRILLA)
    assert wants.count(WANT) >= 3
    assert set(wants) == {WANT}
    glasses.assert_ok()


def test_stops_asking_once_the_phone_answers(glasses):
    opened(glasses)
    mirilla(glasses, b"sStart Mirilla on the phone")
    glasses.clear_sent()
    glasses.advance(10)
    assert glasses.sent(MIRILLA) == []
    assert "Start Mirilla on the phone" in glasses.screen_text()
    glasses.assert_ok()


# ---------------------------------------------------------------- frames

def test_the_four_shades_are_black_and_three_greens(glasses):
    opened(glasses)
    mirilla(glasses, frame_msg(1, {0: RAMP}))
    assert shade_at(glasses, 0, 0) == 0          # shade 0: nothing lit
    assert shade_at(glasses, 1, 0) == DARKGREEN
    assert shade_at(glasses, 2, 0) == DARKGREEN + 1
    assert shade_at(glasses, 3, 0) == LIGHTGREEN
    assert shade_at(glasses, 127, 0) == LIGHTGREEN
    glasses.screenshot("mirilla-ramp")
    glasses.assert_ok()


def test_the_palette_offset_comes_with_the_frame(glasses):
    opened(glasses)
    mirilla(glasses, frame_msg(1, {0: RAMP}, pal=AMBER))
    assert shade_at(glasses, 1, 0) == BROWN
    assert shade_at(glasses, 3, 0) == YELLOW
    mirilla(glasses, frame_msg(2, {}, pal=BLUE))  # no rows: only the colours
    assert shade_at(glasses, 1, 0) == 12         # NIGHTBLUE
    assert shade_at(glasses, 3, 0) == 14         # SKYBLUE
    glasses.assert_ok()


def test_a_picture_is_centred_four_times_the_size(glasses):
    opened(glasses)
    mirilla(glasses, frame_msg(1, {0: FULL, 71: FULL}))
    x0, y0 = origin(128, 72)
    assert (x0, y0) == (65, 27)
    assert pixel(glasses, x0, y0) == LIGHTGREEN
    assert pixel(glasses, x0 - 1, y0) == 0       # nothing left of it
    assert pixel(glasses, x0, y0 - 1) == 0       # nor above
    assert pixel(glasses, x0 + 511, y0 + 287) == LIGHTGREEN  # last pixel
    assert pixel(glasses, x0 + 512, y0 + 287) == 0
    assert pixel(glasses, x0 + 511, y0 + 288) == 0
    assert lit(glasses) == 2 * 512 * SCALE       # two rows, nothing else
    glasses.assert_ok()


def test_a_smaller_picture_is_centred_too(glasses):
    opened(glasses)
    mirilla(glasses, frame_msg(1, {0: row([3] * 96)}, w_px=96, h=54))
    x0, y0 = origin(96, 54)
    assert (x0, y0) == (129, 63)
    assert pixel(glasses, x0, y0) == LIGHTGREEN
    assert pixel(glasses, x0 - 1, y0) == 0
    assert pixel(glasses, x0 + 383, y0 + 3) == LIGHTGREEN
    assert pixel(glasses, x0 + 384, y0) == 0
    glasses.assert_ok()


def test_a_frame_is_answered_with_its_seq(glasses):
    opened(glasses)
    mirilla(glasses, frame_msg(1, {0: FULL}))
    glasses.clear_sent()
    mirilla(glasses, frame_msg(200, {1: FULL}))
    assert glasses.sent(MIRILLA) == [bytes([MIRILLA, 2, 200])]
    glasses.assert_ok()


def test_a_frame_changes_only_the_rows_it_sends(glasses):
    opened(glasses)
    mirilla(glasses, frame_msg(1, {0: FULL, 10: FULL}))
    mirilla(glasses, frame_msg(2, {10: RAMP}))
    assert shade_at(glasses, 1, 0) == LIGHTGREEN  # row 0 as it was
    assert shade_at(glasses, 1, 10) == DARKGREEN  # row 10 the new one
    glasses.assert_ok()


def test_a_blank_row_clears_it(glasses):
    opened(glasses)
    mirilla(glasses, frame_msg(1, {5: FULL}))
    mirilla(glasses, frame_msg(2, {5: bytes(64)}))
    assert lit(glasses) == 0
    glasses.assert_ok()


def test_a_whole_picture_in_one_frame(glasses):
    opened(glasses)
    mirilla(glasses, frame_msg(1, {r: RAMP for r in range(72)}))
    assert shade_at(glasses, 2, 0) == DARKGREEN + 1
    assert shade_at(glasses, 3, 71) == LIGHTGREEN
    glasses.screenshot("mirilla-full")
    glasses.assert_ok()


def test_a_new_size_starts_from_a_clean_picture(glasses):
    opened(glasses)
    mirilla(glasses, frame_msg(1, {0: FULL}))
    mirilla(glasses, frame_msg(2, {1: row([3] * 96)}, w_px=96, h=54))
    x0, y0 = origin(96, 54)
    assert pixel(glasses, x0, y0) == 0           # row 0 of the old size gone
    assert pixel(glasses, x0, y0 + SCALE) == LIGHTGREEN
    assert pixel(glasses, 65, 27) == 0           # where the old one was
    glasses.assert_ok()


def test_a_picture_too_big_is_answered_and_not_drawn(glasses):
    opened(glasses)
    glasses.clear_sent()
    mirilla(glasses, frame_msg(7, {0: row([3] * 162)}, w_px=162, h=72))
    assert glasses.sent(MIRILLA) == [bytes([MIRILLA, 2, 7])]
    assert "picture too big" in glasses.screen_text()
    assert LIGHTGREEN not in glasses.emu.display.front   # only the words
    glasses.clear_sent()
    mirilla(glasses, frame_msg(8, {0: FULL}, pal=13))  # shade 3 past 15
    assert glasses.sent(MIRILLA) == [bytes([MIRILLA, 2, 8])]
    assert 16 not in glasses.emu.display.front
    assert shade_at(glasses, 0, 0) == 0
    glasses.assert_ok()


def test_a_cut_off_row_is_left_blank(glasses):
    opened(glasses)
    mirilla(glasses, frame_msg(1, {0: FULL}))
    mirilla(glasses, frame_msg(2, {0: FULL[:10]}))
    assert lit(glasses) == 0
    glasses.assert_ok()


def test_a_short_frame_is_ignored(glasses):
    opened(glasses)
    mirilla(glasses, frame_msg(1, {0: FULL}))
    glasses.clear_sent()
    mirilla(glasses, b"f\x02\x40")
    assert glasses.sent(MIRILLA) == []
    assert shade_at(glasses, 0, 0) == LIGHTGREEN
    glasses.assert_ok()


def test_the_phones_words_replace_the_picture(glasses):
    opened(glasses)
    mirilla(glasses, frame_msg(1, {0: FULL}))
    mirilla(glasses, b"sStart Mirilla on the phone")
    glasses.advance(3)
    assert lit(glasses) > 0                      # the words are lit
    assert shade_at(glasses, 0, 0) == 0
    assert "Start Mirilla on the phone" in glasses.screen_text()
    glasses.screenshot("mirilla-words")
    glasses.assert_ok()


# ---------------------------------------------------------------- closing

def test_a_double_tap_closes_it_and_tells_the_phone(glasses):
    opened(glasses)
    mirilla(glasses, frame_msg(1, {0: FULL}))
    glasses.clear_sent()
    glasses.tap(2)
    assert DONE in glasses.sent(MIRILLA)
    assert glasses.sent(MENU_OPEN)
    glasses.assert_ok()


def test_a_frame_after_it_closed_is_not_taken(glasses):
    opened(glasses)
    glasses.tap(2)
    glasses.clear_sent()
    mirilla(glasses, frame_msg(9, {0: FULL}))
    glasses.advance(5)
    assert glasses.sent(MIRILLA) == []
    glasses.assert_ok()


def test_a_picture_on_screen_keeps_it_open_without_taps(glasses):
    # watching a video: nobody taps, and a still scene sends no frames
    opened(glasses)
    mirilla(glasses, frame_msg(1, {0: FULL}))
    glasses.clear_sent()
    glasses.advance(600)
    assert DONE not in glasses.sent(MIRILLA)
    assert shade_at(glasses, 0, 0) == LIGHTGREEN
    glasses.assert_ok()


def test_without_a_picture_it_closes_after_a_minute(glasses):
    opened(glasses)
    mirilla(glasses, b"sStart Mirilla on the phone")
    glasses.clear_sent()
    glasses.advance(55)
    assert DONE not in glasses.sent(MIRILLA)
    glasses.advance(10)                          # past APP_TIMEOUT
    assert DONE in glasses.sent(MIRILLA)
    glasses.assert_ok()


def test_half_an_hour_without_a_tap_closes_it_however_much_plays(glasses):
    opened(glasses)
    for seq in range(29):                        # 29 x 60 s = 1740 s
        mirilla(glasses, frame_msg(seq, {seq % 72: FULL}))
        glasses.advance(60)
    assert DONE not in glasses.sent(MIRILLA)
    for seq in range(29, 32):                    # past 1800 s
        mirilla(glasses, frame_msg(seq, {seq % 72: FULL}))
        glasses.advance(60)
    assert DONE in glasses.sent(MIRILLA)
    assert glasses.sent(MENU_OPEN)
    glasses.assert_ok()


def test_a_tap_resets_the_half_hour(glasses):
    opened(glasses)
    for seq in range(40):                        # 40 x 60 s = 2400 s
        if seq == 20:
            glasses.tap(1)                       # at 1200 s
        mirilla(glasses, frame_msg(seq, {seq % 72: FULL}))
        glasses.advance(60)
    assert DONE not in glasses.sent(MIRILLA)
    glasses.assert_ok()


def test_opened_again_it_asks_again_from_a_clean_screen(glasses):
    opened(glasses)
    mirilla(glasses, frame_msg(1, {0: FULL}))
    glasses.tap(2)
    opened(glasses)
    assert glasses.sent(MIRILLA) == [WANT]
    assert "waiting for the phone" in glasses.screen_text()
    assert lit(glasses) > 0 and shade_at(glasses, 0, 0) == 0
    glasses.assert_ok()


# ---------------------------------------------------------------- the link

def test_without_the_phone_it_says_so_and_asks_when_it_is_back(frame):
    opened(frame)
    mirilla(frame, frame_msg(1, {0: FULL}))
    frame.emu.connected = False
    frame.advance(2)
    assert "no phone" in frame.screen_text()
    assert shade_at(frame, 0, 0) == 0            # the old picture is gone
    frame.clear_sent()
    frame.emu.connected = True
    frame.advance(2)
    assert frame.sent(MIRILLA) == [WANT]
    frame.assert_ok()


def test_halo_ignores_a_call_for_it(halo):
    halo.clear_sent()
    mirilla(halo, frame_msg(1, {0: FULL}))
    halo.advance(1)
    assert halo.sent(MIRILLA) == []
    halo.assert_ok()
