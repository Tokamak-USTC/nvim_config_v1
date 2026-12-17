-- Text glitch: characters of a buffer are briefly covered by odd glyphs, alone or as a run
-- of neighbours, or pushed right by glyphs inserted in front of them, then restored. The
-- buffer itself never changes: everything is drawn with overlay extmarks.
--
--   local glitch = require("global.ui.text_glitch").new(rules)
--   glitch.apply(buf, t) -- after every render; t = burst intensity, 0 calm .. 1 peak
--   glitch.reset()       -- when the buffer goes away
--
-- The rules say which text may glitch and how; DEFAULTS tune how the glitch looks.
local M = {}

local braille = require("global.ui.braille")

-- The text that may glitch is every character inside a highlight extmark of namespace `ns`
-- whose group is in `groups`. Those ranges must be single-line and must not overlap.
---@class text_glitch.Rules
---@field ns integer
---@field groups table<string, boolean>
---@field pinned? table<string, boolean> groups whose characters may be covered but never moved
---@field push_from? string Lua pattern: characters an insertion may start on; nil = no insertions
---@field effect? table overrides for DEFAULTS (vim.tbl_deep_extend: maps merge, lists are replaced)

local DEFAULTS = {
  calm = 0.001, -- per-character chance per tick to start glitching at t = 0
  burst = 0.04, -- extra chance at t = 1
  hold = { min = 1, max = 3 }, -- ticks a glitch stays on screen
  reroll = 0.3, -- per-tick chance a glitch glyph swaps to another, so it shimmers
  -- A cover spreads right over its neighbours (spaces too) with this chance. It stays
  -- inside the ranges, crossing from one range to the next only where they touch.
  run = { chance = 0.35, min = 2, max = 6 },
  -- Chance a glitch on a push_from character inserts min..max glyphs in front of it
  -- instead of covering it (see start_insert).
  insert = { chance = 0.3, min = 1, max = 3 },
  -- Glyph pools; one glitch draws all its glyphs from one pool. Glyphs that are not one
  -- cell wide under the current 'ambiwidth' are dropped.
  pools = {
    { weight = 3, braille = { min = 2, max = 4 } }, -- braille with 2-4 dots, close to a letter
    { weight = 2, chars = "░▒▓█▀▄▌▐■□▪▫▖▗▘▝▚▞" },
    { weight = 2, chars = "─│┼┤├┬┴╳╱╲╭╮╯╰═║╬" },
    { weight = 2, chars = "#$%&@*+=~^?!<>/\\|_" },
    { weight = 1, chars = "ΔΞΣΨΩλπжлђѫƒʭȸɮ¤§¶†‡※∆∇≡≠∴∷⌁⌂⌐" },
  },
}

-- What is drawn over a character: a glitch glyph that rerolls from `pool`, or (pushed
-- text) a neighbouring character in its own `group`. `spill` is drawn right after it,
-- past the end of the line.
---@class text_glitch.Cover
---@field glyph string
---@field pool? string[]
---@field group? string
---@field ticks integer ticks left on screen
---@field spill? text_glitch.Cover[]

-- Each pool spec as a list of glyphs, with its weight.
local function build_pools(specs)
  local pools = {}
  for _, spec in ipairs(specs) do
    local glyphs = {}
    if spec.braille then
      for bits = 1, 255 do
        local n = braille.popcount(bits)
        if n >= spec.braille.min and n <= spec.braille.max then
          table.insert(glyphs, braille.char(bits))
        end
      end
    else
      for ch in braille.chars(spec.chars) do
        if vim.api.nvim_strwidth(ch) == 1 then
          table.insert(glyphs, ch)
        end
      end
    end
    if #glyphs > 0 then
      table.insert(pools, { weight = spec.weight, glyphs = glyphs })
    end
  end
  return pools
end

