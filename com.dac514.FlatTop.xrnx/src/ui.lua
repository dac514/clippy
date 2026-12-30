--[[
  ViewBuilder UI for the main dialog (placeholder while the modules are tested).
]]

local M = {}

---@param app table The application module (`src/app.lua`).
---@return renoise.ViewBuilder vb, renoise.Views.View root
function M.build(app)
  local vb = renoise.ViewBuilder()
  local root = vb:column {
    id = "root",
    margin = renoise.ViewBuilder.DEFAULT_DIALOG_MARGIN,
    vb:text { id = "speech", text = app.session.state.speech },
  }
  return vb, root
end

return M
