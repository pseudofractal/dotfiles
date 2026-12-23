--!nonstrict
-- Julia mind: background owner of the conversation stream and persistent state.
-- It talks only to assistant-api (127.0.0.1:8081), so the panel and the bar orb
-- share the same living conversation.

local SNAP_KEY = "julia.snapshot"
local CMD_KEY = "julia.cmd"
local DEFAULT_ENDPOINT = "http://127.0.0.1:8081"
local REFRESH_MS = 15000
local STREAM_IDLE_TIMEOUT_MS = 180000
local PUBLISH_INTERVAL_MS = 65

local messages = {}
local streaming = { active = false, text = "", status = "idle" }
local meta = {
  persona = { name = "Julia", editable = true },
  supervisor = nil,
  conversation = { id = nil, messages = {}, summary = "", message_count = 0 },
  memories = {},
  memory_count = 0,
  conversation_count = 0,
  connected = false,
  error = nil,
  last_text = nil,
}
local stream_handle = nil
local stream_stopped = false
local stream_last_data = 0
local raw_lines = {}
local refreshing = false
local last_publish_ms = 0
local last_cmd_seq = 0

local function trim(s)
  if type(s) ~= "string" then
    return ""
  end
  return (s:gsub("^%s*(.-)%s*$", "%1"))
end

local function endpoint()
  local value = noctalia.getConfig("endpoint")
  if type(value) ~= "string" or trim(value) == "" then
    value = DEFAULT_ENDPOINT
  end
  return trim(value):gsub("/+$", "")
end

local function snapshot()
  return {
    persona = meta.persona,
    supervisor = meta.supervisor,
    conversation = meta.conversation,
    messages = messages,
    streaming = {
      active = streaming.active == true,
      text = streaming.text or "",
      status = streaming.status or "idle",
    },
    memories = meta.memories,
    memory_count = meta.memory_count or 0,
    conversation_count = meta.conversation_count or 0,
    connected = meta.connected == true,
    error = meta.error,
    last_text = meta.last_text,
    updated_at = os.time(),
  }
end

local function publish(force)
  local now = noctalia.nowMs()
  if not force and (now - last_publish_ms) < PUBLISH_INTERVAL_MS then
    return
  end
  last_publish_ms = now
  noctalia.state.set(SNAP_KEY, snapshot())
end

local function extract_error(body, status)
  if type(body) == "string" and body ~= "" then
    local decoded = noctalia.json.decode(body)
    if type(decoded) == "table" then
      local err = decoded.error
      if type(err) == "table" and type(err.message) == "string" then
        return err.message
      elseif type(err) == "string" then
        return err
      end
    end
  end
  if status ~= nil then
    return "Julia's bridge returned HTTP " .. tostring(status) .. "."
  end
  return "Julia's bridge is not reachable. Is assistant-api.service running?"
end

local function fetch_state(on_done)
  if refreshing then
    if on_done then
      on_done(meta.connected)
    end
    return
  end
  refreshing = true
  local accepted = noctalia.http({
    url = endpoint() .. "/ui/state",
    method = "GET",
    headers = { "Accept: application/json" },
  }, function(resp)
    refreshing = false
    if resp and resp.ok and resp.status == 200 then
      local data = noctalia.json.decode(resp.body or "")
      if type(data) == "table" and data.ok then
        meta.connected = true
        meta.persona = data.persona or meta.persona
        meta.supervisor = data.supervisor
        meta.memories = data.memories or {}
        meta.memory_count = data.memory_count or 0
        meta.conversation_count = data.conversation_count or 0
        meta.conversation = data.conversation or meta.conversation
        if not streaming.active then
          messages = (data.conversation and data.conversation.messages) or {}
          if meta.error ~= nil and streaming.status == "idle" then
            meta.error = nil
          end
        end
      else
        meta.connected = false
      end
    else
      meta.connected = false
    end
    publish(true)
    if on_done then
      on_done(meta.connected)
    end
  end)
  if not accepted then
    refreshing = false
    meta.connected = false
    publish(true)
    if on_done then
      on_done(false)
    end
  end
end

local function finalize_stream(error_message)
  if not streaming.active and stream_handle == nil then
    return
  end
  stream_handle = nil
  streaming.active = false
  streaming.status = "idle"
  local partial = streaming.text or ""
  streaming.text = ""
  if error_message ~= nil then
    meta.error = error_message
  else
    meta.error = nil
    if trim(partial) ~= "" then
      table.insert(messages, {
        id = "local-assistant-" .. tostring(noctalia.nowMs()),
        role = "assistant",
        content = partial,
        created_at = os.time(),
      })
    end
  end
  publish(true)
  if error_message == nil then
    fetch_state()
  end
end

