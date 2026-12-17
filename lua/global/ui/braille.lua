-- Braille and UTF-8 cell helpers shared by the dashboard animations.
-- A braille character is U+2800 + bits, the 8 bits being its dots. In UTF-8 that is
-- E2 (A0 + bits / 64) (80 + bits % 64).
local M = {}

local bit = require("bit")

M.BLANK = " "

-- Iterator over the UTF-8 characters of `s`.
function M.chars(s)
  return s:gmatch("[%z\1-\127\194-\244][\128-\191]*")
end

-- Dot bits of a braille character, or nil for any other character.
function M.dots(ch)
  local b1, b2, b3 = ch:byte(1, 3)
  if #ch == 3 and b1 == 0xE2 and b2 >= 0xA0 and b2 <= 0xA3 then
    return (b2 - 0xA0) * 64 + (b3 - 0x80)
  end
end

-- Braille character with the given dot bits.
function M.char(bits)
  return string.char(0xE2, 0xA0 + math.floor(bits / 64), 0x80 + bits % 64)
end

-- A space, or a braille character with no dots.
function M.is_blank(ch)
  return ch == M.BLANK or M.dots(ch) == 0
end

function M.popcount(bits)
  local n = 0
  while bits > 0 do
    n = n + bit.band(bits, 1)
    bits = bit.rshift(bits, 1)
  end
  return n
end

-- Multi-line text <-> list of rows, each row a list of cells (one character per cell).
function M.split(text)
  return vim.tbl_map(function(line)
    local cells = {}
    for ch in M.chars(line) do
      cells[#cells + 1] = ch
    end
    return cells
  end, vim.split(text, "\n", { plain = true }))
end

function M.join(rows)
  return table.concat(vim.tbl_map(table.concat, rows), "\n")
end

return M
