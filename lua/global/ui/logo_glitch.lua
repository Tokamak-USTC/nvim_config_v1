-- Glitch animations for braille art. Each constructor takes the art (and optionally
-- overrides for DEFAULTS) and returns a ticker that is called once per frame (~30 ms)
-- and returns (frame, color, t):
--   frame  the art text for this tick
--   color  highlight index: 0 normal, 1 and 2 glitch colors
--   t      burst intensity, 0 when calm, so other effects can follow the art
local M = {}

local bit = require("bit")
local braille = require("global.ui.braille")

local BLANK = braille.BLANK

-- Glitch tuning. Chances and sizes are scaled by the burst intensity t (0..1),
-- so each value is what you get at the peak of the main burst.
-- flip / spark / line (the per-tick texture) apply to both animations; the rest
-- only to M.procedural. Overrides merge with vim.tbl_deep_extend (lists are replaced).
local DEFAULTS = {
  -- One procedural cycle in ticks (~32 ms each). peak = 0 is calm; length varies by ±jitter.
  timeline = {
    { length = 50, jitter = 20, peak = 0 }, -- calm
    { length = 24, jitter = 3, peak = 1 }, -- main burst
    { length = 15, peak = 0 },
    { length = 12, peak = 0.35 }, -- aftershock
  },
  hold = { min = 1, max = 3 }, -- ticks a glitch layout stays on screen before re-rolling
  tear = { bands = 5, rows = 4, shift = 9 }, -- bands of rows shifted sideways
  smear = 0.35, -- a row is replaced by the row above it
  dropout = 0.1, -- per row: blanked out
  flip = 0.15, -- per lit cell: one braille dot toggles
  spark = 0.002, -- per blank cell: a single dot appears
  -- Line sparks over blank cells; thick = chance a line is 2 dots tall instead of 1.
  line = { tries = 1.5, chance = 0.5, min = 2, max = 6, thick = 0.3 },
  -- Shake. x also sets the side margins. right / down: probability of moving in that
  -- direction (0.5 = no preference). quadrant: chance a shake moves only one of four
  -- quadrants, split at a random point inside the art, instead of the whole frame.
  -- A whole-frame y shake is capped by the art's blank rows so the art is never cut.
  shake = { x = 9, x_chance = 0.5, y = 2, y_chance = 0.3, right = 0.5, down = 0.5, quadrant = 0.5 },
  color = { 0.3, 0.2 }, -- chance of highlight color 1 and 2 (otherwise 0)
}

-- Horizontal strokes at each dot-row height: 1 dot tall and 2 dots tall.
local THIN = { 0x09, 0x12, 0x24, 0xC0 } -- ⠉ ⠒ ⠤ ⣀
local THICK = { 0x1B, 0x36, 0xE4 } -- ⠛ ⠶ ⣤

local function chance(p)
  return math.random() < p
end

-- Random integer in 1..ceil(limit); limit must be > 0.
local function magnitude(limit)
  return math.random(1, math.ceil(limit))
end

local function random_dot()
  return bit.lshift(1, math.random(0, 7))
end

-- New row of `width` cells: `row` moved dx cells right (left if negative), blank-padded.
local function shifted(row, dx, width)
  local out = {}
  for i = 1, width do
    out[i] = row[i - dx] or BLANK
  end
  return out
end

local function row_is_blank(row)
  for _, ch in ipairs(row) do
    if not braille.is_blank(ch) then
      return false
    end
  end
  return true
end

-- Per-cell texture: lit cells lose or gain a dot, blank cells rarely spark.
local function noise(ch, t, cfg)
  local d = braille.dots(ch)
  if d and d > 0 then
    if chance(cfg.flip * t) then
      return braille.char(bit.bxor(d, random_dot()))
    end
  elseif braille.is_blank(ch) and chance(cfg.spark * t) then
    return braille.char(random_dot())
  end
  return ch
end

