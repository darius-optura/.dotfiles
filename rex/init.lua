-- Rex tryout: the herdr keys from ghostty/config, ported to Rex.
-- Cmd+F project picker, Cmd+K session switcher, Cmd+G Glance PR,
-- Cmd+B flow-breaker, Cmd+Shift+B flow-breaker capture, Cmd+J agent jump,
-- Cmd+Shift+R script menu, Shift+Cmd+O worktrees, Cmd+O browser, Cmd+Shift+M chat.
-- Pickers use rex.ui.
-- Reload with `rex config reload` after a change.

local terminal = "com.superlogical.terminal"
local shell = "com.superlogical.terminal.shell"

-- Type text into the focused terminal, as the ghostty `text:` binds do.
local function typer(data)
  return function(ctx)
    rex.block.call(terminal, "write", { block_id = ctx.block_id, data = data })
    return true
  end
end

-- Panes and tabs, on the same keys ghostty sent to herdr.
rex.bind("cmd+n", "pane.split.right")
rex.bind("cmd+shift+n", "pane.split.down")
rex.bind("cmd+w", "pane.close")
rex.bind("cmd+z", "pane.zoom")
rex.bind("cmd+up", "pane.focus.up")
rex.bind("cmd+down", "pane.focus.down")
rex.bind("cmd+left", "pane.focus.left")
rex.bind("cmd+right", "pane.focus.right")
rex.bind("cmd+t", "client.tab.new")
rex.bind("cmd+shift+t", "pane.move_to_new_tab")
rex.bind("cmd+shift+[", "client.tab.previous")
rex.bind("cmd+shift+]", "client.tab.next")
rex.bind("cmd+,", "client.tab.rename")
for i = 1, 9 do
  rex.bind("cmd+" .. i, "client.tab.goto", { index = i })
end

-- Cmd+S saves in nvim. Cmd+Shift+R is the dev_menu action below; Cmd+R stays with the pane.
rex.bind("cmd+s", typer("\27:w\n"))
rex.bind("cmd+shift+r", "dev_menu")

local home = os.getenv("HOME")

-- Project roots from the tmux-sessionizer config, as bin/rex-sessionizer reads them.
local function project_roots()
  local roots = {}
  local f = io.open(home .. "/.config/tmux-sessionizer/config")
  if f then
    for line in f:lines() do
      if line ~= "" and not line:match("^#") then
        table.insert(roots, (line:gsub("^~", home)))
      end
    end
    f:close()
  end
  if #roots == 0 then
    roots = { home, home .. "/.config", home .. "/.dotfiles" }
  end
  return roots
end

-- `find <paths> <args>`, one line per match. find exits 1 when a path is
-- missing, but still lists the others.
local function find_lines(paths, args)
  local argv = { "find" }
  for _, p in ipairs(paths) do table.insert(argv, p) end
  for _, a in ipairs(args) do table.insert(argv, a) end
  local r, err = rex.exec(argv, { timeout = 10 })
  if r == nil then error(err, 0) end
  local lines = {}
  for line in r.stdout:gmatch("[^\n]+") do table.insert(lines, line) end
  return lines
end

