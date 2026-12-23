--!nonstrict
-- Julia panel: minimal, large-type desktop chat with an opt-in stats/memory inspector.
-- The service owns networking/streaming; this script is only the quiet surface.

local SNAP_KEY = "julia.snapshot"
local CMD_KEY = "julia.cmd"
local MIN_FONT = 12
local MAX_FONT = 28
local DEFAULT_FONT = 16

local view = {
  open = false,
  snapshot = noctalia.state.get(SNAP_KEY) or {},
  draft = "",
  composer_gen = 1,
  bottom_rev = 0,
  anim = 0,
  frame_acc = 0,
  cmd_seq = 0,
  last_stream_len = -1,
  conv_id = nil,
  font_size = DEFAULT_FONT,
  show_type = false,
  show_info = false,
}

local msg_cache = {}

local function trim(s)
  if type(s) ~= "string" then
    return ""
  end
  return (s:gsub("^%s*(.-)%s*$", "%1"))
end

local function nodes(...)
  local out = {}
  for i = 1, select("#", ...) do
    local value = select(i, ...)
    if value ~= nil then
      table.insert(out, value)
    end
  end
  return out
end

local function snapshot()
  local snap = view.snapshot
  if type(snap) ~= "table" then
    return {}
  end
  return snap
end

local function is_busy(snap)
  local stream = snap and snap.streaming
  return type(stream) == "table" and stream.active == true
end

local function dispatch(cmd)
  view.cmd_seq = math.max((view.cmd_seq or 0) + 1, noctalia.nowMs())
  cmd.seq = view.cmd_seq
  noctalia.state.set(CMD_KEY, cmd)
end

-- ------------------------- tiny UI persistence -------------------------
local function ui_state_path()
  local dir = noctalia.pluginDataDir()
  if type(dir) == "string" and dir ~= "" then
    return dir .. "/ui.json"
  end
  return nil
end

local function load_ui_state()
  local path = ui_state_path()
  if path == nil then
    return
  end
  local raw = noctalia.readFile(path)
  if type(raw) ~= "string" or raw == "" then
    return
  end
  local decoded = noctalia.json.decode(raw)
  if type(decoded) == "table" then
    local size = tonumber(decoded.font_size)
    if size ~= nil then
      view.font_size = math.max(MIN_FONT, math.min(MAX_FONT, math.floor(size + 0.5)))
    end
    if type(decoded.show_info) == "boolean" then
      view.show_info = decoded.show_info
    end
  end
end

local function save_ui_state()
  local path = ui_state_path()
  if path == nil then
    return
  end
  pcall(function()
    noctalia.writeFile(path, noctalia.json.encode({ font_size = view.font_size, show_info = view.show_info == true }))
  end)
end

load_ui_state()

-- ------------------------------ helpers ------------------------------
local function status_info(snap)
  local stream = (type(snap) == "table" and snap.streaming) or {}
  local sup = (type(snap) == "table" and snap.supervisor) or nil
  if stream.status == "thinking" then
    return "thinking", "primary", true
  elseif stream.status == "streaming" then
    return "speaking", "primary", true
  elseif type(snap) == "table" and snap.error then
    return "trouble", "error", false
  elseif type(snap) ~= "table" or snap.connected == false then
    return "reaching…", "on_surface_variant", false
  end
  local state = sup and sup.state or "OFF"
  if state == "FULL" then
    return "here", "primary", false
  elseif state == "LEAN" or state == "CPU" then
    return "low power", "secondary", false
  elseif state == "OFF" then
    return "asleep", "on_surface_variant", false
  end
  return "waking…", "primary", false
end

local function breath()
  return 0.5 + 0.5 * math.sin(view.anim or 0)
end