local function pick(glyphs)
  return glyphs[math.random(#glyphs)]
end

-- One cell wide, so a one-cell glyph covers it exactly.
local function coverable(ch)
  return #ch == 1 or vim.api.nvim_strwidth(ch) == 1
end

-- The characters the rules let glitch, as one list of cells per buffer row, rows and cells
-- in buffer order (extmarks come back sorted by position). A row list is `open` when only
-- blanks follow its last cell, so pushed text may spill there.
---@param rules text_glitch.Rules
local function target_cells(buf, rules)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local pinned = rules.pinned or {}
  local rows, cells, last_row = {}, {}, nil
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, rules.ns, 0, -1, { details = true })) do
    local row, col, details = mark[2], mark[3], mark[4]
    local group = details.hl_group
    if rules.groups[group] and details.end_row == row and details.end_col then
      if row ~= last_row then
        cells, last_row = {}, row
        table.insert(rows, cells)
      end
      for ch in braille.chars(lines[row + 1]:sub(col + 1, details.end_col)) do
        table.insert(cells, {
          key = row .. ":" .. col,
          ch = ch,
          row = row,
          col = col,
          end_col = col + #ch,
          group = group,
          visible = ch:match("^%s$") == nil,
          pushable = rules.push_from ~= nil and ch:match(rules.push_from) ~= nil,
          pinned = pinned[group] == true,
          ok = coverable(ch),
        })
        col = col + #ch
      end
    end
  end
  for _, row_cells in ipairs(rows) do
    local last = row_cells[#row_cells]
    row_cells.open = lines[last.row + 1]:sub(last.end_col + 1):match("^%s*$") ~= nil
  end
  return rows
end

---@param rules text_glitch.Rules
function M.new(rules)
  local effect = vim.tbl_deep_extend("force", DEFAULTS, rules.effect or {})
  local pools = build_pools(effect.pools)
  local total_weight = 0
  for _, pool in ipairs(pools) do
    total_weight = total_weight + pool.weight
  end
  local ns = vim.api.nvim_create_namespace("") -- anonymous, so instances never clash

  -- Characters currently covered, keyed "row:col" (0-based row, byte col).
  local covered = {} ---@type table<string, text_glitch.Cover>

  local function pick_pool()
    local roll = math.random() * total_weight
    for _, pool in ipairs(pools) do
      roll = roll - pool.weight
      if roll <= 0 then
        return pool.glyphs
      end
    end
    return pools[#pools].glyphs
  end

  local function hold()
    return math.random(effect.hold.min, effect.hold.max)
  end

  -- Whether a glitch starting at cells[i] may also take cells[j]: coverable, not taken
  -- yet, and touching cells[j - 1] (no gap between two ranges).
  local function takeable(cells, i, j)
    local cell = cells[j]
    return cell.ok and not covered[cell.key] and (j == i or cell.col == cells[j - 1].end_col)
  end

  -- Covers cells[i] and, sometimes, the next few coverable cells, all for the same ticks.
  local function start_run(cells, i)
    local run = effect.run
    local len = math.random() < run.chance and math.random(run.min, run.max) or 1
    local pool, ticks = pick_pool(), hold()
    for j = i, math.min(#cells, i + len - 1) do
      if not takeable(cells, i, j) then
        break
      end
      covered[cells[j].key] = { glyph = pick(pool), pool = pool, ticks = ticks }
    end
  end

  -- Pushes n glyphs in front of cells[i], moving the text from there n cells right. The
  -- shift ends in the first run of more than n spaces, which loses n of them, so what
  -- comes after stays in place. With no such run it spills past the end of an open row.
  -- A shift that would move a pinned character is dropped. Returns false, taking
  -- nothing, when there is no room.
  local function start_insert(cells, i)
    local n = math.random(effect.insert.min, effect.insert.max)
    local last, text_end -- last cell taken, last cell whose character is shown moved
    local spaces = 0
    for j = i, #cells do
      if not takeable(cells, i, j) or cells[j].pinned then
        return false
      end
      spaces = cells[j].visible and 0 or spaces + 1
      if spaces > n then
        last, text_end = j - 1, j - 1 - n
        break
      end
    end
    if not last then
      if not cells.open then
        return false
      end
      last, text_end = #cells, #cells
    end

    -- What the cells from i on show: n glyphs, then the text that was there.
    local pool, ticks = pick_pool(), hold()
    local shown = {} ---@type text_glitch.Cover[]
    for _ = 1, n do
      table.insert(shown, { glyph = pick(pool), pool = pool, ticks = ticks })
    end
    for m = i, text_end do
      table.insert(shown, { glyph = cells[m].ch, group = cells[m].group, ticks = ticks })
    end
    for m = i, last do
      covered[cells[m].key] = shown[m - i + 1]
    end
    local spill = vim.list_slice(shown, last - i + 2)
    if #spill > 0 then
      covered[cells[last].key].spill = spill
    end
    return true
  end

  -- Draws a cover (and its spill) over the cell, rerolling glitch glyphs.
  local function draw(buf, cell, cover)
    local chunks = {}
    for _, part in ipairs(vim.list_extend({ cover }, cover.spill or {})) do
      if part.pool and math.random() < effect.reroll then
        part.glyph = pick(part.pool)
      end
      table.insert(chunks, { part.glyph, part.group or cell.group })
    end
    vim.api.nvim_buf_set_extmark(buf, ns, cell.row, cell.col, { virt_text = chunks, virt_text_pos = "overlay" })
  end

  -- The cells of the last scanned buffer state. Only a change of the buffer text (a render)
  -- can change them, so a frame without a render reuses them instead of rescanning.
  local cache ---@type { buf: integer, tick: integer, rows: table[] }?
  local drawn = false -- whether overlay extmarks are on screen from the last apply

  local glitch = {}

  -- Starts new glitches, draws every live one and ages them. Must run after each render,
  -- since a render rewrites the buffer and moves the text around.
  ---@param buf integer
  ---@param t number burst intensity, 0 = calm, 1 = peak
  function glitch.apply(buf, t)
    if drawn then
      vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
      drawn = false
    end
    local tick = vim.api.nvim_buf_get_changedtick(buf)
    if not (cache and cache.buf == buf and cache.tick == tick) then
      cache = { buf = buf, tick = tick, rows = target_cells(buf, rules) }
    end
    local p = effect.calm + effect.burst * t
    local still = {}
    for _, cells in ipairs(cache.rows) do
      for i, cell in ipairs(cells) do
        -- Glitches only start on visible characters, but may spread over the spaces after them.
        if cell.ok and cell.visible and not covered[cell.key] and math.random() < p then
          local pushed = cell.pushable and math.random() < effect.insert.chance and start_insert(cells, i)
          if not pushed then
            start_run(cells, i)
          end
        end
        local cover = cell.ok and covered[cell.key]
        if cover then
          draw(buf, cell, cover)
          drawn = true
          cover.ticks = cover.ticks - 1
          if cover.ticks > 0 then
            still[cell.key] = cover
          end
        end
      end
    end
    covered = still
  end

  -- Forgets every live glitch, so a reopened buffer starts clean.
  function glitch.reset()
    covered = {}
    cache = nil
    drawn = false
  end

  return glitch
end

return M