-- Per-tick texture over `rows`: dot flips, single-dot sparks and thin line sparks.
-- Returns new rows of the same lengths; `rows` itself is not modified.
local function texture(rows, t, cfg)
  local out = {}
  for r, row in ipairs(rows) do
    local cells = {}
    for i, ch in ipairs(row) do
      cells[i] = noise(ch, t, cfg)
    end
    out[r] = cells
  end

  local line = cfg.line
  for _ = 1, math.random(0, math.ceil(line.tries * t)) do
    local row = out[math.random(#out)]
    if chance(line.chance) and #row > 0 then
      local col = math.random(#row)
      local strokes = chance(line.thick) and THICK or THIN
      local glyph = braille.char(strokes[math.random(#strokes)])
      for i = col, math.min(#row, col + math.random(line.min, line.max) - 1) do
        if braille.is_blank(row[i]) then
          row[i] = glyph
        end
      end
    end
  end
  return out
end

-- Burst intensity at tick 1..length: fast attack, long decay (sin(pi * sqrt(x))
-- peaks a quarter of the way in), with ±30% per-tick jitter so bursts never repeat.
-- Not clamped: peak > 1 just makes texture() denser.
local function envelope(tick, length, peak)
  local x = tick / (length + 1)
  local t = peak * math.sin(math.pi * math.sqrt(x)) ^ 0.6
  return t * (0.7 + 0.6 * math.random())
end

-- Ticker that loops over `stages` forever and returns the burst intensity for each tick.
local function timeline(stages)
  local index, tick, length = 0, 0, 0
  return function()
    if tick >= length then
      index = index % #stages + 1
      local jitter = stages[index].jitter or 0
      length = math.max(1, stages[index].length + math.random(-jitter, jitter))
      tick = 0
    end
    tick = tick + 1
    local peak = stages[index].peak
    -- Clamped to 1: the procedural shake and tears size themselves by t.
    return peak == 0 and 0 or math.min(1, envelope(tick, length, peak))
  end
end

-- Fixed-frame glitch: shows `original` while calm and plays the hand-drawn `glitch_frames`
-- (a list of texts) in bursts, with texture on top.
---@param original string
---@param glitch_frames string[]
---@param overrides? table for DEFAULTS
function M.frames(original, glitch_frames, overrides)
  local cfg = vim.tbl_deep_extend("force", DEFAULTS, overrides or {})
  -- peak: texture intensity at the height of that stage (1 = procedural main burst).
  local stages = {
    { length = 60, mode = "static" },
    { length = 15, mode = "forward", frame_start = 6, peak = 0.9 },
    { length = 20, mode = "static" },
    { length = 8, mode = "backward", frame_start = 7, peak = 0.9 },
  }
  local frames = vim.tbl_map(braille.split, glitch_frames)
  local index, tick = 1, 0

  local function frame_rows(stage)
    if stage.mode == "forward" then
      return frames[1 + (stage.frame_start + tick) % #frames]
    elseif stage.mode == "backward" then
      return frames[1 + (stage.frame_start - tick) % #frames]
    end
    return frames[math.random(#frames)] -- "random"
  end

  return function()
    if tick == stages[index].length then
      index = index % #stages + 1
      tick = 0
    end
    local stage = stages[index]
    local frame, color, t = original, 0, 0
    if stage.mode ~= "static" then
      local rows = frame_rows(stage)
      t = envelope(tick + 1, stage.length, stage.peak or 1)
      frame = braille.join(texture(rows, t, cfg))
      local roll = math.random()
      color = roll < 0.75 and 0 or roll < 0.9 and 1 or 2
    end
    tick = tick + 1
    return frame, color, t
  end
end

-- Procedural glitch: every frame is computed from `original` only.
---@param original string
---@param overrides? table for DEFAULTS
function M.procedural(original, overrides)
  local cfg = vim.tbl_deep_extend("force", DEFAULTS, overrides or {})
  local margin = cfg.shake.x

  -- The art as a grid of cells with side margins, so every frame has the same width
  -- and centering it never jumps.
  local art = braille.split(original)
  local art_width = 0
  for _, row in ipairs(art) do
    art_width = math.max(art_width, #row)
  end
  local width, height = art_width + 2 * margin, #art
  local base = {}
  for r, row in ipairs(art) do
    base[r] = shifted(row, margin, width)
  end
  local blank_row = shifted({}, 0, width)
  local clean = braille.join(base)

  -- Blank rows above and below the art: how far the whole frame can shake vertically.
  local room_up, room_down = 0, 0
  while room_up < height and row_is_blank(base[room_up + 1]) do
    room_up = room_up + 1
  end
  while room_down < height and row_is_blank(base[height - room_down]) do
    room_down = room_down + 1
  end

  -- Shake offsets, plus the quadrant they apply to (nil = the whole frame).
  local function new_shake(t)
    local shake = cfg.shake
    local in_quadrant = chance(shake.quadrant)
    local dx, dy = 0, 0
    if chance(shake.x_chance * t) then
      dx = magnitude(shake.x * t)
      dx = chance(shake.right) and dx or -dx
    end
    if chance(shake.y_chance * t) then
      local down = chance(shake.down)
      -- A quadrant pulls in rows from its neighbours, so only the whole frame needs room.
      local room = in_quadrant and shake.y or (down and room_down or room_up)
      if room > 0 then
        dy = magnitude(math.min(room, shake.y * t))
        dy = down and dy or -dy
      end
    end
    local region
    if in_quadrant and (dx ~= 0 or dy ~= 0) then
      -- Split somewhere in the middle half of the art, then take one of the four parts.
      local split_row = math.random(math.ceil(height / 4), math.floor(height * 3 / 4))
      local split_col = margin + math.random(math.ceil(art_width / 4), math.floor(art_width * 3 / 4))
      local top, left = chance(0.5), chance(0.5)
      region = {
        first_row = top and 1 or split_row + 1,
        last_row = top and split_row or height,
        first_col = left and 1 or split_col + 1,
        last_col = left and split_col or width,
      }
    end
    return dx, dy, region
  end

  -- Structural glitch (tears, smear, dropout, shake, color). It is held for a few
  -- ticks so each shape stays long enough to read instead of strobing.
  local function new_layout(t)
    local layout = { ticks = math.random(cfg.hold.min, cfg.hold.max), tears = {}, dropped = {} }

    -- At least one tear once the burst is strong.
    for _ = 1, math.random(t > 0.3 and 1 or 0, math.ceil(cfg.tear.bands * t)) do
      local dx = magnitude(cfg.tear.shift * t)
      table.insert(layout.tears, {
        row = math.random(height),
        rows = math.random(cfg.tear.rows),
        dx = chance(0.5) and dx or -dx,
      })
    end
    if chance(cfg.smear * t) then
      layout.smear = math.random(2, height)
    end
    for r = 1, height do
      layout.dropped[r] = chance(cfg.dropout * t)
    end
    layout.dx, layout.dy, layout.region = new_shake(t)

    local roll = math.random()
    layout.color = roll < cfg.color[2] * t and 2 or roll < (cfg.color[1] + cfg.color[2]) * t and 1 or 0
    return layout
  end

  -- Dropout, tears and smear, then fresh per-tick texture. Returns new rows.
  local function damage(layout, t)
    -- Rows are shared references (`base`, `blank_row`) until texture() copies them,
    -- so they are only ever replaced, never mutated.
    local grid = {}
    for r = 1, height do
      grid[r] = layout.dropped[r] and blank_row or base[r]
    end
    for _, tear in ipairs(layout.tears) do
      for r = tear.row, math.min(height, tear.row + tear.rows - 1) do
        grid[r] = shifted(grid[r], tear.dx, width)
      end
    end
    if layout.smear then
      grid[layout.smear] = grid[layout.smear - 1]
    end
    return texture(grid, t, cfg)
  end

  -- Moves the whole frame by (dx, dy), dy > 0 being down. With a region, only the cells
  -- inside it show the moved picture, as if that block of the screen slipped.
  local function shake(grid, layout)
    local region = layout.region
    local frame = {}
    for r = 1, height do
      local source = grid[r - layout.dy] or blank_row
      local row = grid[r]
      if not region then
        row = layout.dx == 0 and source or shifted(source, layout.dx, width)
      elseif r >= region.first_row and r <= region.last_row then
        row = vim.list_slice(row)
        for c = region.first_col, region.last_col do
          row[c] = source[c - layout.dx] or BLANK
        end
      end
      frame[r] = table.concat(row)
    end
    return table.concat(frame, "\n")
  end

  local intensity = timeline(cfg.timeline)
  local layout
  return function()
    local t = intensity()
    if t == 0 then
      layout = nil
      return clean, 0, 0
    end
    if not layout or layout.ticks == 0 then
      layout = new_layout(t)
    end
    layout.ticks = layout.ticks - 1
    return shake(damage(layout, t), layout), layout.color, t
  end
end

return M
