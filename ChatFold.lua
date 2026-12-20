-------------------------------------------------------------------------------
--  Chat Fold
--
--  Folds a run of low-value chat lines (system notices, addon output,
--  experience and loot lines) under one clickable "See 14 System messages"
--  line and leaves the newest few visible. Which kinds of line fold is a
--  per-kind toggle; a kind that is off (party and guild by default) never
--  folds and ends the run, so those lines always stay on screen.
--
--  This file is the folding and the /chatfold command. Options.lua is the
--  settings window; it reaches the settings through the shared table.
--
--  How it edits chat without redrawing it:
--    - Only two ScrollingMessageFrame calls ever change a window, both ones
--      Blizzard exposes to addons through its secure mixin:
--      RemoveMessagesByPredicate (drop a line) and TransformMessages (rewrite
--      a line in place). Nothing is cleared or re-added.
--    - A fold is one line of the window. Folding more lines into it removes
--      them and rewrites its count. Opening it rewrites that same line into a
--      multi-line block, so the number of lines in the window never changes
--      when you open or close one.
--    - EllesmereUI's chat draws its own copy of each window on top of
--      Blizzard's and keeps Blizzard's invisible copy underneath for link
--      clicks. Every edit is made to both copies, in the same order, so they
--      stay line for line the same and Ellesmere never has to rebuild.
--
--  Lines are found by position and checked by text before every edit. If a
--  line is not where it should be, nothing is changed; if an edit does not do
--  exactly what was asked, folding turns itself off until /reload.
-------------------------------------------------------------------------------
local ADDON, ns = ...
ns = ns or {}

local KEEP_MIN, KEEP_MAX = 1, 20
local PAGE_MIN, PAGE_MAX = 4, 40
local SCAN_MAX = 300     -- how many lines back one pass reads
local FOLD_MAX = 250     -- lines one fold holds before the next run starts a new one
local SWEEP_EVERY = 20   -- new folds between sweeps for folds that scrolled out of the buffer
local NAMED_MAX = 3      -- kinds a fold line names before it says "and more"
local TRACE = 8          -- newest lines of a window that /chatfold debug explains

local OWN_TAG = "|cffffb347Chat Fold:|r"
local LINK_HEAD = "addon:" .. ADDON .. ":"
local TOKEN = "|H" .. LINK_HEAD .. "%d:"                 -- unique to one fold
local TOKEN_FIND = "|H" .. LINK_HEAD .. "(%d+):"
local CLICK_FIND = "^" .. LINK_HEAD .. "(%d+):(%a)"
-- The fold line is made to not read as a chat message: indented, dim, no
-- timestamp and no brackets. The page links inside an open fold keep the
-- usual bracketed link look.
local INDENT = "   "
local FOLD_LINK = "|cff8a94a6|H" .. LINK_HEAD .. "%d:t|h%s %s|h|r"
local PAGE_LINK = "|cff8ec8ff|H" .. LINK_HEAD .. "%d:%s|h[%s]|h|r"
local MARK_R, MARK_G, MARK_B = 0.54, 0.58, 0.65          -- the fold line's base colour

-- key, on by default, the name a fold line uses, what the kind covers. The
-- order is the order the settings window and /chatfold status list them.
local KINDS = {
    { "system",      true,  "System",      "notices, logins, channel joins" },
    { "addon",       true,  "Addon",       "addon output" },
    { "progress",    true,  "Progress",    "experience, honor, reputation, skill" },
    { "loot",        true,  "Loot",        "loot, money, currency" },
    { "achievement", false, "Achievement", "" },
    { "npc",         false, "NPC",         "NPC speech" },
    { "channel",     false, "Channel",     "General, Trade, ..." },
    { "say",         false, "Say",         "say, yell, emotes" },
    { "whisper",     false, "Whisper",     "" },
    { "party",       false, "Party",       "" },
    { "raid",        false, "Raid",        "" },
    { "instance",    false, "Instance",    "" },
    { "guild",       false, "Guild",       "guild and officer" },
    { "other",       false, "Other",       "anything else" },
}
local KIND_NAME, KIND_ORDER = {}, {}
for i = 1, #KINDS do
    KIND_NAME[KINDS[i][1]] = KINDS[i][3]
    KIND_ORDER[KINDS[i][1]] = i
end

