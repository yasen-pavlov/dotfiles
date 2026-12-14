--!nonstrict
-- The buttons of a question in a row or in the sheet (board 5) that ui.button can't draw
-- (it takes no colours): Cancel is neutral and holds the focus (outline with the secondary
-- colour's focus border, ↵ presses it); Interrupt is an orange outline. Orange fills stay
-- reserved for "needs you"; Stop and Close use ui.button's destructive variant.

local theme = require("./theme.luau")

local M = {}

local function pill(text, height, border, borderWidth, ink, onClick)
  return ui.row({
    height = height,
    paddingH = theme.px(12),
    align = "center",
    justify = "center",
    radius = theme.px(6),
    border = border,
    borderWidth = theme.px(borderWidth),
    onClick = onClick,
  }, {
    ui.label({ text = text, fontSize = theme.fontSize(12), fontWeight = "semibold", color = ink }),
  })
end

function M.cancel(text, height, onClick)
  local c = theme.colors()
  return pill(text, height, c.working, 1.5, c.strong, onClick)
end

function M.accent(text, height, onClick)
  local c = theme.colors()
  return pill(text, height, c.waitingFg, 1, c.waitingFg, onClick)
end

return M
