-- Names Rex tabs after what is running in them.
--
--   rex do ~/.config/rex/tab-namer.lua --all            # watch every session
--   rex do ~/.config/rex/tab-namer.lua --all once=true  # one sweep, then exit
--   rex do ~/.config/rex/tab-namer.lua --all dry=true once=true
--
-- A tab is renamed only while its label is Rex's default ("Window 1a2b3c4d")
-- or the last label this script gave it, so a manual rename sticks. The
-- labels it set are kept in a state file so that holds across restarts.

local TERMINAL = "com.superlogical.terminal"
local MAX_LEN = 40
local DRY = rex.args.dry == true or rex.args.dry == "true"
local ONCE = rex.args.once == true or rex.args.once == "true"

local state_dir = (os.getenv("XDG_STATE_HOME") or (os.getenv("HOME") .. "/.local/state")) .. "/rex"
local state_path = state_dir .. "/tab-names.json"

local function load_state()
  local f = io.open(state_path, "r")
  if not f then return {} end
  local text = f:read("*a")
  f:close()
  local ok, decoded = pcall(rex.json.decode, text)
  return (ok and type(decoded) == "table") and decoded or {}
end

-- window_id -> label this script last set
local auto = load_state()

local function save_state()
  if DRY then return end
  rex.exec({ "mkdir", "-p", state_dir })
  local f = io.open(state_path, "w")
  if not f then return end
  f:write(rex.json.encode(auto))
  f:close()
end

local function basename(path)
  if not path or path == "" then return nil end
  path = path:gsub("^file://[^/]*", ""):gsub("/+$", "")
  return path:match("([^/]+)$")
end

-- Worktrees live at <repo>/.worktrees/<branch>; show "repo:branch".
local function place(cwd)
  if not cwd then return nil end
  local repo, wt = cwd:match("([^/]+)/%.worktrees/([^/]+)")
  if repo then return repo .. ":" .. wt end
  if cwd == os.getenv("HOME") then return "~" end
  return basename(cwd)
end

local function truncate(s)
  if #s <= MAX_LEN then return s end
  -- Cut on a UTF-8 boundary.
  local cut = MAX_LEN - 1
  while cut > 0 and s:byte(cut + 1) and s:byte(cut + 1) >= 0x80 and s:byte(cut + 1) < 0xC0 do
    cut = cut - 1
  end
  return s:sub(1, cut) .. "…"
end

local function clean_title(title)
  if not title then return nil end
  title = title:gsub("^%s+", ""):gsub("%s+$", "")
  -- Drop leading status glyphs some programs prepend (spinners, stars).
  title = title:gsub("^[^%w%(%[~/]+%s+", "")
  -- "file (dir) - Nvim" -> "nvim file"
  local file = title:match("^(.-) %b() %- Nvim$") or title:match("^(.-) %- Nvim$")
  if file then title = "nvim " .. file end
  if title == "" then return nil end
  return title
end

-- Programs whose name says nothing on its own: show the directory instead.
local SHELLS = { zsh = true, bash = true, fish = true, sh = true, login = true, ["-"] = true }

local function block_name(session_id, block_id)
  local args = { session_id = session_id, block_id = block_id }
  local t = rex.block.call(TERMINAL, "title", args)
  local proc = rex.block.call(TERMINAL, "process", args)
  local fg = proc and proc.foreground or {}
  local where = place(fg.cwd)

  local title = clean_title(t and t.title)
  if title and title ~= fg.name and not title:match("^%d+%.%d+%.%d+$") then
    return title
  end

  local prog = fg.name
  -- Claude Code reports its version as the process name.
  if prog and prog:match("^%d+%.%d+%.%d+$") then prog = "claude" end
  if not prog or SHELLS[prog] then return where end
  if where then return prog .. " · " .. where end
  return prog
end

local function is_default(label)
  return label == nil or label == "" or label:match("^Window %x+$") ~= nil
end

local function window_name(session_id, win)
  local focused = win.focused_block_id
  local blocks = {}
  for _, layer in ipairs(win.layers or {}) do
    for _, b in ipairs(layer.blocks or {}) do
      if b.creator_name == TERMINAL then table.insert(blocks, b.block_id) end
    end
  end
  -- Prefer the focused pane, then the first pane with a usable name.
  table.sort(blocks, function(a, b) return a == focused and b ~= focused end)
  for _, id in ipairs(blocks) do
    local name = block_name(session_id, id)
    if name then return truncate(name) end
  end
  return nil
end

local function name_window(session_id, win)
  local label = win.label
  if not (is_default(label) or auto[win.window_id] == label) then
    return -- named by hand; leave it
  end
  local name = window_name(session_id, win)
  if not name or name == label then return end
  if DRY then
    print(string.format("would rename %q -> %q", label or "", name))
    return
  end
  local _, err = rex.session.set_window_label{
    session_id = session_id, window_id = win.window_id, label = name,
  }
  if err then
    rex.log("warn", "rename " .. win.window_id .. ": " .. tostring(err))
    return
  end
  auto[win.window_id] = name
  save_state()
end

-- Session calls fail with a 409 until this connection attaches to the session.
local attached = {}
local function attach(session_id)
  if attached[session_id] then return true end
  local _, err = rex.session.attach{ session_id = session_id }
  if err then
    rex.log("warn", "attach " .. session_id .. ": " .. tostring(err))
    return false
  end
  attached[session_id] = true
  return true
end

local function sweep_session(session_id)
  if not attach(session_id) then return end
  local view, err = rex.session.view{ session_id = session_id }
  if not view then
    -- The session may have gone away; attach again next time.
    attached[session_id] = nil
    rex.log("warn", "view " .. session_id .. ": " .. tostring(err))
    return
  end
  for _, win in ipairs(view.windows or {}) do
    name_window(session_id, win)
  end
end

local function sweep_all()
  local list = rex.call("session.list") or {}
  for _, s in ipairs(list.sessions or {}) do
    sweep_session(s.session_id)
  end
end

sweep_all()
if ONCE then return end

-- Titles change in bursts (spinners, renames), so coalesce per session.
local pending = {}
local function schedule(session_id)
  if not session_id then return end
  if pending[session_id] then pending[session_id]:cancel() end
  pending[session_id] = rex.after(1.5, function()
    pending[session_id] = nil
    sweep_session(session_id)
  end)
end

local function on_change(ctx) schedule(ctx.session_id) end
rex.on("terminal.title_changed", on_change)
rex.on("terminal.pwd_changed", on_change)
rex.on("terminal.child_exited", on_change)
rex.on("window_created", on_change)
rex.on("window_label_changed", on_change)
rex.on("window_closed", function(ctx, ev)
  if ev.window_id and auto[ev.window_id] then
    auto[ev.window_id] = nil
    save_state()
  end
end)

-- Catch anything the events missed, such as a program that changes without
-- setting a title.
rex.every(300, sweep_all)
