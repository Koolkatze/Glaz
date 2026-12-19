-- Menu module: the phone's screen, in four shades, the pixels four times
-- as big. ASCII only, see apps/mirilla/README.md.
--
-- The phone captures its own screen (Menu > Mirilla > Start, on the
-- phone), makes it a few dozen rows of four shades with ordered dithering,
-- and sends the rows that changed; this draws them four times the size:
-- shade 0 black (nothing lit), shades 1..3 three palette colours, dark to
-- light -- the default palette's greens, or its browns or blues. Made for
-- video: the sound stays on the phone or its headphones.
--
-- The phone calls remote(arg) (MODULE_CALL 'mirilla'):
--   'f' seq w h pal mask rows
--       a frame: seq one byte; w the bytes of a row, two pixels a byte as
--       a nibble each (0..15: the left pixel in the high two bits); h the
--       rows; pal the palette offset, so shades 1..3 are palette indices
--       pal+1..pal+3; mask (h + 7) // 8 bytes, a bit a row, row 0 the high
--       bit of the first; then w bytes for each row whose bit is set
--   's' text
--       no frame, the phone says why ('Start Mirilla on the phone')
--
-- Messages, Frame -> Host:
--   MIRILLA [0x31, 1]       -- on screen: send the phone's screen
--   MIRILLA [0x31, 0]       -- gone: stop sending
--   MIRILLA [0x31, 2, seq]  -- frame seq taken: the phone sends the next
-- One frame at a time, as Flipper's (docs/FLIPPER.md): a frame never
-- overwrites one not yet drawn. Without an answer the phone sends every
-- row again.
local _M = {}

_M.label = 'Mirilla'
_M.mode = 'app'
_M.fullscreen = true       -- no top bar: the picture only

local MIRILLA = 0x31
local WANT, DONE, TAKEN = 1, 0, 2

local SCALE = 4
-- What the wearer sees, 640x340 (docs/PROTOCOL.md); the picture is centred
-- in it, in Lua's 1-based coordinates.
local SCREEN_W, SCREEN_H = 640, 340
local MAX_W = SCREEN_W // (2 * SCALE)    -- 80 bytes, 160 pixels
local MAX_H = SCREEN_H // SCALE          -- 85 rows
local MAX_PAL = 12                       -- shade 3 is pal + 3 <= 15

local ASK_AGAIN = 3        -- s without a word from the phone: ask again
local IDLE      = 1800     -- s without a tap: closed, however much plays

-- A nibble's byte to its two pixels, each four times as wide: 2 x 2 bits
-- in, 2 x 8 bits out. string.gsub widens a whole row with it in C, with a
-- table of 16 entries, as Flipper does (docs/FLIPPER.md, "Memory and the
-- link"): a table for whole bytes would take most of the free memory.
local WIDE = {}
for n = 0, 15 do
  WIDE[string.char(n)] = string.char((n >> 2) * 0x55, (n & 3) * 0x55)
end

local w, h, pal = 0, 0, 8  -- the picture as the last frame said
local x, y, width = 1, 1, 0
local blank = ''
local rows = {}            -- row (1-based) -> its w bytes; nil if blank
local shown = false        -- a frame has come
local status = 'waiting for the phone'
local asked = nil          -- utc() when WANT went out; nil before
local heard = false        -- the phone has answered since
local touched = nil        -- utc() of the last tap, or of the start

-- Retried a little while the link is busy, as Flipper's: a lost answer
-- costs the phone 1.5 s and a whole frame.
local function send(...)
  local packet = string.char(...)
  for _ = 1, 20 do
    if pcall(frame.bluetooth.send, packet) then return end
    frame.sleep(0.005)
  end
end

local function widen(s)
  return (string.gsub(s, '.', WIDE))
end

-- Called by glaz.lua on a clear screen. One bitmap a row, four pixel rows
-- high, in four colours; a blank row draws nothing.
function _M.draw()
  if not shown then return end
  local bitmap = frame.display.bitmap
  for r = 1, h do
    local s = rows[r]
    if s then
      bitmap(x, y + (r - 1) * SCALE, width, 4, pal,
             string.rep(widen(s), SCALE))
    end
  end
end

-- A new size: the old rows no longer fit.
local function resize(nw, nh)
  w, h, rows = nw, nh, {}
  blank = string.rep('\0', w)
  width = w * 2 * SCALE
  x = 1 + (SCREEN_W - width) // 2
  y = 1 + (SCREEN_H - h * SCALE) // 2
end

local function take(arg)
  local seq, nw, nh, np = string.byte(arg, 2, 5)
  if nw < 1 or nw > MAX_W or nh < 1 or nh > MAX_H or np > MAX_PAL then
    -- answered all the same: the phone must not wait on it
    send(MIRILLA, TAKEN, seq)
    status = 'picture too big'
    rows, shown = {}, false
    return status
  end
  if nw ~= w or nh ~= h then resize(nw, nh) end
  pal = np
  local at = 6 + (h + 7) // 8
  for r = 0, h - 1 do
    if string.byte(arg, 6 + (r >> 3)) & (0x80 >> (r & 7)) ~= 0 then
      local s = string.sub(arg, at, at + w - 1)
      at = at + w
      rows[r + 1] = (#s == w and s ~= blank) and s or nil
    end
  end
  shown = true
  -- answered before it is drawn, but the next frame cannot be collected
  -- before this one is: the loop draws first
  send(MIRILLA, TAKEN, seq)
  return ''
end

function _M.remote(arg)
  heard = true
  local kind = string.sub(arg, 1, 1)
  if kind == 'f' and #arg >= 6 then
    return take(arg)
  elseif kind == 's' then
    rows, shown = {}, false
    status = string.sub(arg, 2)
    return status
  end
end

function _M.on_tap()
  touched = frame.time.utc()
end

-- Watching, no hands: the minute without a tap that closes other apps
-- does not close a picture on screen. IDLE still does.
function _M.busy()
  return shown
end

-- WANT goes from the first tick, not start(), as Flipper's: a stray frame
-- after the module closed starts it for a moment off screen, and that must
-- not ask the phone for more.
function _M.tick()
  local now = frame.time.utc()
  touched = touched or now
  if now - touched > IDLE then return 'no tap for a while', true end
  if not frame.bluetooth.is_connected() then
    asked, heard = nil, false
    rows, shown = {}, false
    return 'no phone'
  end
  if not heard and (not asked or now - asked > ASK_AGAIN) then
    asked = now
    send(MIRILLA, WANT)
  end
  if shown then return '' end
  return status
end

function _M.stop()
  if asked then send(MIRILLA, DONE) end
  w, h, rows, shown = 0, 0, {}, false
  status = 'waiting for the phone'
  asked, heard = nil, false
  touched = nil
end

return _M