-- ChatTypeInfo name -> kind. Names not listed fall to the prefix rules in
-- KindOfType, then to "other".
local TYPE_KIND = {
    SYSTEM = "system", TARGETICONS = "system", AFK = "system", DND = "system",
    IGNORED = "system", FILTERED = "system", RESTRICTED = "system",
    CHANNEL_JOIN = "system", CHANNEL_LEAVE = "system", CHANNEL_LIST = "system",
    CHANNEL_NOTICE = "system", CHANNEL_NOTICE_USER = "system",
    BN_ALERT = "system", BN_BROADCAST = "system", BN_BROADCAST_INFORM = "system",
    BN_INLINE_TOAST_ALERT = "system", BN_INLINE_TOAST_BROADCAST = "system",
    BN_INLINE_TOAST_BROADCAST_INFORM = "system", BN_WHISPER_PLAYER_OFFLINE = "system",
    ENCOUNTER_EVENT = "system",
    SKILL = "progress",
    LOOT = "loot", CURRENCY = "loot", MONEY = "loot", OPENING = "loot",
    TRADESKILLS = "loot", PET_INFO = "loot", COLLECTED_APPEARANCE = "loot",
    ACHIEVEMENT = "achievement", GUILD_ACHIEVEMENT = "achievement",
    RAID_BOSS_WHISPER = "npc", RAID_BOSS_EMOTE = "npc", QUEST_BOSS_EMOTE = "npc",
    CHANNEL = "channel", COMMUNITIES_CHANNEL = "channel",
    SAY = "say", YELL = "say", EMOTE = "say", TEXT_EMOTE = "say",
    WHISPER = "whisper", SMART_WHISPER = "whisper", WHISPER_INFORM = "whisper",
    REPLY = "whisper", BN_WHISPER = "whisper", BN_WHISPER_INFORM = "whisper",
    PARTY = "party", PARTY_LEADER = "party",
    RAID = "raid", RAID_LEADER = "raid", RAID_WARNING = "raid",
    INSTANCE_CHAT = "instance", INSTANCE_CHAT_LEADER = "instance",
    GUILD = "guild", OFFICER = "guild", GUILD_DISCORD = "guild",
}

local function KindOfType(name)
    local kind = TYPE_KIND[name]
    if kind then return kind end
    if name:find("^CHANNEL%d") then return "channel" end
    if name:find("^COMBAT_") then return "progress" end
    if name:find("^BG_SYSTEM_") then return "system" end
    if name:find("^MONSTER_") then return "npc" end
    return "other"
end

local db                 -- ChatFoldDB
local folds = {}         -- [id] = { id, frame, lines = { {text, r, g, b, kind}, ... }, open, from }
-- A fold line is found by its id, so ids start from the clock: a line that
-- some chat-history addon brings back after a /reload can never share one
-- with a fold made since.
local nextId = time() % 1000000 * 1000
local sinceSweep = 0
local hooked = {}        -- [chat frame] = true
local faulted            -- reason folding switched itself off, or nil
local lastSkip = {}      -- [chat frame] = why the last pass changed nothing
local passes = {}        -- [chat frame] = { passes run, length of the newest run at the last one }

-------------------------------------------------------------------------------
--  Small helpers
-------------------------------------------------------------------------------
local function IsSecret(v)
    return issecretvalue ~= nil and issecretvalue(v) or false
end

-- A string we may read, compare and match. In instances chat text can be a
-- secret value, which errors on any of those.
local function IsPlain(v)
    return not IsSecret(v) and type(v) == "string"
end

local function Print(msg)
    local f = DEFAULT_CHAT_FRAME
    if f then f:AddMessage(OWN_TAG .. " " .. msg) end
end

local function Fault(why)
    if faulted then return end
    faulted = why
    Print("a chat line was not where it should be, so folding is off until /reload. (" .. why .. ")")
    if ns.OnChanged then ns.OnChanged() end
end

-- Names in the families KindOfType places by prefix, looked up one by one.
local FAMILY_NAMES = {
    "COMBAT_XP_GAIN", "COMBAT_HONOR_GAIN", "COMBAT_FACTION_CHANGE", "COMBAT_MISC_INFO",
    "COMBAT_GUILD_XP_GAIN", "BG_SYSTEM_NEUTRAL", "BG_SYSTEM_ALLIANCE", "BG_SYSTEM_HORDE",
    "MONSTER_SAY", "MONSTER_PARTY", "MONSTER_YELL", "MONSTER_WHISPER", "MONSTER_EMOTE",
}

-- Chat type id -> ChatTypeInfo name. The game empties ChatTypeInfo at startup
-- and keeps its entries in the table its metatable's __index points at, so
-- ChatTypeInfo.LOOT reads but pairs(ChatTypeInfo) finds nothing. Names are
-- taken from both tables, and every name this file can place is looked up
-- directly as well, in case that second table is ever out of reach.
local function TypeNames()
    local byId = {}
    local info = ChatTypeInfo
    if type(info) ~= "table" then return byId end
    local function note(name)
        if type(name) ~= "string" then return end
        local entry = info[name]
        local id = type(entry) == "table" and entry.id
        if type(id) ~= "number" then return end
        -- Two names can share an id; one we can place wins.
        local have = byId[id]
        if have == nil or (KindOfType(have) == "other" and KindOfType(name) ~= "other") then
            byId[id] = name
        end
    end
    for name in pairs(info) do note(name) end
    local meta = getmetatable(info)
    local kept = type(meta) == "table" and meta.__index
    if type(kept) == "table" then
        for name in pairs(kept) do note(name) end
    end
    for name in pairs(TYPE_KIND) do note(name) end
    for i = 1, #FAMILY_NAMES do note(FAMILY_NAMES[i]) end
    for i = 1, MAX_WOW_CHAT_CHANNELS or 20 do note("CHANNEL" .. i) end
    return byId
