---@module "snacks"

-- Snacks dashboard: the Tokamak logo as an animated header, plus glitching text.
-- Everything specific to this dashboard lives here (the art, its colors, which text may
-- glitch, the timer); logo_glitch and text_glitch only glitch what they are given.
-- `config` goes into snacks opts.dashboard; `setup` registers the timer autocmds.
local M = {}

local ART = require("global.ui.ascii_arts").Tokamak
local FRAME_MS = 30
-- Logo color for each color index the logo ticker returns; unknown indexes use the last one.
local LOGO_COLORS = { [0] = "#30D7FF", "#FFC060", "#3000FF" }

-- Text that may glitch. Snacks highlights everything it renders in this namespace (creating
-- it by name returns the same id), so the groups pick parts of the dashboard. The logo's
-- group is left out. Button keys and the footer may flicker but never move.
---@type text_glitch.Rules
local TEXT_RULES = {
  ns = vim.api.nvim_create_namespace("snacks_dashboard"),
  groups = {
    SnacksDashboardIcon = true,
    SnacksDashboardDesc = true,
    SnacksDashboardKey = true,
    SnacksDashboardFooter = true,
    SnacksDashboardSpecial = true,
  },
  pinned = {
    SnacksDashboardKey = true,
    SnacksDashboardFooter = true,
    SnacksDashboardSpecial = true,
  },
  push_from = "^[!-~]$", -- insertions start on visible ASCII characters
}

local function text_width(text)
  local width = 0
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    width = math.max(width, vim.api.nvim_strwidth(line))
  end
  return width
end

local logo = { text = ART.original }
logo.width = text_width(logo.text)

-- Created on first open, then kept so the logo resumes where it left off.
local logo_glitch, text_glitch
local timer_id
-- Frame and color of the last drawn tick, to skip redrawing a calm logo that did not change.
local last_frame, last_color

local function header()
  return {
    text = {
      { logo.text, hl = "SnacksDashboardLogo", width = logo.width },
    },
    align = "center",
    padding = 3,
  }
end

-- One frame: next logo frame and color, a dashboard re-render, then the text glitch.
local function tick()
  local buf = vim.api.nvim_get_current_buf()
  if vim.bo[buf].filetype ~= "snacks_dashboard" then
    return
  end
  local frame, color, t = logo_glitch()
  -- A calm logo identical to what is on screen needs no highlight update or re-render. The
  -- text glitch still runs: it also fires while calm, and its overlays live on this buffer.
  local unchanged = t == 0 and frame == last_frame and color == last_color
  if not unchanged then
    last_frame, last_color = frame, color
    vim.api.nvim_set_hl(0, "SnacksDashboardLogo", { fg = LOGO_COLORS[color] or LOGO_COLORS[#LOGO_COLORS] })
    logo.text, logo.width = frame, text_width(frame)
    -- Snacks re-renders synchronously here, so the text glitch draws on the fresh buffer.
    vim.api.nvim_exec_autocmds("User", { pattern = "SnacksDashboardUpdate", modeline = false })
  end
  text_glitch.apply(buf, t)
end

local function stop()
  last_frame, last_color = nil, nil
  if timer_id ~= nil then
    vim.fn.timer_stop(timer_id)
    timer_id = nil
  end
  if text_glitch then
    text_glitch.reset()
  end
end

local function start()
  logo_glitch = logo_glitch or require("global.ui.logo_glitch").procedural(ART.original)
  text_glitch = text_glitch or require("global.ui.text_glitch").new(TEXT_RULES)
  stop()
  timer_id = vim.fn.timer_start(FRAME_MS, tick, { ["repeat"] = -1 })
end

-- stylua: ignore
local keys = {
  { icon = " ", key = "f", desc = "Find Things", action = function() Snacks.picker() end },
  { icon = " ", key = "r", desc = "Recent Files", action = function() Snacks.picker.recent() end },
  { icon = " ", key = "c", desc = "Config", action = function() Snacks.picker.files({ cwd = vim.fn.stdpath("config") }) end, },
  { icon = " ", key = "l", desc = "Lazy", action = ":Lazy" },
  { icon = " ", key = "q", desc = "Quit", action = ":qa" },
}

---@type snacks.dashboard.Config
M.config = {
  enabled = true,
  width = 60,
  preset = {
    keys = keys,
  },
  sections = {
    header,
    { section = "keys", gap = 1, padding = 4 },
    { section = "startup", icon = "  " },
  },
}

-- Run the animation only while the dashboard is open.
function M.setup()
  vim.api.nvim_create_autocmd("User", { pattern = "SnacksDashboardOpened", callback = start })
  vim.api.nvim_create_autocmd("User", { pattern = "SnacksDashboardClosed", callback = stop })
end

return M