local function send(text)
  text = trim(text)
  if text == "" or streaming.active then
    return
  end
  meta.last_text = text
  meta.error = nil
  table.insert(messages, {
    id = "pending-user-" .. tostring(noctalia.nowMs()),
    role = "user",
    content = text,
    created_at = os.time(),
  })
  streaming.active = true
  streaming.text = ""
  streaming.status = "thinking"
  stream_stopped = false
  stream_last_data = noctalia.nowMs()
  raw_lines = {}
  publish(true)

  local payload = {
    model = "julia",
    stream = true,
    messages = { { role = "user", content = text } },
  }
  local body = noctalia.json.encode(payload) or "{}"
  local handle = noctalia.httpStream({
    url = endpoint() .. "/v1/chat/completions",
    method = "POST",
    body = body,
    headers = {
      "Content-Type: application/json",
      "Accept: text/event-stream",
    },
  }, function(line)
    line = tostring(line or ""):gsub("\r$", "")
    if line == "" then
      return
    end
    stream_last_data = noctalia.nowMs()
    if line:sub(1, 5) ~= "data:" then
      table.insert(raw_lines, line)
      if #raw_lines > 20 then
        table.remove(raw_lines, 1)
      end
      return
    end
    local data_str = trim(line:sub(6))
    if data_str == "[DONE]" then
      return
    end
    local decoded = noctalia.json.decode(data_str)
    if type(decoded) ~= "table" then
      return
    end
    if decoded.error then
      local err = decoded.error
      if type(err) == "table" then
        meta.error = tostring(err.message or err)
      else
        meta.error = tostring(err)
      end
      return
    end
    local choices = decoded.choices
    if type(choices) == "table" and type(choices[1]) == "table" then
      local delta = choices[1].delta
      if type(delta) == "table" and type(delta.content) == "string" and delta.content ~= "" then
        if not streaming.active or stream_stopped then
          return
        end
        streaming.text = (streaming.text or "") .. delta.content
        streaming.status = "streaming"
        publish(false)
      end
    end
  end, function(result)
    stream_handle = nil
    if stream_stopped then
      return
    end
    local ok = result ~= nil and result.ok == true and result.status == 200
    if ok and trim(streaming.text or "") ~= "" then
      finalize_stream(nil)
    elseif ok and meta.error ~= nil then
      local err = meta.error
      meta.error = nil
      finalize_stream(tostring(err))
    elseif ok then
      finalize_stream(nil)
    else
      local status = result and result.status or nil
      local body = table.concat(raw_lines, "\n")
      finalize_stream(extract_error(body, status))
    end
  end)

  if handle == nil then
    finalize_stream("Could not start a streaming request to Julia's bridge.")
  else
    stream_handle = handle
  end
end

local function stop()
  if not streaming.active then
    return
  end
  stream_stopped = true
  if stream_handle ~= nil then
    pcall(function()
      stream_handle:stop()
    end)
    stream_handle = nil
  end
  streaming.active = false
  streaming.status = "idle"
  local partial = trim(streaming.text or "")
  streaming.text = ""
  meta.error = nil
  if partial ~= "" then
    table.insert(messages, {
      id = "local-assistant-" .. tostring(noctalia.nowMs()),
      role = "assistant",
      content = partial,
      created_at = os.time(),
    })
  end
  publish(true)
end

local function new_conversation()
  if streaming.active then
    stop()
  end
  meta.error = nil
  local accepted = noctalia.http({
    url = endpoint() .. "/ui/new",
    method = "POST",
    body = "{}",
    headers = { "Content-Type: application/json" },
  }, function(resp)
    if resp and resp.ok and resp.status == 200 then
      messages = {}
      meta.conversation = { id = nil, messages = {}, summary = "", message_count = 0 }
      publish(true)
      fetch_state()
    else
      meta.error = "Could not start a new conversation."
      publish(true)
    end
  end)
  if not accepted then
    meta.error = "Could not reach Julia's bridge to start a new conversation."
    publish(true)
  end
end

local function forget_memory(id)
  if type(id) ~= "number" then
    return
  end
  local accepted = noctalia.http({
    url = endpoint() .. "/ui/memory/forget",
    method = "POST",
    body = noctalia.json.encode({ id = id }) or "{}",
    headers = { "Content-Type: application/json" },
  }, function(resp)
    if resp and resp.ok and resp.status == 200 then
      fetch_state()
    else
      meta.error = "Could not forget that memory."
      publish(true)
    end
  end)
  if not accepted then
    meta.error = "Could not reach Julia's bridge to forget that memory."
    publish(true)
  end
end

local function retry()
  local text = trim(meta.last_text or "")
  if text == "" or streaming.active then
    return
  end
  local last = messages[#messages]
  if type(last) == "table" and last.role == "user" and last.content == text then
    table.remove(messages)
  end
  meta.error = nil
  publish(true)
  send(text)
end

local function handle_command(cmd)
  if type(cmd) ~= "table" then
    return
  end
  local action = cmd.action
  if action == "send" then
    send(cmd.text)
  elseif action == "stop" then
    stop()
  elseif action == "new" then
    new_conversation()
  elseif action == "refresh" then
    fetch_state()
  elseif action == "retry" then
    retry()
  elseif action == "forget_memory" then
    forget_memory(cmd.id)
  end
end

function onIpc(event, payload)
  if event == "send" or event == "ask" then
    send(tostring(payload or ""))
  elseif event == "stop" then
    stop()
  elseif event == "new" or event == "clear" then
    new_conversation()
  elseif event == "refresh" then
    fetch_state()
  elseif event == "retry" then
    retry()
  elseif event == "forget_memory" then
    forget_memory(tonumber(payload))
  elseif event == "ping" then
    noctalia.notify("Julia", "I'm here.")
  end
end

function onExit(_signal, _reason)
  if stream_handle ~= nil then
    pcall(function()
      stream_handle:stop()
    end)
    stream_handle = nil
  end
end

function update()
  if streaming.active and stream_last_data > 0 and (noctalia.nowMs() - stream_last_data) > STREAM_IDLE_TIMEOUT_MS then
    meta.error = "The reply timed out. Your local model may be busy or thermally throttled."
    stop()
    return
  end
  if not streaming.active and not refreshing then
    fetch_state()
  end
end

noctalia.setUpdateInterval(REFRESH_MS)
noctalia.state.watch(CMD_KEY, function(cmd)
  if type(cmd) ~= "table" or type(cmd.seq) ~= "number" then
    return
  end
  if cmd.seq <= last_cmd_seq then
    return
  end
  last_cmd_seq = cmd.seq
  handle_command(cmd)
end)

publish(true)
fetch_state()