local function tilde(path)
  return path:sub(1, #home) == home and "~" .. path:sub(#home + 1) or path
end

-- Run a command in a floating pane. The pane closes when the command exits,
-- so a failure waits for Enter.
local function float(ctx, cwd, script, ...)
  local argv = { "fish", "-c", script .. '; or read -P "failed, Enter to close "', ... }
  rex.session.new_layer({
    session_id = ctx.session_id,
    bounds = { 0.1, 0.1, 0.8, 0.8 },
    focus = true,
    layout = rex.layout.block({ flavor = shell, options = { cwd = cwd, command = argv } }),
  })
end

-- rex.ui (palette prompts) needs API revision 17. preview.19 has 14.
local function need_ui()
  if not rex.ui then error("needs a Rex build with rex.ui (API revision 17)", 0) end
end

-- Call fn(session, view) for every session. Calls on a session need the
-- connection attached to it, so attach for the call when it is not.
local function each_session(fn)
  for _, s in ipairs((rex.call("session.list") or {}).sessions or {}) do
    local sid = s.session_id
    local view = rex.call("session.view", { session_id = sid })
    local attached = false
    if not view then
      attached = rex.call("session.attach", { session_id = sid }) ~= nil
      view = rex.call("session.view", { session_id = sid })
    end
    if view then fn(s, view) end
    if attached then rex.call("session.detach", { session_id = sid }) end
  end
end

-- Git repos one level under each project root.
local function git_repos()
  local repos = {}
  for _, git in ipairs(find_lines(project_roots(), { "-mindepth", "2", "-maxdepth", "2", "-name", ".git" })) do
    table.insert(repos, git:sub(1, -6))
  end
  table.sort(repos)
  return repos
end

local function pick_repo(title, repos)
  local list = {}
  for _, dir in ipairs(repos) do
    table.insert(list, { id = dir, title = dir:match("[^/]+$"), subtitle = tilde(dir), icon = "folder" })
  end
  return rex.ui.pick({ title = title, placeholder = "Filter repos", items = list })
end

-- Cmd+F: pick a project dir in the palette, then switch to its session or
-- create it. Same dirs and session names as bin/rex-sessionizer (the fallback).
rex.action({
  name = "sessionizer",
  title = "Open Project…",
  run = function(ctx)
    if not rex.ui then return float(ctx, home, "rex-sessionizer") end
    -- Claude renames the session, not its first tab, so a tab label matches too.
    -- A session label wins over a tab label in another session.
    local by_session, by_tab = {}, {}
    each_session(function(s, view)
      by_session[s.label] = s.session_id
      for _, w in ipairs(view.windows or {}) do
        if w.label then by_tab[w.label] = by_tab[w.label] or s.session_id end
      end
    end)
    local open = setmetatable({}, { __index = function(_, name) return by_session[name] or by_tab[name] end })
    local function name_of(dir)
      return (dir:match("[^/]+$"):gsub("%.", "_"))
    end

    local items, seen = {}, {}
    for _, dir in ipairs(find_lines(project_roots(), { "-mindepth", "1", "-maxdepth", "1", "-type", "d" })) do
      if not seen[dir] then
        seen[dir] = true
        table.insert(items, {
          id = dir,
          title = name_of(dir),
          subtitle = tilde(dir),
          icon = "folder",
          detail = open[name_of(dir)] and "●" or nil,
        })
      end
    end
    table.sort(items, function(a, b)
      if (a.detail ~= nil) ~= (b.detail ~= nil) then return a.detail ~= nil end
      return a.subtitle < b.subtitle
    end)

    local dir = rex.ui.pick({ title = "Open project", placeholder = "Filter projects", items = items })
    if dir == nil then return end
    local sid = open[name_of(dir)]
    if sid == nil then
      local s, cerr = rex.call("session.create", {
        label = name_of(dir),
        initial_windows = { {
          window_label = name_of(dir),
          layout = rex.layout.block({ flavor = shell, options = { cwd = dir } }),
        } },
      })
      if s == nil then error(cerr, 0) end
      sid = s.session_id
    end
    rex.client.queue("session.select", { session_id = sid })
  end,
})
rex.bind("cmd+f", "sessionizer")

-- The server runs with a bare PATH, so flow-breaker goes through the login
-- shell, which sets PATH and FLOW_BREAKER_URL. Text arrives in $FB_TEXT.
local function login_sh(cmd, text, cwd)
  local r, err = rex.exec({ os.getenv("SHELL") or "/bin/sh", "-c", cmd },
    { env = { FB_TEXT = text or false }, cwd = cwd, timeout = 15 })
  if r == nil then error(err, 0) end
  if not r.ok then error(r.stderr ~= "" and r.stderr or r.stdout, 0) end
  return r.stdout
end

-- Pick an open PR in repo. Returns its number and head branch.
local function pick_pr(repo, confirm)
  local prs = rex.json.decode(login_sh(
    "gh pr list --limit 100 --json number,title,headRefName,author,isDraft", nil, repo))
  local list, branch_of = {}, {}
  for _, pr in ipairs(prs or {}) do
    branch_of[tostring(pr.number)] = pr.headRefName
    table.insert(list, {
      id = tostring(pr.number),
      title = "#" .. pr.number .. " " .. pr.title,
      subtitle = pr.headRefName .. " · " .. pr.author.login,
      icon = "branch",
      detail = pr.isDraft and "draft" or nil,
    })
  end
  local number = rex.ui.pick({ title = "Pick PR", placeholder = "Filter PRs", items = list, confirm = confirm })
  return number, number and branch_of[number]
end

-- Cmd+Shift+B: capture a line into flow-breaker (scheduled or inbox).
rex.action({
  name = "flow_capture",
  title = "flow-breaker: Capture…",
  category = "flow-breaker",
  run = function(ctx)
    if not rex.ui then
      return float(ctx, home, 'if read -P "capture: " t; and test -n "$t"; flow-breaker capture "$t"; end')
    end
    local text = rex.ui.input({ title = "Capture", placeholder = "call Rishi at 17:30", confirm = "Capture" })
    if text == nil or text == "" then return end
    return { output = login_sh('flow-breaker capture "$FB_TEXT"', text) }
  end,
})
rex.bind("cmd+shift+b", "flow_capture")

-- Palette only: tick today's open tasks to mark them done.
rex.action({
  name = "flow_done",
  title = "flow-breaker: Done…",
  category = "flow-breaker",
  run = function()
    need_ui()
    local tasks = rex.json.decode(login_sh('curl -fsS "$FLOW_BREAKER_URL/tasks"'))
    local items = {}
    for _, t in ipairs(tasks or {}) do
      if not t.done then
        table.insert(items, { id = tostring(t.id), title = t.desc, subtitle = t.time, icon = "clock", detail = t.recurrence })
      end
    end
    local ids = rex.ui.pick({ title = "Mark done", placeholder = "Filter tasks", items = items, multiple = true, confirm = "Done" })
    for _, id in ipairs(ids or {}) do
      login_sh('flow-breaker done "$FB_TEXT"', id)
    end
  end,
})

-- Shift+Cmd+O: open, create, review or remove a .claude/worktrees/<branch>
-- checkout. The fish functions rw, rw-open and rw-rm do the work in a float.
rex.action({
  name = "worktree",
  title = "Worktree…",
  run = function(ctx)
    need_ui()
    local repos = git_repos()
    local wt_dirs = {}
    for _, dir in ipairs(repos) do table.insert(wt_dirs, dir .. "/.claude/worktrees") end

    -- A worktree has a .git file; a branch with a slash nests one dir deeper.
    -- A submodule inside a worktree has one too, so drop nested matches.
    local found = find_lines(wt_dirs, { "-mindepth", "2", "-maxdepth", "4", "-name", ".git" })
    table.sort(found, function(a, b) return #a < #b end)
    local worktrees, taken = {}, {}
    for _, git in ipairs(found) do
      local dir = git:sub(1, -6)
      local nested, up = false, dir
      repeat
        up = up:match("^(.*)/[^/]+$")
        nested = nested or taken[up] ~= nil
      until up == nil or nested
      local main, branch = dir:match("^(.*)/%.claude/worktrees/(.+)$")
      if main and not nested then
        taken[dir] = true
        table.insert(worktrees, { id = dir, title = branch, subtitle = tilde(main), icon = "branch" })
      end
    end
    local items = {
      { id = "+new", title = "New worktree…", icon = "plus" },
      { id = "+review", title = "Review PR…", icon = "link" },
      { id = "+rm", title = "Remove worktrees…", icon = "gear" },
    }
    table.sort(worktrees, function(a, b) return a.subtitle .. a.title < b.subtitle .. b.title end)
    for _, wt in ipairs(worktrees) do table.insert(items, wt) end

    local choice = rex.ui.pick({ title = "Worktree", placeholder = "Filter worktrees", items = items })
    if choice == nil then return end

    if choice == "+new" then
      local repo = pick_repo("New worktree in", repos)
      if repo == nil then return end
      local branch = rex.ui.input({ title = "Branch", placeholder = "feature/…", confirm = "Next" })
      if branch == nil or branch == "" then return end
      local base = rex.ui.pick({
        title = "Base", items = { "origin/main", "origin/master" }, allow_other = true, confirm = "Create",
      })
      if base == nil then return end
      if type(base) == "table" then base = base.text end
      float(ctx, repo, "rw $argv", branch, base)
    elseif choice == "+review" then
      local repo = pick_repo("Review PR in", repos)
      if repo == nil then return end
      local _, branch = pick_pr(repo, "Review")
      if branch == nil then return end
      -- An existing worktree opens as it is; rw bases a new one on origin/<branch>.
      float(ctx, repo, "rw-open --review $argv[1] 2>/dev/null; or rw --review $argv[1]", branch)
    elseif choice == "+rm" then
      local dirs = rex.ui.pick({
        title = "Remove worktrees", placeholder = "Filter worktrees", items = worktrees,
        multiple = true, confirm = "Remove",
      })
      if dirs == nil or #dirs == 0 then return end
      -- rw-rm needs a cwd inside the repo; it leaves the checkout before removal.
      float(ctx, home, "for d in $argv; cd $d; and rw-rm $d; end", unpack(dirs))
    else
      local main, branch = choice:match("^(.*)/%.claude/worktrees/(.+)$")
      float(ctx, main, "rw-open $argv", branch)
    end
  end,
})
rex.bind("shift+cmd+o", "worktree")

-- Palette only: pick a PR, then a Claude in the repo runs /occam:inquest.
-- Inquest runs bench (rw --review), then hands the review to that session's claude.
rex.action({
  name = "inquest_pr",
  title = "Inquest PR…",
  run = function(ctx)
    need_ui()
    local repo = pick_repo("Inquest PR in", git_repos())
    if repo == nil then return end
    local number = pick_pr(repo, "Inquest")
    if number == nil then return end
    float(ctx, repo, 'claude "/occam:inquest $argv[1]"', number)
  end,
})

-- Cmd+J: jump to any pane that runs claude or is labelled claude, in any
-- session. Agents that wait for you sort first, from the status Claude Code
-- reports (OSC 7501). A claude pane where claude exited shows "stopped".
local agent_rank = { blocked = 1, error = 2, done = 3, idle = 4, working = 5, stopped = 7 }
rex.action({
  name = "agents",
  title = "Jump to Agent…",
  run = function(ctx)
    need_ui()
    local items, where = {}, {}
    each_session(function(s, view)
      for _, w in ipairs(view.windows or {}) do
        for _, layer in ipairs(w.layers or {}) do
          for _, b in ipairs(layer.blocks or {}) do
            local on = { session_id = s.session_id, block_id = b.block_id }
            local proc = b.flavor == shell and rex.block.call(terminal, "process", on)
            local running = proc and proc.foreground and proc.foreground.argv0 == "claude"
            if running or b.label == "claude" then
              local st = running and rex.block.call(terminal, "program_status", on)
              local rec = st and st.records and st.records[1] or {}
              local state = rec.state or (not running and "stopped") or nil
              local id = s.session_id .. " " .. b.block_id
              where[id] = { session_id = s.session_id, window_id = w.window_id, block_id = b.block_id }
              table.insert(items, {
                id = id,
                title = s.label,
                subtitle = rec.msg or w.label,
                icon = "terminal",
                detail = state,
                rank = agent_rank[state or ""] or 6,
              })
            end
          end
        end
      end
    end)
    table.sort(items, function(a, b)
      if a.rank ~= b.rank then return a.rank < b.rank end
      return a.title < b.title
    end)
    for _, it in ipairs(items) do it.rank = nil end

    local id = rex.ui.pick({ title = "Jump to agent", placeholder = "Filter agents", items = items })
    if id == nil then return end
    local t = where[id]
    local attached = rex.call("session.attach", { session_id = t.session_id }) ~= nil
    rex.call("session.focus_window", { session_id = t.session_id, window_id = t.window_id })
    rex.call("session.focus_block", { session_id = t.session_id, block_id = t.block_id })
    if attached and t.session_id ~= ctx.session_id then
      rex.call("session.detach", { session_id = t.session_id })
    end
    rex.client.queue("session.select", { session_id = t.session_id })
  end,
})
rex.bind("cmd+j", "agents")

-- Cmd+R: pick a package.json script in the focused pane's dir (or a parent),
-- then type it there. The intent dev server variants sit on top.
local dev_favourites = {
  { id = "INTENT_WORKTREE_SKIP_SEED=true npm run dev:isolated", title = "dev:isolated (skip seed)", icon = "star" },
  { id = "npm run dev:isolated", title = "dev:isolated (seed)", icon = "star" },
}
rex.action({
  name = "dev_menu",
  title = "Run Script…",
  run = function(ctx)
    need_ui()
    local p = rex.block.call(terminal, "pwd", { block_id = ctx.block_id })
    local dir = p and p.pwd and p.pwd:gsub("^file://[^/]*", ""):gsub("%%(%x%x)", function(h)
      return string.char(tonumber(h, 16))
    end)
    if not dir then error("the focused pane has no working directory", 0) end

    local pkg
    while dir and dir ~= "" do
      local f = io.open(dir .. "/package.json")
      if f then
        pkg = rex.json.decode(f:read("*a"))
        f:close()
        break
      end
      dir = dir:match("^(.*)/[^/]+$")
    end
    if not pkg then error("no package.json in the focused pane's dir or its parents", 0) end

    -- rex.ui.pick rejects duplicate ids, and a favourite can equal a script.
    local items, seen = {}, {}
    if pkg.scripts and pkg.scripts["dev:isolated"] then
      for _, fav in ipairs(dev_favourites) do
        table.insert(items, fav)
        seen[fav.id] = true
      end
    end
    local names = {}
    for name in pairs(pkg.scripts or {}) do table.insert(names, name) end
    table.sort(names)
    for _, name in ipairs(names) do
      if not seen["npm run " .. name] then
        table.insert(items, { id = "npm run " .. name, title = name, subtitle = pkg.scripts[name], icon = "code" })
      end
    end

    local cmd = rex.ui.pick({ title = "Run script", placeholder = "Filter scripts", items = items, confirm = "Run" })
    if cmd == nil then return end
    rex.block.call(terminal, "write", { block_id = ctx.block_id, data = cmd .. "\n" })
  end,
})

-- A floating pane labelled `label` that runs `command`, one per Rex. Rex can't
-- move a block between sessions, so a pane in another session closes and reopens
-- here. The app must keep its state outside the pane (daemon, database).
local function float_app(label, command)
  return function(ctx)
    local here
    local sessions = rex.call("session.list") or { sessions = {} }
    for _, s in ipairs(sessions.sessions) do
      local sid = s.session_id
      -- Calls on a session need the connection attached to it.
      local blocks = rex.call("session.list_blocks", { session_id = sid })
      local attached = false
      if not blocks then
        attached = rex.call("session.attach", { session_id = sid }) ~= nil
        blocks = rex.call("session.list_blocks", { session_id = sid })
      end
      for _, b in ipairs(blocks and blocks.blocks or {}) do
        if b.label == label then
          if sid == ctx.session_id and not here then
            here = b.block_id
          else
            rex.call("block.close", { session_id = sid, block_id = b.block_id })
          end
        end
      end
      if attached then
        rex.call("session.detach", { session_id = sid })
      end
    end
    if here then
      rex.session.focus_block({ session_id = ctx.session_id, block_id = here })
      return true
    end
    local layer = rex.session.new_layer({
      session_id = ctx.session_id,
      bounds = { 0.1, 0.1, 0.8, 0.8 },
      focus = true,
      layout = rex.layout.block({ flavor = shell, options = { command = command } }),
    })
    if layer then
      rex.session.set_block_label({ session_id = ctx.session_id, block_id = layer.block_ids[1], label = label })
    end
    return true
  end
end

-- Cmd+B: flow-breaker (state lives in its daemon).
rex.bind("cmd+b", float_app("flow-breaker", { "flow-breaker" }))

-- Cmd+Shift+M: WhatsApp and Telegram through nchat (state lives in ~/.config/nchat).
rex.action({ name = "chat", title = "Chat (WhatsApp, Telegram)", run = float_app("nchat", { "nchat" }) })
rex.bind("cmd+shift+m", "chat")

-- Cmd+O: terminal-browser in a split to the right of the focused pane.
-- An empty URL opens a blank browser; Cmd+L in it edits the URL.
rex.action({
  name = "browser",
  title = "Open Browser…",
  run = function(ctx)
    local url = rex.ui and rex.ui.input({ title = "Open in browser", placeholder = "github.com or localhost:3000", confirm = "Open" })
    if rex.ui and url == nil then return end
    local argv = { "fish", "-c", "terminal-browser open $argv" }
    if url and url ~= "" then table.insert(argv, url) end
    local _, err = rex.call("session.new_split", {
      session_id = ctx.session_id,
      anchor_id = ctx.block_id,
      direction = "horizontal",
      side = "after",
      ratio = 0.5,
      focus = true,
      layout = rex.layout.block({ flavor = shell, label = "browser", options = { command = argv } }),
    })
    if err then error("browser: " .. tostring(err), 0) end
  end,
})
rex.bind("cmd+o", "browser")

-- Cmd+K: Rex's own session switcher, in place of herdr-bar.
rex.bind("cmd+k", "session.switch")

-- Cmd+G: PR Glance (rex/rex-pr-glance submodule). Opens it to the right of the
-- focused terminal, then focuses it, then closes it.
require("rex-pr-glance").setup({ ratio = 0.72 })
rex.bind("cmd+g", "pr_glance")