local function orb(size, active, color)
  local s = size or 32
  local pulse = breath()
  local tint = color or "primary"
  local scale = active and (1 + 0.06 * pulse) or (1 + 0.025 * pulse)
  local opacity = active and (0.88 + 0.12 * pulse) or (0.9 + 0.1 * pulse)
  return ui.column({
    width = s,
    height = s,
    radius = math.floor(s / 2),
    fill = tint .. "/0.16",
    border = tint .. "/0.48",
    borderWidth = 1.5,
    align = "center",
    justify = "center",
    scale = scale,
    opacity = opacity,
    clip = true,
  }, {
    ui.label({
      text = "J",
      fontSize = math.max(11, math.floor(s * 0.44)),
      fontWeight = "bold",
      color = tint,
    }),
  })
end

-- Collapse common markdown decoration so ui.label can honor the font-size
-- slider everywhere without losing line breaks.
local function clean_text(text)
  local out = tostring(text or "")
  out = out:gsub("```[%w_-]*%s*\n?", "")
  out = out:gsub("`([^`]*)`", "%1")
  out = out:gsub("%*%*(.-)%*%*", "%1")
  out = out:gsub("__(.-)__", "%1")
  out = out:gsub("%*(.-)%*", "%1")
  out = out:gsub("^#+%s*", "")
  out = out:gsub("\n#+%s*", "\n")
  return out
end

local function user_message_node(msg)
  local content = clean_text(msg.content)
  return ui.column({ key = "msg-" .. tostring(msg.id or "u"), align = "end", gap = 0 }, {
    ui.column({
      paddingH = 16,
      paddingV = 11,
      radius = 16,
      fill = "primary/0.15",
      border = "primary/0.22",
      borderWidth = 1,
    }, {
      ui.label({
        text = content,
        fontSize = view.font_size,
        color = "on_surface",
        maxWidth = 680,
        maxLines = 18,
      }),
    }),
  })
end

local function assistant_message_node(msg)
  local content = clean_text(msg.content)
  if trim(content) == "" then
    content = "…"
  end
  return ui.column({ key = "msg-" .. tostring(msg.id or "a"), align = "start", gap = 0 }, {
    ui.column({
      paddingH = 16,
      paddingV = 12,
      radius = 16,
      fill = "surface_container/0.38",
      border = "outline_variant/0.22",
      borderWidth = 1,
    }, {
      ui.label({
        text = content,
        fontSize = view.font_size,
        color = "on_surface",
        maxLines = 80,
      }),
    }),
  })
end