end

local typeById
local function KindOfLine(typeID)
    if typeID == nil then return "addon" end        -- print() and bare AddMessage calls carry no type
    if IsSecret(typeID) or type(typeID) ~= "number" then return nil end
    local name = typeById and typeById[typeID]
    if name == nil then
        typeById = TypeNames()
        name = typeById[typeID]
        if name == nil then
            typeById[typeID] = false                -- remember the miss
            name = false
        end
    end
    if not name then return "other" end
    return KindOfType(name)
end

-------------------------------------------------------------------------------
--  The two copies of a window
-------------------------------------------------------------------------------
-- Returns Ellesmere's copy of the window (nil when there is none) and whether
-- the window can be edited now. It cannot while Ellesmere's chat is loaded
-- and has set up its panel for this window but not yet its copy. Looked up
-- every time, so a copy Ellesmere replaces is never edited from a stale
-- reference.
local function MirrorOf(cf)
    local eui = _G.EllesmereUI
    local data = eui and eui._chatCFD
    if type(data) ~= "function" then return nil, true end
    local ok, d = pcall(data, cf)
    local bg = ok and type(d) == "table" and d.bg
    if not (bg and bg.GetChildren) then return nil, true end
    local kids = { bg:GetChildren() }
    for i = 1, #kids do
        local k = kids[i]
        -- Told apart by its methods: a message frame made in Lua reports its
        -- object type as plain "Frame".
        if k ~= cf and type(k.RemoveMessagesByPredicate) == "function"
            and type(k.TransformMessages) == "function"
            and type(k.GetMessageInfo) == "function"
            and type(k.GetNumMessages) == "function" then
            return k, true
        end
    end
    return nil, false
end

-- Removes the lines at the given positions (oldest line is 1). targets maps a
-- position to the text expected there; the predicate is called once per line,
-- oldest first, and a line is only dropped when its text matches.
local function RemoveAt(S, targets, count)
    local before = S:GetNumMessages()
    local calls, hits, bad = 0, 0, false
    S:RemoveMessagesByPredicate(function(msg)
        calls = calls + 1
        local want = targets[calls]
        if want == nil then return false end
        if IsPlain(msg) and msg == want then
            hits = hits + 1
            return true
        end
        bad = true
        return false
    end)
    return not bad and hits == count and S:GetNumMessages() == before - count
end

-- Rewrites the line at one position. Only valid straight after RemoveAt on
-- the same window: removing rebuilds the buffer oldest first, and the
-- transform walks it in stored order.
local function TransformAt(S, index, want, text, r, g, b)
    local calls, hits, bad = 0, 0, false
    S:TransformMessages(function(msg)
        calls = calls + 1
        if calls ~= index then return false end
        if IsPlain(msg) and msg == want then
            hits = hits + 1
            return true
        end
        bad = true
        return false
    end, function()
        return text, r, g, b
    end)
    if bad or hits ~= 1 then return false end
    local now = S:GetMessageInfo(index)
    return IsPlain(now) and now == text
end

-- Rewrites the line holding a fold's link, wherever it is. Returns how many
-- lines matched (0 once the fold has scrolled out of the buffer).
local function TransformByToken(S, token, text, r, g, b)
    local hits = 0
    S:TransformMessages(function(msg)
        if IsPlain(msg) and msg:find(token, 1, true) then
            hits = hits + 1
            return true
        end
        return false
    end, function()
        return text, r, g, b
    end)
    return hits
end

-------------------------------------------------------------------------------
--  What a fold looks like
-------------------------------------------------------------------------------
local function PageLink(id, action, label)
    return PAGE_LINK:format(id, action, label)
end

