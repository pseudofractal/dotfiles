--!nonstrict
-- Bar orb: Julia's small living presence in the bar.
-- Left click opens the Julia chat panel.

local SNAP_KEY = "julia.snapshot"
local anim = 0

local function snapshot()
  local snap = noctalia.state.get(SNAP_KEY)
  if type(snap) ~= "table" then
    return {}
  end
  return snap
end

local function status_info(snap)
  local stream = snap.streaming or {}
  local sup = snap.supervisor or nil
  if stream.status == "thinking" then
    return "thinking", "primary", true
  elseif stream.status == "streaming" then
    return "speaking", "primary", true
  elseif snap.error then
    return "needs attention", "error", false
  elseif snap.connected == false then
    return "reaching out…", "on_surface_variant", false
  end
  local state = sup and sup.state or "OFF"
  if state == "FULL" then
    return "here", "primary", false
  elseif state == "LEAN" then
    return "low power", "secondary", false
  elseif state == "CPU" then
    return "slow mode", "secondary", false
  end
  return "asleep", "on_surface_variant", false
end

local function render()
  local snap = snapshot()
  local status, color, active = status_info(snap)
  local pulse = 0.5 + 0.5 * math.sin(anim)
  local opacity = active and (0.55 + 0.45 * pulse) or 0.9
  barWidget.render(ui.row({ gap = 7, align = "center", paddingH = 6, paddingV = 2 }, {
    ui.box({
      key = "julia-dot",
      width = 8,
      height = 8,
      radius = 4,
      fill = color,
      opacity = opacity,
      scale = active and (1 + 0.18 * pulse) or 1,
    }),
    ui.label({
      key = "julia-label",
      text = "Julia",
      fontSize = 12,
      fontWeight = "bold",
      color = active and "primary" or "on_surface",
      maxLines = 1,
    }),
  }))
  local sup = snap.supervisor or {}
  local gpu = sup.gpu_own and (tostring(sup.gpu_own) .. " MiB") or "-"
  barWidget.setTooltip("Julia — " .. status .. "\nGPU " .. gpu)
end

noctalia.setUpdateInterval(650)

function update()
  anim = anim + 0.52
  render()
end

function onClick()
  noctalia.togglePanel("pseudofractal/julia:chat")
end

noctalia.state.watch(SNAP_KEY, function()
  render()
end)

render()