local function message_node(msg, index)
  local role = msg.role or "assistant"
  local content = tostring(msg.content or "")
  local cache_key = tostring(msg.id or index) .. ":" .. role
  local sig = tostring(msg.id or index) .. "|" .. role .. "|" .. tostring(#content) .. "|" .. tostring(view.font_size)
  local cached = msg_cache[cache_key]
  if cached ~= nil and cached.sig == sig then
    return cached.node
  end
  local node = role == "user" and user_message_node(msg) or assistant_message_node(msg)
  msg_cache[cache_key] = { sig = sig, node = node }
  return node
end

local function thinking_dots(color)
  local phase = (view.anim or 0) * 2.2
  local dots = {}
  for i = 1, 3 do
    local p = 0.25 + 0.75 * (0.5 + 0.5 * math.sin(phase - i * 0.85))
    table.insert(dots, ui.box({
      width = 7,
      height = 7,
      radius = 4,
      fill = color or "primary",
      opacity = p,
    }))
  end
  return ui.row({ align = "center", gap = 5, height = 22 }, dots)
end

local function streaming_node(snap)
  local stream = snap.streaming or {}
  local text = tostring(stream.text or "")
  local status = stream.status or "idle"
  local body
  if trim(text) ~= "" then
    body = ui.label({
      text = clean_text(text) .. " ▍",
      fontSize = view.font_size,
      color = "on_surface",
      maxLines = 80,
    })
  else
    body = ui.row({ align = "center", gap = 10 }, {
      thinking_dots("primary"),
      ui.label({ text = "thinking", fontSize = math.max(11, view.font_size - 3), color = "on_surface/0.5" }),
    })
  end
  return ui.column({ key = "streaming", align = "start", gap = 0 }, {
    ui.column({
      paddingH = 16,
      paddingV = 12,
      radius = 16,
      fill = "surface_container/0.38",
      border = "primary/0.28",
      borderWidth = 1,
    }, { body }),
  })
end

local function welcome_node(snap)
  local status, color, active = status_info(snap)
  local subtitle = "What's on your mind?"
  if type(snap) == "table" and snap.connected == false then
    subtitle = "I can't reach the local bridge. Start assistant-api.service."
  end
  return ui.column({
    key = "welcome",
    align = "center",
    justify = "center",
    gap = 16,
    paddingV = 120,
    flexGrow = 1,
  }, {
    orb(72, active, color),
    ui.label({
      text = subtitle,
      fontSize = math.max(18, view.font_size + 8),
      fontWeight = "bold",
      color = "on_surface/0.9",
      maxWidth = 620,
      textAlign = "center",
      maxLines = 2,
    }),
    ui.row({ gap = 7, align = "center" }, {
      ui.box({ width = 6, height = 6, radius = 3, fill = color .. "/0.8" }),
      ui.label({ text = status, fontSize = 11, color = "on_surface/0.45" }),
    }),
  })
end

local function history_node(snap)
  local messages = (type(snap) == "table" and snap.messages) or {}
  local streaming_active = type(snap.streaming) == "table" and snap.streaming.active == true
  local children = {}
  if #messages == 0 and not streaming_active then
    table.insert(children, welcome_node(snap))
  else
    for index, msg in ipairs(messages) do
      if type(msg) == "table" then
        table.insert(children, message_node(msg, index))
      end
    end
    if streaming_active then
      table.insert(children, streaming_node(snap))
    end
  end
  return ui.scroll({
    key = "transcript",
    flexGrow = 1,
    gap = 16,
    paddingH = 34,
    paddingV = 26,
    stickToBottom = true,
    scrollToBottomRev = view.bottom_rev or 0,
    fill = "surface",
  }, children)
end

local function header_node(snap)
  local status, color, active = status_info(snap)
  local busy = is_busy(snap)
  return ui.row({
    height = 58,
    paddingH = 22,
    align = "center",
    gap = 10,
    fill = "surface",
  }, {
    orb(34, active, color),
    ui.row({ align = "center", gap = 8, flexGrow = 1 }, {
      ui.label({ text = "Julia", fontSize = 16, fontWeight = "bold", color = "on_surface" }),
      ui.label({ text = status, fontSize = 11, color = "on_surface/0.42" }),
    }),
    ui.button({
      key = "info-toggle",
      glyph = "info",
      variant = view.show_info and "secondary" or "ghost",
      controlSize = "sm",
      tooltip = "Stats & memories (Ctrl+I)",
      selected = view.show_info,
      onClick = "onToggleInfo",
    }),
    ui.button({
      key = "type-toggle",
      text = "Aa",
      variant = view.show_type and "secondary" or "ghost",
      controlSize = "sm",
      tooltip = "Text size",
      selected = view.show_type,
      onClick = "onToggleTypography",
    }),
    ui.button({
      key = "new-chat",
      glyph = "plus",
      variant = "ghost",
      controlSize = "sm",
      enabled = not busy,
      tooltip = "New conversation (Ctrl+N)",
      onClick = "onNewChat",
    }),
    ui.button({
      key = "refresh",
      glyph = "refresh",
      variant = "ghost",
      controlSize = "sm",
      tooltip = "Refresh (Ctrl+R)",
      onClick = "onRefreshClick",
    }),
    ui.button({
      key = "close",
      glyph = "close",
      variant = "ghost",
      controlSize = "sm",
      tooltip = "Close",
      onClick = "onClosePanel",
    }),
  })
end

local function typography_node()
  if not view.show_type then
    return nil
  end
  return ui.row({
    key = "typography-bar",
    align = "center",
    gap = 12,
    paddingH = 24,
    paddingV = 10,
    fill = "surface_container/0.28",
  }, {
    ui.label({ text = "Text size", fontSize = 11, color = "on_surface/0.55" }),
    ui.slider({
      key = "font-size-slider",
      min = MIN_FONT,
      max = MAX_FONT,
      step = 1,
      value = view.font_size,
      controlSize = "sm",
      flexGrow = 1,
      onChange = "onFontSizeChange",
    }),
    ui.label({
      text = tostring(view.font_size) .. " px",
      fontSize = 11,
      color = "on_surface/0.55",
      minWidth = 34,
      textAlign = "end",
    }),
  })
end

local function error_node(snap)
  local err = type(snap) == "table" and snap.error or nil
  if not err then
    return nil
  end
  return ui.row({
    key = "error-banner",
    align = "center",
    gap = 10,
    paddingH = 14,
    paddingV = 9,
    radius = 12,
    fill = "error/0.1",
    border = "error/0.25",
    borderWidth = 1,
  }, {
    ui.glyph({ name = "alert-triangle", size = 14, color = "error" }),
    ui.label({ text = tostring(err), fontSize = 12, color = "error", flexGrow = 1, maxLines = 2 }),
    ui.button({
      key = "retry",
      text = "Retry",
      variant = "ghost",
      controlSize = "sm",
      onClick = "onRetry",
    }),
  })
end

local function composer_node(snap)
  local busy = is_busy(snap)
  local action
  if busy then
    action = ui.button({
      key = "stop",
      glyph = "player-stop",
      variant = "destructive",
      controlSize = "lg",
      tooltip = "Stop",
      onClick = "onStopClick",
    })
  else
    action = ui.button({
      key = "send",
      glyph = "send",
      variant = "primary",
      controlSize = "lg",
      tooltip = "Send (Enter)",
      onClick = "onSendClick",
    })
  end
  return ui.column({
    key = "composer-wrap",
    gap = 8,
    paddingH = 34,
    paddingV = 18,
    fill = "surface",
  }, nodes(
    error_node(snap),
    ui.row({ align = "end", gap = 10 }, {
      ui.input({
        key = "composer-" .. tostring(view.composer_gen or 1),
        value = view.draft or "",
        placeholder = "Message Julia…",
        multiline = true,
        submitOnEnter = true,
        frameVisible = true,
        flexGrow = 1,
        height = math.max(50, view.font_size + 32),
        controlSize = "md",
        fontSize = view.font_size,
        focus = true,
        onChange = "onDraftChange",
        onSubmit = "onComposerSubmit",
      }),
      action,
    })
  ))
end

local function stat_line(label, value, accent)
  return ui.row({ justify = "space_between", align = "center", gap = 8 }, {
    ui.label({ text = label, fontSize = 11, color = "on_surface/0.48" }),
    ui.label({
      text = tostring(value),
      fontSize = 11,
      fontWeight = "bold",
      color = accent or "on_surface/0.85",
      maxLines = 1,
      textAlign = "end",
    }),
  })
end

local function stats_card(snap)
  local sup = type(snap) == "table" and snap.supervisor or nil
  local own = sup and tonumber(sup.gpu_own) or nil
  local ext = sup and tonumber(sup.gpu_external) or nil
  local free = sup and tonumber(sup.gpu_free) or nil
  local util = sup and tonumber(sup.gpu_util) or nil
  local ctx = sup and tonumber(sup.context) or nil
  local messages = (type(snap) == "table" and snap.messages) or {}
  local vram = 0
  if own then
    vram = math.max(0, math.min(1, own / 2048))
  end
  return ui.column({
    key = "stats-card",
    gap = 10,
    padding = 14,
    radius = 14,
    fill = "surface_container/0.4",
    border = "outline_variant/0.22",
    borderWidth = 1,
  }, nodes(
    ui.row({ align = "center", gap = 7 }, {
      ui.glyph({ name = "activity", size = 14, color = "primary" }),
      ui.label({ text = "Stats", fontSize = 12, fontWeight = "bold", color = "on_surface/0.85" }),
    }),
    stat_line("State", sup and sup.state or "-", (sup and sup.state == "FULL") and "primary" or "on_surface/0.85"),
    stat_line("Context", ctx and string.format("%dK", math.floor(ctx / 1024)) or "-"),
    stat_line("VRAM own", own and (tostring(own) .. " MiB") or "-", "primary"),
    stat_line("VRAM other", ext and (tostring(ext) .. " MiB") or "-"),
    stat_line("VRAM free", free and (tostring(free) .. " MiB") or "-"),
    stat_line("GPU util", util and (tostring(util) .. "%") or "-"),
    ui.progress({
      progress = vram,
      fill = "primary",
      track = "outline_variant/0.2",
      radius = 4,
      height = 4,
    }),
    ui.separator({ thickness = 1, color = "outline_variant/0.2" }),
    stat_line("Memories", tostring((snap and snap.memory_count) or 0), "secondary"),
    stat_line("Messages", tostring(#messages)),
    stat_line("Threads", tostring((snap and snap.conversation_count) or 0)),
    stat_line("Model", tostring((snap and snap.persona and snap.persona.name) or "Julia"))
  ))
end

local function memories_card(snap)
  local memories = (type(snap) == "table" and snap.memories) or {}
  local children = {
    ui.row({ align = "center", gap = 7 }, {
      ui.glyph({ name = "brain", size = 14, color = "secondary" }),
      ui.label({ text = "Memory", fontSize = 12, fontWeight = "bold", color = "on_surface/0.85", flexGrow = 1 }),
      ui.label({ text = tostring((snap and snap.memory_count) or 0), fontSize = 10, color = "on_surface/0.4" }),
    }),
  }
  if #memories == 0 then
    table.insert(children, ui.label({
      text = "Nothing stored yet.",
      fontSize = 11,
      color = "on_surface/0.42",
    }))
  else
    for index, mem in ipairs(memories) do
      if type(mem) == "table" then
        local text = tostring(mem.text or "")
        local kind = tostring(mem.kind or "fact")
        table.insert(children, ui.column({
          key = "memory-" .. tostring(mem.id or index),
          gap = 5,
          paddingH = 10,
          paddingV = 8,
          radius = 11,
          fill = "surface_container/0.45",
          border = "outline_variant/0.2",
          borderWidth = 1,
        }, {
          ui.row({ align = "center", gap = 5 }, {
            ui.box({
              width = 5,
              height = 5,
              radius = 3,
              fill = mem.pinned and "primary" or "secondary/0.7",
            }),
            ui.label({
              text = string.upper(kind),
              fontSize = 8,
              fontWeight = "bold",
              color = "on_surface/0.4",
              flexGrow = 1,
            }),
            ui.button({
              key = "forget-" .. tostring(mem.id or index),
              glyph = "trash",
              variant = "ghost",
              controlSize = "sm",
              tooltip = "Forget this memory",
              onClick = function()
                dispatch({ action = "forget_memory", id = mem.id })
              end,
            }),
          }),
          ui.label({
            text = text,
            fontSize = 11,
            color = "on_surface/0.78",
            maxLines = 4,
          }),
        }))
      end
    end
  end
  return ui.column({
    key = "memories-card",
    gap = 9,
    padding = 14,
    radius = 14,
    fill = "surface_container/0.35",
    border = "outline_variant/0.22",
    borderWidth = 1,
  }, children)
end

local function info_drawer(snap)
  return ui.scroll({
    key = "inspector",
    width = 330,
    padding = 14,
    gap = 12,
    fill = "surface_container/0.14",
  }, {
    stats_card(snap),
    memories_card(snap),
  })
end

local function apply_snapshot(snap)
  local prev = view.snapshot
  local new_stream = (type(snap) == "table" and snap.streaming) or {}
  local prev_stream = (type(prev) == "table" and prev.streaming) or {}
  local new_messages = (type(snap) == "table" and snap.messages) or {}
  local prev_count = type(prev) == "table" and #((prev.messages) or {}) or 0
  local stream_len = #tostring(new_stream.text or "")
  local prev_stream_len = #tostring(prev_stream.text or "")
  local conv = type(snap) == "table" and snap.conversation or nil
  local conv_id = conv and conv.id or nil
  if conv_id ~= view.conv_id then
    view.conv_id = conv_id
    msg_cache = {}
  end
  if new_stream.active or #new_messages ~= prev_count or stream_len ~= prev_stream_len then
    view.bottom_rev = (view.bottom_rev or 0) + 1
  end
  view.snapshot = snap
  local busy = is_busy(snap)
  if view.open then
    panel.setNeedsFrameTick(busy)
    render()
  end
end

function render()
  if not view.open then
    return
  end
  local snap = snapshot()
  local chat_column = ui.column({ flexGrow = 1, gap = 0, clip = true }, nodes(
    history_node(snap),
    ui.separator({ thickness = 1, color = "outline_variant/0.16" }),
    composer_node(snap)
  ))
  local body = ui.row({ flexGrow = 1, align = "stretch", gap = 0, clip = true }, nodes(
    chat_column,
    view.show_info and ui.separator({ orientation = "vertical", thickness = 1, color = "outline_variant/0.2" }) or nil,
    view.show_info and info_drawer(snap) or nil
  ))
  local root = ui.column({ flexGrow = 1, gap = 0, fill = "surface", clip = true }, nodes(
    header_node(snap),
    typography_node(),
    ui.separator({ thickness = 1, color = "outline_variant/0.2" }),
    body
  ))
  panel.render(root)
end

function onDraftChange(value)
  view.draft = type(value) == "string" and value or ""
end

function onComposerSubmit(value)
  local body = type(value) == "string" and value or view.draft
  local text = trim(body)
  if text == "" or is_busy(snapshot()) then
    return
  end
  view.draft = ""
  view.composer_gen = (view.composer_gen or 1) + 1
  view.bottom_rev = (view.bottom_rev or 0) + 1
  dispatch({ action = "send", text = text })
  render()
end

function onSendClick()
  onComposerSubmit(view.draft or "")
end

function onStopClick()
  dispatch({ action = "stop" })
end

function onNewChat()
  view.draft = ""
  view.composer_gen = (view.composer_gen or 1) + 1
  view.bottom_rev = (view.bottom_rev or 0) + 1
  dispatch({ action = "new" })
  render()
end

function onRefreshClick()
  dispatch({ action = "refresh" })
end

function onRetry()
  dispatch({ action = "retry" })
end

function onClosePanel()
  panel.close()
end

function onToggleInfo()
  view.show_info = not view.show_info
  save_ui_state()
  render()
end

function onToggleTypography()
  view.show_type = not view.show_type
  render()
end

function onFontSizeChange(value)
  local size = tonumber(value)
  if size == nil then
    return
  end
  size = math.max(MIN_FONT, math.min(MAX_FONT, math.floor(size + 0.5)))
  if size == view.font_size then
    return
  end
  view.font_size = size
  save_ui_state()
  render()
end

function onOpen(_context)
  view.open = true
  view.snapshot = noctalia.state.get(SNAP_KEY) or view.snapshot or {}
  view.bottom_rev = (view.bottom_rev or 0) + 1
  panel.setWantsSecondTicks(true)
  panel.setNeedsFrameTick(is_busy(view.snapshot))
  dispatch({ action = "refresh" })
  render()
end

function onClose()
  view.open = false
  panel.setNeedsFrameTick(false)
end

function update()
  if view.open then
    view.anim = (view.anim or 0) + 0.35
    render()
  end
end

function onFrameTick(deltaMs)
  if not view.open or not is_busy(snapshot()) then
    return
  end
  view.frame_acc = (view.frame_acc or 0) + (tonumber(deltaMs) or 16)
  if view.frame_acc >= 80 then
    view.frame_acc = 0
    view.anim = (view.anim or 0) + 0.28
    render()
  end
end

function onKey(chord, pressed, _repeated)
  if not pressed then
    return
  end
  if chord == "ctrl+n" then
    onNewChat()
  elseif chord == "ctrl+r" then
    onRefreshClick()
  elseif chord == "ctrl+i" then
    onToggleInfo()
  end
end

noctalia.state.watch(SNAP_KEY, function(snap)
  if type(snap) == "table" then
    apply_snapshot(snap)
  end
end)