-- The kinds a fold holds, most lines first: "System", "System and Addon",
-- "Addon, System and Loot", then "... and more" past NAMED_MAX kinds.
local function KindsLabel(lines)
    local counts, keys = {}, {}
    for i = 1, #lines do
        local kind = lines[i].kind
        if not counts[kind] then
            counts[kind] = 0
            keys[#keys + 1] = kind
        end
        counts[kind] = counts[kind] + 1
    end
    table.sort(keys, function(a, b)
        if counts[a] ~= counts[b] then return counts[a] > counts[b] end
        return KIND_ORDER[a] < KIND_ORDER[b]
    end)
    local names = {}
    for i = 1, math.min(#keys, NAMED_MAX) do
        names[i] = KIND_NAME[keys[i]]
    end
    if #keys > NAMED_MAX then
        return table.concat(names, ", ") .. " and more"
    elseif #names > 1 then
        return table.concat(names, ", ", 1, #names - 1) .. " and " .. names[#names]
    end
    return names[1]
end

local function CountLabel(verb, lines)
    local n = #lines
    return ("%s %d %s %s"):format(verb, n, KindsLabel(lines), n == 1 and "message" or "messages")
end

local function ClosedText(f)
    return INDENT .. FOLD_LINK:format(f.id, "\194\187", CountLabel("See", f.lines))       -- »
end

-- The slice of a fold's lines shown while it is open.
local function Window(f)
    local n, page = #f.lines, db.page
    local last = math.max(1, n - page + 1)
    local from = f.from or last
    if from > last then from = last end
    if from < 1 then from = 1 end
    return from, math.min(n, from + page - 1), n
end

local function Channel(v)
    v = math.floor((tonumber(v) or 1) * 255 + 0.5)
    if v < 0 then v = 0 elseif v > 255 then v = 255 end
    return v
end

local function OpenText(f)
    local from, to, n = Window(f)
    local head = INDENT .. FOLD_LINK:format(f.id, "\194\171", CountLabel("Hide", f.lines))  -- «
    if from > 1 or to < n then
        head = head .. (" |cff909090%d-%d|r"):format(from, to)
        if from > 1 then head = head .. " " .. PageLink(f.id, "e", "Earlier") end
        if to < n then head = head .. " " .. PageLink(f.id, "l", "Later") end
    end
    local parts = { head }
    for i = from, to do
        local line = f.lines[i]
        if line.r ~= nil then
            -- The line's own colour resets (|r) would end ours early, so ours
            -- is opened again after each one. An odd number of pipes before
            -- the r means the last two are an escaped pipe, not a reset.
            local colour = ("|cff%02x%02x%02x"):format(Channel(line.r), Channel(line.g), Channel(line.b))
            local body = line.text:gsub("(|+)r", function(pipes)
                if #pipes % 2 == 1 then return pipes .. "r" .. colour end
            end)
            parts[#parts + 1] = colour .. body .. "|r"
        else
            parts[#parts + 1] = line.text
        end
    end
    return table.concat(parts, "\n")
end

-- Writes a fold's current text into its line on both copies of the window.
local function Redraw(f)
    local cf = f.frame
    local mirror, ready = MirrorOf(cf)
    if not ready then return false end
    local text, r, g, b
    if f.open then
        text = OpenText(f)
    else
        text, r, g, b = ClosedText(f), MARK_R, MARK_G, MARK_B
    end
    local token = TOKEN:format(f.id)
    local hits = TransformByToken(cf, token, text, r, g, b)
    if hits == 0 then
        folds[f.id] = nil       -- its line has scrolled out of the buffer
        return false
    end
    if hits ~= 1 then
        Fault("fold line found " .. hits .. " times")
        return false
    end
    if mirror and TransformByToken(mirror, token, text, r, g, b) ~= 1 then
        Fault("fold line missing from EllesmereUI's window")
        return false
    end
    return true
end

-- Forgets folds whose line is no longer in any window.
local function Sweep()
    sinceSweep = 0
    local live = {}
    for cf in pairs(hooked) do
        for i = 1, cf:GetNumMessages() do
            local msg = cf:GetMessageInfo(i)
            if IsPlain(msg) then
                local id = msg:match(TOKEN_FIND)
                if id then live[tonumber(id)] = true end
            end
        end
    end
    for id in pairs(folds) do
        if not live[id] then folds[id] = nil end
    end
end

-------------------------------------------------------------------------------
--  Folding
-------------------------------------------------------------------------------
local Schedule
local waiting = {}       -- [chat frame] = a look-again timer is pending

-- Walks back from line `from`, no further than line `floor`, while the lines
-- are of a kind that folds. The run ends at a line that does not fold, at a
-- fold line, or at text we may not read. Returns the run (newest first), its
-- length, the closed fold the run sits under if there is one, that same fold
-- when its line needs rewriting, and the position of the line the walk
-- stopped at.
local function ReadRun(cf, from, floor)
    local run, rn, marker, stale = {}, 0, nil, nil
    local i = from
    while i >= floor do
        local msg, r, g, b, typeID = cf:GetMessageInfo(i)
        if not IsPlain(msg) then break end
        local id = msg:match(TOKEN_FIND)
        if id then
            local f = folds[tonumber(id)]
            if f and f.frame == cf and not f.open then
                marker = f
                -- Ellesmere stamps any unstamped line when it rebuilds a
                -- window, which puts a time back on the fold line.
                if msg ~= ClosedText(f) then stale = f end
            end
            break
        end
        if msg:find(OWN_TAG, 1, true) then break end
        local kind = KindOfLine(typeID)
        if not (kind and db.kinds[kind]) then break end
        rn = rn + 1
        run[rn] = { index = i, text = msg, r = r, g = g, b = b, kind = kind }
        i = i - 1
    end
    return run, rn, marker, stale, i
end

-- Folds the `excess` oldest lines of a run, into the fold above it when
-- there is one and into a new fold otherwise. Returns true when it did, or
-- false and, when the window was simply not ready, why.
local function FoldRun(cf, mirror, run, rn, excess, marker)
    local take = {}                         -- the lines to fold, oldest first
    for k = rn, rn - excess + 1, -1 do
        take[#take + 1] = run[k]
    end

    -- Both copies must hold the same text at the same distance from the
    -- newest line before anything is touched.
    local shift = 0
    if mirror then
        shift = mirror:GetNumMessages() - cf:GetNumMessages()
        for i = 1, #take do
            local at = take[i].index + shift
            local theirs = at >= 1 and mirror:GetMessageInfo(at)
            if not (IsPlain(theirs) and theirs == take[i].text) then
                return false, "EllesmereUI's window does not match yet"
            end
        end
        if marker then                      -- its line sits just above the run
            local at = run[rn].index - 1 + shift
            local theirs = at >= 1 and mirror:GetMessageInfo(at)
            if not (IsPlain(theirs) and theirs:find(TOKEN:format(marker.id), 1, true)) then
                return false, "EllesmereUI's window does not match yet"
            end
        end
    end

    -- A new fold turns its oldest line into the fold line; every other line
    -- taken is removed.
    local first = marker and 1 or 2
    local count = #take - first + 1
    if count > 0 then
        local mine, theirs = {}, {}
        for i = first, #take do
            mine[take[i].index] = take[i].text
            theirs[take[i].index + shift] = take[i].text
        end
        if not RemoveAt(cf, mine, count) then
            Fault("could not remove lines")
            return false
        end
        if mirror and not RemoveAt(mirror, theirs, count) then
            Fault("could not remove lines from EllesmereUI's window")
            return false
        end
    end

    if marker then
        for i = 1, #take do
            marker.lines[#marker.lines + 1] = take[i]
        end
        return Redraw(marker)
    end

    nextId = nextId + 1
    local f = { id = nextId, frame = cf, lines = take, open = false }
    local text = ClosedText(f)
    if not TransformAt(cf, take[1].index, take[1].text, text, MARK_R, MARK_G, MARK_B) then
        Fault("could not write the fold line")
        return false
    end
    if mirror and not TransformAt(mirror, take[1].index + shift, take[1].text, text, MARK_R, MARK_G, MARK_B) then
        Fault("could not write the fold line to EllesmereUI's window")
        return false
    end
    folds[f.id] = f
    sinceSweep = sinceSweep + 1
    if sinceSweep >= SWEEP_EVERY then Sweep() end
    return true
end

-- The pass that follows new lines: folds what the newest run holds beyond
-- the lines that stay visible.
local function Process(cf)
    if faulted or not db.enabled then return end
    -- Removing lines under a scrolled-up view would move what is being read.
    -- Nothing announces the view returning to the bottom, so look again each
    -- second until it has.
    if cf:GetScrollOffset() ~= 0 then
        lastSkip[cf] = "scrolled up"
        if not waiting[cf] then
            waiting[cf] = true
            C_Timer.After(1, function()
                waiting[cf] = nil
                Schedule(cf)
            end)
        end
        return
    end
    local mirror, ready = MirrorOf(cf)
    if not ready then
        lastSkip[cf] = "waiting for EllesmereUI's chat window"
        return
    end

    local n = cf:GetNumMessages()
    local run, rn, marker, stale = ReadRun(cf, n, math.max(1, n - SCAN_MAX + 1))
    local seen = passes[cf] or { 0, 0 }
    passes[cf] = seen
    seen[1], seen[2] = seen[1] + 1, rn

    -- A new fold needs two lines to be worth a line of its own. A fold that
    -- cannot hold everything taken this pass is left as it is and a new one
    -- starts below it.
    local excess = rn - db.keep
    if marker and #marker.lines + excess > FOLD_MAX then marker = nil end
    if excess < (marker and 1 or 2) then
        lastSkip[cf] = nil
        if stale then Redraw(stale) end
        return
    end
    local _, why = FoldRun(cf, mirror, run, rn, excess, marker)
    lastSkip[cf] = why
end

-- "Fold now": closes this window's open folds and folds every run in it
-- whole, the newest lines included. Returns how many lines it folded, or nil
-- and why the window was left alone.
local function FoldAll(cf)
    if cf:GetScrollOffset() ~= 0 then return nil, "scrolled up" end
    local mirror, ready = MirrorOf(cf)
    if not ready then return nil, "waiting for EllesmereUI's chat window" end

    for _, f in pairs(folds) do
        if f.frame == cf and f.open then
            f.open, f.from = false, nil
            Redraw(f)
        end
    end

    -- Newest run first: folding a run only moves the lines after it, so the
    -- positions of the older lines still to be read stay as they are.
    local folded = 0
    local i = cf:GetNumMessages()
    while i >= 1 and not faulted do
        local run, rn, marker, stale, stop = ReadRun(cf, i, 1)
        if marker and #marker.lines + rn > FOLD_MAX then marker = nil end
        if rn >= (marker and 1 or 2) then
            local ok, why = FoldRun(cf, mirror, run, rn, rn, marker)
            if ok then
                folded = folded + rn
            elseif why then
                return folded, why      -- the older lines will not match either
            end
        elseif stale then
            Redraw(stale)
        end
        i = stop - 1
    end
    return folded
end

-- Folding runs one frame after the line lands, never inside Blizzard's own
-- AddMessage call, and once for however many lines landed that frame.
local dirty, scheduled = {}, false

local function RunPass()
    scheduled = false
    -- A pass can print (a fault does), and printing marks a window dirty, so
    -- the list is copied and emptied before any window is handled.
    local todo, n = {}, 0
    for cf in pairs(dirty) do
        n = n + 1
        todo[n] = cf
    end
    for i = 1, n do
        local cf = todo[i]
        dirty[cf] = nil
        local ok, err = pcall(Process, cf)
        if not ok then
            Fault("error while folding")
            local handler = geterrorhandler and geterrorhandler()
            if handler then handler(err) end
        end
    end
end

function Schedule(cf)
    dirty[cf] = true
    if not scheduled then
        scheduled = true
        C_Timer.After(0, RunPass)
    end
end

-------------------------------------------------------------------------------
--  Clicks on a fold's links
-------------------------------------------------------------------------------
local function OnLink(link)
    if not IsPlain(link) then return end
    local id, action = link:match(CLICK_FIND)
    if not id then return end
    if faulted then return end
    local f = folds[tonumber(id)]
    if not f then return end
    local open, from = f.open, f.from
    if action == "t" then
        f.open = not f.open
        f.from = nil
    elseif f.open and (action == "e" or action == "l") then
        f.from = Window(f) + (action == "e" and -db.page or db.page)
    else
        return
    end
    -- A click that could not be drawn (Ellesmere's copy not ready) changes
    -- nothing, so the next click is not out of step with what is on screen.
    if not Redraw(f) then
        f.open, f.from = open, from
    end
end

-------------------------------------------------------------------------------
--  Settings, shared by /chatfold and the settings window
-------------------------------------------------------------------------------
local LIMITS = { keep = { KEEP_MIN, KEEP_MAX }, page = { PAGE_MIN, PAGE_MAX } }

local function KindRow(key)
    for i = 1, #KINDS do
        if KINDS[i][1] == key then return KINDS[i] end
    end
end

-- Looks at every window again, so a changed setting shows without waiting
-- for the next chat line.
local function Refold()
    for cf in pairs(hooked) do Schedule(cf) end
    if ns.OnChanged then ns.OnChanged() end     -- the settings window, when it is open
end

local function SetEnabled(on)
    db.enabled = on and true or false
    Refold()
end

-- key is "keep" or "page". Returns false when n is not a whole number in range.
local function SetNumber(key, n)
    local limit = LIMITS[key]
    if not (limit and type(n) == "number" and n == math.floor(n) and n >= limit[1] and n <= limit[2]) then
        return false
    end
    db[key] = n
    if key == "page" and not faulted then
        for _, f in pairs(folds) do
            if f.open then Redraw(f) end
        end
    end
    Refold()
    return true
end

local function SetKind(key, on)
    if not KindRow(key) then return false end
    db.kinds[key] = on and true or false
    Refold()
    return true
end

-- Returns a sentence saying what happened.
local function FoldNow()
    if faulted then return "Folding is off until /reload: " .. faulted .. "." end
    local folded, scrolled, unready = 0, 0, 0
    for cf in pairs(hooked) do
        local ok, n, why = pcall(FoldAll, cf)
        if not ok then
            Fault("error while folding")
            local handler = geterrorhandler and geterrorhandler()
            if handler then handler(n) end
            break
        end
        folded = folded + (n or 0)
        if why and cf:GetNumMessages() > 0 then     -- an empty window is not worth a mention
            if why == "scrolled up" then scrolled = scrolled + 1 else unready = unready + 1 end
        end
    end
    if faulted then return "Folding is off until /reload: " .. faulted .. "." end
    local said = folded == 0 and "Nothing to fold."
        or ("Folded %d %s."):format(folded, folded == 1 and "line" or "lines")
    if scrolled > 0 then
        said = said .. (" %d scrolled-up %s left alone."):format(scrolled, scrolled == 1 and "window was" or "windows were")
    end
    if unready > 0 then
        said = said .. (" EllesmereUI's copy of %d %s not ready; try again in a moment.")
            :format(unready, unready == 1 and "window was" or "windows were")
    end
    return said
end

ns.KINDS = KINDS
ns.LIMITS = LIMITS
ns.Get = function(key) return db[key] end
ns.GetKind = function(key) return db.kinds[key] end
ns.SetEnabled = SetEnabled
ns.SetNumber = SetNumber
ns.SetKind = SetKind
ns.FoldNow = FoldNow
ns.FaultReason = function() return faulted end

-------------------------------------------------------------------------------
--  Slash command
-------------------------------------------------------------------------------
local function OnOff(v)
    return v and "|cff40d040on|r" or "|cffd04040off|r"
end

local function ShowStatus()
    Print(("folding is %s. The newest %d lines of a run stay visible; an open fold shows %d lines at a time.")
        :format(OnOff(db.enabled), db.keep, db.page))
    for i = 1, #KINDS do
        local key, name, detail = KINDS[i][1], KINDS[i][3], KINDS[i][4]
        Print(("  %s  |cffffffff%s|r  %s"):format(OnOff(db.kinds[key]), key, detail ~= "" and detail or name:lower()))
    end
    Print("/chatfold <kind> to switch one. Also: on, off, now, keep <n>, page <n>, status, debug.")
end

-- Why a line would end a run (nil when it folds), then its kind and its chat
-- type where those could be read. The checks ReadRun makes, in its order.
local function Verdict(msg, typeID)
    if IsSecret(msg) then return "its text is secret" end
    if type(msg) ~= "string" then return "it has no text" end
    if msg:match(TOKEN_FIND) then return "it is a fold line" end
    if msg:find(OWN_TAG, 1, true) then return "it is Chat Fold's own line" end
    if IsSecret(typeID) then return "its type is secret" end
    local kind = KindOfLine(typeID)
    if not kind then return "its type is a " .. type(typeID) end
    local named = typeID == nil and "no type" or ((typeById[typeID] or "unknown") .. " " .. typeID)
    if not db.kinds[kind] then return kind .. " is switched off", kind, named end
    return nil, kind, named
end

-- The start of a line, with its escape codes shown rather than drawn.
local function Peek(msg)
    if not IsPlain(msg) then return "" end
    return "|cff909090" .. (msg:sub(1, 30):gsub("|", "||")) .. "|r"
end

-- Says, for each window, what the last pass saw and why each of its newest
-- lines does or does not fold. The report is also kept in the saved settings,
-- where it can be read from the SavedVariables file after a /reload.
local function ShowDebug()
    -- Gathered whole before anything is printed: printing adds lines to the
    -- window being described.
    local out, empty = {}, {}
    local count = 0
    for _ in pairs(folds) do count = count + 1 end
    out[1] = ("%d %s in memory. %s Folding is %s, the newest %d of a run stay."):format(
        count, count == 1 and "fold" or "folds",
        faulted and ("Off until /reload: " .. faulted .. ".") or "No faults.",
        db.enabled and "on" or "off", db.keep)
    for w = 1, NUM_CHAT_WINDOWS or 10 do
        local cf = _G["ChatFrame" .. w]
        local n = cf and cf.GetNumMessages and cf:GetNumMessages()
        if not n then
            -- no such window
        elseif not hooked[cf] then
            if n > 0 then out[#out + 1] = ("  ChatFrame%d: %d lines, not watched"):format(w, n) end
        elseif n == 0 then
            empty[#empty + 1] = "ChatFrame" .. w
        else
            local mirror, ready = MirrorOf(cf)
            local offset = cf:GetScrollOffset()
            local seen = passes[cf]
            out[#out + 1] = ("  ChatFrame%d: %d lines, %s, %s%s%s"):format(w, n,
                mirror and ("EllesmereUI copy with " .. mirror:GetNumMessages() .. " lines")
                    or (ready and "no EllesmereUI copy" or "EllesmereUI copy not ready"),
                seen and ("%d passes, the last read a run of %d"):format(seen[1], seen[2]) or "no pass yet",
                offset ~= 0 and (", scrolled up by " .. tostring(offset)) or "",
                lastSkip[cf] and (", last skipped: " .. lastSkip[cf]) or "")
            local shift = mirror and mirror:GetNumMessages() - n or 0
            for at = n, math.max(1, n - TRACE + 1), -1 do
                local msg, _, _, _, typeID = cf:GetMessageInfo(at)
                local why, kind, named = Verdict(msg, typeID)
                local copy = ""
                if mirror and IsPlain(msg) then
                    local theirs = at + shift >= 1 and mirror:GetMessageInfo(at + shift)
                    if not IsPlain(theirs) then
                        copy = ", no such line in the copy"
                    elseif theirs ~= msg then
                        copy = ", the copy reads " .. Peek(theirs)
                    end
                end
                out[#out + 1] = ("    %d %s%s%s  %s"):format(at,
                    why and ("ends a run: " .. why) or ("folds as " .. kind),
                    named and (" (" .. named .. ")") or "", copy, Peek(msg))
            end
        end
    end
    if #empty > 0 then out[#out + 1] = "  empty: " .. table.concat(empty, ", ") end
    db.report = { at = date and date("%Y-%m-%d %H:%M:%S") or nil, lines = out }
    for i = 1, #out do Print(out[i]) end
end

local function Slash(input)
    local cmd, arg = (input or ""):lower():match("^%s*(%S*)%s*(.-)%s*$")
    if cmd == "" or cmd == "config" or cmd == "options" then
        -- The window is in Options.lua; without it the list is the fallback.
        if ns.ToggleWindow then ns.ToggleWindow() else ShowStatus() end
    elseif cmd == "status" then
        ShowStatus()
    elseif cmd == "on" or cmd == "off" then
        SetEnabled(cmd == "on")
        Print("folding is " .. OnOff(db.enabled) .. ".")
    elseif cmd == "now" then
        Print(FoldNow())
    elseif cmd == "keep" or cmd == "page" then
        local n = tonumber(arg)
        if not (n and SetNumber(cmd, n)) then
            Print(("%s takes a whole number from %d to %d."):format(cmd, LIMITS[cmd][1], LIMITS[cmd][2]))
        elseif cmd == "keep" then
            Print(("the newest %d lines of a run stay visible."):format(n))
        else
            Print(("an open fold shows %d lines at a time."):format(n))
        end
    elseif cmd == "debug" then
        ShowDebug()
    elseif KindRow(cmd) then
        if arg == "on" then
            SetKind(cmd, true)
        elseif arg == "off" then
            SetKind(cmd, false)
        else
            SetKind(cmd, not db.kinds[cmd])
        end
        Print(("%s: folding %s."):format(KindRow(cmd)[3], OnOff(db.kinds[cmd])))
    else
        Print("unknown option \"" .. cmd .. "\". /chatfold status lists them.")
    end
end

-------------------------------------------------------------------------------
--  Startup
-------------------------------------------------------------------------------
local function LoadSettings()
    if type(ChatFoldDB) ~= "table" then ChatFoldDB = {} end
    db = ChatFoldDB
    if type(db.enabled) ~= "boolean" then db.enabled = true end
    if type(db.keep) ~= "number" or db.keep < KEEP_MIN or db.keep > KEEP_MAX then db.keep = 3 end
    if type(db.page) ~= "number" or db.page < PAGE_MIN or db.page > PAGE_MAX then db.page = 12 end
    if type(db.kinds) ~= "table" then db.kinds = {} end
    for i = 1, #KINDS do
        local key, default = KINDS[i][1], KINDS[i][2]
        if type(db.kinds[key]) ~= "boolean" then db.kinds[key] = default end
    end
end

local function HookWindows()
    for i = 1, NUM_CHAT_WINDOWS or 10 do
        local cf = _G["ChatFrame" .. i]
        local combatLog = cf and ((IsCombatLog and IsCombatLog(cf)) or cf == _G.COMBATLOG)
        if cf and not combatLog and not hooked[cf] and cf.AddMessage
            and cf.RemoveMessagesByPredicate and cf.TransformMessages
            and cf.GetMessageInfo and cf.GetScrollOffset then
            hooked[cf] = true
            -- The hook only notes that the window changed. Its body touches
            -- none of Blizzard's frames.
            hooksecurefunc(cf, "AddMessage", Schedule)
        end
    end
end

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")
events:SetScript("OnEvent", function(self, event, name)
    if event == "ADDON_LOADED" then
        if name ~= ADDON then return end
        LoadSettings()
        self:UnregisterEvent("ADDON_LOADED")
    elseif event == "PLAYER_LOGIN" then
        if not db then LoadSettings() end
        HookWindows()
        hooksecurefunc("SetItemRef", OnLink)
    end
end)

SLASH_CHATFOLD1 = "/chatfold"
SLASH_CHATFOLD2 = "/cfold"
SlashCmdList["CHATFOLD"] = Slash
