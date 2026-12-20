-- Stubbed WoW API tests for ChatFold.lua under lua5.1, run from the repo root:
--   lua5.1 tests/harness.lua
-- The chat windows here are a small rewrite of how Blizzard's
-- ScrollingMessageFrame and its circular buffer store, remove and transform
-- lines (including the order they call a predicate in, and the buffer
-- wrapping once it is full). EllesmereUI's copy of a window is stubbed the
-- way its engine does it: a second message frame on a panel, fed by an
-- AddMessage hook that timestamps the line and writes the stamped text back
-- into the first. This checks the addon's bookkeeping against that model, not
-- that the game behaves as modelled.

local failures, checks = 0, 0
local function check(name, got, want)
    checks = checks + 1
    if got ~= want then
        failures = failures + 1
        print(("FAIL %s:\n  got  %s\n  want %s"):format(name, tostring(got), tostring(want)))
    end
end

-------------------------------------------------------------------------------
--  The stubbed game
-------------------------------------------------------------------------------
local SECRET = setmetatable({}, { __tostring = function() return "<secret>" end })
function issecretvalue(v) return v == SECRET end

local errors = {}
function geterrorhandler() return function(err) errors[#errors + 1] = err end end

function time() return 0 end        -- fold ids start from the clock; 0 keeps them 1, 2, 3 here

local timers = {}
C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
local function tick()
    local due = timers
    timers = {}
    for i = 1, #due do due[i]() end
end

function hooksecurefunc(a, b, c)
    local tbl, name, fn = _G, a, b
    if type(a) == "table" then tbl, name, fn = a, b, c end
    local orig = tbl[name]
    tbl[name] = function(...)
        local r1, r2, r3 = orig(...)
        fn(...)
        return r1, r2, r3
    end
end

local itemRefs = {}
function SetItemRef(link) itemRefs[#itemRefs + 1] = link end

SlashCmdList = {}
NUM_CHAT_WINDOWS = 2

-- As the game leaves it (ChatFrameSetup.lua and ImportListToHash): every entry
-- is moved to the table the metatable's __index points at and ChatTypeInfo
-- itself is wiped, so ChatTypeInfo.LOOT reads but pairs(ChatTypeInfo) is empty.
local typeIds = { SYSTEM = 1, GUILD = 2, PARTY = 3, COMBAT_XP_GAIN = 4, LOOT = 5, CHANNEL3 = 6, SAY = 7 }
local typeInfoKept = {}
for name, id in pairs(typeIds) do typeInfoKept[name] = { id = id } end
ChatTypeInfo = setmetatable({}, { __index = typeInfoKept })

-- Blizzard's circular buffer: index 1 is the newest entry.
local function newBuffer(max)
    local b = { head = 0, max = max, elements = {} }
    function b:Count() return #self.elements end
    function b:ElementIndex(index)
        local g = self.head - index + 1
        if g == 0 then return self.max end
        return (g - 1) % self.max + 1
    end
    function b:Get(index)
        if index > 0 and index <= #self.elements then return self.elements[self:ElementIndex(index)] end
    end
    function b:PushFront(e)
        local at = self.head + 1
        self.elements[at] = e
        self.head = at % self.max
        return at
    end
    function b:PushBack(e)
        if #self.elements < self.max then
            table.insert(self.elements, 1, e)
            self.head = (self.head + 1) % self.max
            return 1
        end
    end
    function b:Replace(elements)
        self.head = #elements == 0 and 0 or ((#elements - 1) % self.max + 1)
        self.elements = elements
    end
    return b
end

local function newMessageFrame(name, max)
    local f = { name = name, buf = newBuffer(max or 128), offset = 0, removes = 0, transforms = 0 }
    function f:GetName() return self.name end
    function f:GetObjectType() return "Frame" end    -- what the game reports for this widget
    function f:GetScrollOffset() return self.offset end
    function f:GetNumMessages() return self.buf:Count() end
    local function unpackEntry(e)
        if e.extra then return e.message, e.r, e.g, e.b, unpack(e.extra, 1, e.extra.n) end
        return e.message, e.r, e.g, e.b
    end
    local function package(message, r, g, b, ...)
        local n = select("#", ...)
        local extra
        if n > 0 then extra = { ... }; extra.n = n end
        return { message = message, r = r, g = g, b = b, extra = extra }
    end
    function f:AddMessage(message, r, g, b, ...)
        self.buf:PushFront(package(message, r, g, b, ...))
    end
    function f:BackFillMessage(message, r, g, b, ...)
        self.buf:PushBack(package(message, r, g, b, ...))
    end
    function f:GetMessageInfo(i)
        local e = self.buf:Get(self.buf:Count() - i + 1)
        if e then return unpackEntry(e) end
    end
    function f:RemoveMessagesByPredicate(pred)
        self.removes = self.removes + 1
        if self.buf:Count() == 0 then return end
        local kept = {}
        for i = self.buf:Count(), 1, -1 do          -- oldest first, as Blizzard's RemoveIf
            local e = self.buf:Get(i)
            if not pred(unpackEntry(e)) then kept[#kept + 1] = e end
        end
        self.buf:Replace(kept)
    end
    function f:TransformMessages(pred, transform)
        self.transforms = self.transforms + 1
        for i, e in ipairs(self.buf.elements) do    -- stored order, as Blizzard's TransformIf
            if pred(unpackEntry(e)) then
                self.buf.elements[i] = package(transform(unpackEntry(e)))
            end
        end
    end
    function f:Lines()
        local out = {}
        for i = 1, self:GetNumMessages() do
            local m = self:GetMessageInfo(i)
            out[#out + 1] = m == SECRET and "<secret>" or m
        end
        return out
    end
    return f
end

-- Makes the globals a fresh client would have. withEUI adds Ellesmere's copy.
local clock
local shared        -- the table the addon's files share
local function newGame(withEUI, max)
    timers, errors, itemRefs = {}, {}, {}
    clock = 0
    ChatFoldDB = nil
    function SetItemRef(link) itemRefs[#itemRefs + 1] = link end
    ChatFrame1 = newMessageFrame("ChatFrame1", max)
    ChatFrame2 = newMessageFrame("ChatFrame2", max)
    COMBATLOG = ChatFrame2
    DEFAULT_CHAT_FRAME = ChatFrame1
    EllesmereUI = nil
    local mirror
    if withEUI then
        mirror = newMessageFrame("mirror", max)
        local bg = { GetChildren = function() return { GetObjectType = function() return "Frame" end }, mirror end }
        local data = { [ChatFrame1] = { bg = bg } }
        EllesmereUI = { _chatCFD = function(cf) data[cf] = data[cf] or {}; return data[cf] end }
        hooksecurefunc(ChatFrame1, "AddMessage", function(cf, msg, r, g, b, typeID)
            local display = msg
            if msg ~= SECRET and not msg:find("^%d%d:%d%d ") then
                display = ("%02d:%02d "):format(math.floor(clock / 60), clock % 60) .. msg
                cf.buf:Get(1).message = display
            end
            mirror:AddMessage(display, r, g, b, typeID)
        end)
    end
    local frames = {}
    function CreateFrame()
        local fr = { events = {} }
        function fr:RegisterEvent(e) self.events[e] = true end
        function fr:UnregisterEvent(e) self.events[e] = nil end
        function fr:SetScript(_, fn) self.script = fn end
        frames[#frames + 1] = fr
        return fr
    end
    shared = {}
    assert(loadfile("ChatFold.lua"))("ChatFold", shared)
    for _, fr in ipairs(frames) do
        fr.script(fr, "ADDON_LOADED", "ChatFold")
        fr.script(fr, "PLAYER_LOGIN")
    end
    return ChatFrame1, mirror
end

local function say(cf, kind, text)
    clock = clock + 1
    if kind == "addon" then
        cf:AddMessage(text)
    else
        cf:AddMessage(text, 1, 1, 0, typeIds[kind])
    end
    tick()
end

local function dump(f) return table.concat(f:Lines(), " / ") end
local function click(link) SetItemRef(link); tick() end
local function fold(id, mark, verb, n, kinds)
    return "   |cff8a94a6|Haddon:ChatFold:" .. id .. ":t|h" .. mark .. " " .. verb .. " " .. n .. " "
        .. (kinds or "Addon") .. " messages|h|r"
end
local function see(id, n, kinds) return fold(id, "\194\187", "See", n, kinds) end
local function hide(id, n, kinds) return fold(id, "\194\171", "Hide", n, kinds) end

-------------------------------------------------------------------------------
--  1. Stock chat: a run folds, guild chat stays and ends the run
-------------------------------------------------------------------------------
do
    local cf = newGame(false)
    for i = 1, 4 do say(cf, "addon", "a" .. i) end
    check("four lines, nothing folds yet", dump(cf), "a1 / a2 / a3 / a4")
    say(cf, "SYSTEM", "s5")
    check("five lines fold two", dump(cf), see(1, 2) .. " / a3 / a4 / s5")
    say(cf, "addon", "a6")
    check("a sixth folds one more", dump(cf), see(1, 3) .. " / a4 / s5 / a6")
    say(cf, "GUILD", "g7")
    say(cf, "addon", "a8"); say(cf, "addon", "a9"); say(cf, "addon", "a10")
    check("guild line stays and ends the run", dump(cf), see(1, 3) .. " / a4 / s5 / a6 / g7 / a8 / a9 / a10")
    say(cf, "addon", "a11"); say(cf, "addon", "a12")
    check("second run gets its own fold", dump(cf),
        see(1, 3) .. " / a4 / s5 / a6 / g7 / " .. see(2, 2) .. " / a10 / a11 / a12")
    check("no errors", #errors, 0)

    -- Open, close, and that a closed fold next to its run keeps growing.
    click("addon:ChatFold:2:t")
    check("open shows the folded lines in one entry", cf:Lines()[6],
        hide(2, 2) .. "\na8\na9")
    check("opening does not change the line count", cf:GetNumMessages(), 9)
    say(cf, "addon", "a13"); say(cf, "addon", "a14")
    check("an open fold is not added to", cf:Lines()[6],
        hide(2, 2) .. "\na8\na9")
    check("the run after it starts a new fold", dump(cf):find(see(3, 2), 1, true) ~= nil, true)
    click("addon:ChatFold:2:t")
    check("close restores the fold line", cf:Lines()[6], see(2, 2))
    check("clicks reached SetItemRef once each", #itemRefs, 2)
end

-------------------------------------------------------------------------------
--  2. With EllesmereUI's copy: both windows stay line for line the same
-------------------------------------------------------------------------------
do
    local cf, mirror = newGame(true)
    local kinds = { "addon", "addon", "SYSTEM", "COMBAT_XP_GAIN", "addon", "SYSTEM", "GUILD",
                    "SYSTEM", "SYSTEM", "addon", "addon", "LOOT", "addon", "addon" }
    for i, kind in ipairs(kinds) do say(cf, kind, "m" .. i) end
    check("copies match", dump(mirror), dump(cf))
    check("fold lines carry no timestamp", dump(cf),
        see(1, 3, "Addon and System") .. " / 00:04 m4 / 00:05 m5 / 00:06 m6 / 00:07 m7 / "
        .. see(2, 4, "System and Addon") .. " / 00:12 m12 / 00:13 m13 / 00:14 m14")
    click("addon:ChatFold:2:t")
    check("copies match while open", dump(mirror), dump(cf))
    check("open block keeps each line's colour", cf:Lines()[6],
        hide(2, 4, "System and Addon") .. "\n"
        .. "|cffffff0000:08 m8|r\n|cffffff0000:09 m9|r\n00:10 m10\n00:11 m11")
    click("addon:ChatFold:2:t")
    check("copies match after close", dump(mirror), dump(cf))

    -- A line with its own colour codes keeps its colour after each reset.
    for i = 1, 5 do say(cf, "LOOT", "loot |cff0070ddItem|r x" .. i .. " a||r") end
    check("they join the fold above them", cf:Lines()[6], see(2, 9, "Addon, Loot and System"))
    click("addon:ChatFold:2:t")
    check("colour reopened after a reset, escaped pipe left alone",
        cf:Lines()[6]:find("\n|cffffff0000:15 loot |cff0070ddItem|r|cffffff00 x1 a||r|r\n", 1, true) ~= nil, true)
    check("copies match with coloured lines", dump(mirror), dump(cf))
    check("no errors", #errors, 0)
end

-------------------------------------------------------------------------------
--  3. Identical lines, and a buffer that has wrapped
-------------------------------------------------------------------------------
do
    local cf, mirror = newGame(true, 12)
    for i = 1, 60 do
        if i % 9 == 0 then say(cf, "GUILD", "g" .. i) else say(cf, "addon", "same") end
        if dump(mirror) ~= dump(cf) then
            check("copies match at line " .. i, dump(mirror), dump(cf))
            break
        end
    end
    check("wrapped buffer stays in step", dump(mirror), dump(cf))
    check("window stays within its size", cf:GetNumMessages() <= 12, true)
    -- A run shows its three newest lines, plus one more until a second line
    -- arrives to make a fold worth its own line.
    local guild, streak, longest = 0, 0, 0
    for _, line in ipairs(cf:Lines()) do
        if line:find(" g%d+$") then guild = guild + 1 end
        streak = line:find(" same$") and streak + 1 or 0
        if streak > longest then longest = streak end
    end
    check("guild lines survive", guild >= 1, true)
    check("no run shows more than four plain lines", longest <= 4, true)
    check("folds are present", dump(cf):find("ChatFold:%d+:t") ~= nil, true)
    check("no errors", #errors, 0)
    local out = {}
    DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) out[#out + 1] = m end }
    SlashCmdList.CHATFOLD("debug")
    check("no fault after wrapping", out[1]:find("No faults", 1, true) ~= nil, true)
end

-------------------------------------------------------------------------------
--  4. Paging a long fold
-------------------------------------------------------------------------------
do
    local cf = newGame(false)
    SlashCmdList.CHATFOLD("page 4")
    cf:RemoveMessagesByPredicate(function() return true end)    -- drop the reply
    for i = 1, 13 do say(cf, "addon", "p" .. i) end
    check("ten folded", cf:Lines()[1], see(1, 10))
    click("addon:ChatFold:1:t")
    local L = function(a, label) return "|cff8ec8ff|Haddon:ChatFold:1:" .. a .. "|h[" .. label .. "]|h|r" end
    check("opens on the newest page", cf:Lines()[1],
        hide(1, 10) .. " |cff9090907-10|r " .. L("e", "Earlier") .. "\np7\np8\np9\np10")
    click("addon:ChatFold:1:e")
    check("earlier", cf:Lines()[1],
        hide(1, 10) .. " |cff9090903-6|r " .. L("e", "Earlier") .. " " .. L("l", "Later") .. "\np3\np4\np5\np6")
    click("addon:ChatFold:1:e")
    check("earlier stops at the first line", cf:Lines()[1],
        hide(1, 10) .. " |cff9090901-4|r " .. L("l", "Later") .. "\np1\np2\np3\np4")
    click("addon:ChatFold:1:l")
    check("later", cf:Lines()[1]:find("5-8", 1, true) ~= nil, true)
    click("addon:ChatFold:1:t")
    check("close", cf:Lines()[1], see(1, 10))
    check("no errors", #errors, 0)
end

-------------------------------------------------------------------------------
--  5. Kinds, keep, on/off, own output
-------------------------------------------------------------------------------
do
    local cf = newGame(false)
    for i = 1, 6 do say(cf, "GUILD", "g" .. i) end
    check("guild does not fold by default", cf:GetNumMessages(), 6)
    SlashCmdList.CHATFOLD("guild on"); tick()
    check("our own reply is not folded and ends the run", cf:GetNumMessages(), 7)
    for i = 7, 12 do say(cf, "GUILD", "g" .. i) end
    check("guild folds once switched on", cf:Lines()[8], see(1, 3, "Guild"))
    SlashCmdList.CHATFOLD("guild"); tick()
    check("bare kind name toggles", ChatFoldDB.kinds.guild, false)
    SlashCmdList.CHATFOLD("keep 1"); tick()
    for i = 1, 4 do say(cf, "SYSTEM", "s" .. i) end
    check("keep 1 leaves one line", cf:Lines()[#cf:Lines() - 1], see(2, 3, "System"))
    SlashCmdList.CHATFOLD("off"); tick()
    local before = cf:GetNumMessages()
    for i = 1, 6 do say(cf, "SYSTEM", "t" .. i) end
    check("off folds nothing", cf:GetNumMessages(), before + 6)
    SlashCmdList.CHATFOLD("keep 99"); tick()
    check("keep out of range is refused", ChatFoldDB.keep, 1)
    SlashCmdList.CHATFOLD(""); tick()
    SlashCmdList.CHATFOLD("nonsense"); tick()
    check("no errors", #errors, 0)
    check("channel off by default", ChatFoldDB.kinds.channel, false)
    check("say maps to its kind", ChatFoldDB.kinds.say, false)
end

-------------------------------------------------------------------------------
--  6. Secret text, scrolled-up view, combat log
-------------------------------------------------------------------------------
do
    local cf = newGame(false)
    say(cf, "addon", "a1"); say(cf, "addon", "a2")
    cf:AddMessage(SECRET, 1, 1, 1, typeIds.SYSTEM); tick()
    for i = 3, 6 do say(cf, "addon", "a" .. i) end
    check("secret line ends the run and is left alone", dump(cf), "a1 / a2 / <secret> / a3 / a4 / a5 / a6")
    say(cf, "addon", "a7")
    check("the run after it folds", dump(cf), "a1 / a2 / <secret> / " .. see(1, 2) .. " / a5 / a6 / a7")

    cf.offset = 3
    for i = 8, 12 do say(cf, "addon", "a" .. i) end
    check("nothing folds while scrolled up", cf:GetNumMessages(), 12)
    cf.offset = 0
    tick()      -- the look-again timer fires and asks for a pass
    tick()      -- the pass
    check("catches up once back at the bottom, without a new line", dump(cf),
        "a1 / a2 / <secret> / " .. see(1, 7) .. " / a10 / a11 / a12")
    say(cf, "addon", "a13")
    check("and keeps folding", dump(cf), "a1 / a2 / <secret> / " .. see(1, 8) .. " / a11 / a12 / a13")

    for i = 1, 8 do ChatFrame2:AddMessage("combat " .. i); tick() end
    check("combat log is left alone", ChatFrame2:GetNumMessages(), 8)
    check("no errors", #errors, 0)
end

-------------------------------------------------------------------------------
--  7. A copy that does not match is never edited
-------------------------------------------------------------------------------
do
    local cf, mirror = newGame(true)
    for i = 1, 3 do say(cf, "addon", "a" .. i) end
    mirror.buf:Get(3).message = "changed behind our back"
    local r, t = cf.removes, cf.transforms
    say(cf, "addon", "a4"); say(cf, "addon", "a5")
    check("no removes", cf.removes, r)
    check("no transforms", cf.transforms, t)
    check("window untouched", cf:GetNumMessages(), 5)
    check("no errors", #errors, 0)
end

-------------------------------------------------------------------------------
--  8. Restored history ahead of live lines (BackFillMessage on both copies)
-------------------------------------------------------------------------------
do
    local cf, mirror = newGame(true)
    for i = 5, 1, -1 do
        cf:BackFillMessage("00:00 old" .. i)
        mirror:BackFillMessage("00:00 old" .. i)
    end
    say(cf, "addon", "new1")
    check("restored lines fold with the live one", dump(cf),
        see(1, 3) .. " / 00:00 old4 / 00:00 old5 / 00:01 new1")
    check("copies match", dump(mirror), dump(cf))
    check("no errors", #errors, 0)
end

-------------------------------------------------------------------------------
--  9. A timestamp Ellesmere puts on the fold line when it rebuilds a window
--     comes off again at the next pass
-------------------------------------------------------------------------------
do
    local cf, mirror = newGame(true)
    for i = 1, 5 do say(cf, "addon", "a" .. i) end
    check("fold line first", cf:Lines()[1], see(1, 2))
    cf.buf:Get(4).message = "00:09 " .. see(1, 2)
    mirror.buf:Get(4).message = "00:09 " .. see(1, 2)
    ChatFoldDB.keep = 5
    say(cf, "addon", "a6")
    check("stamp removed, nothing else folded", dump(cf), see(1, 2) .. " / 00:03 a3 / 00:04 a4 / 00:05 a5 / 00:06 a6")
    check("copies match", dump(mirror), dump(cf))
    check("no errors", #errors, 0)
end

-------------------------------------------------------------------------------
--  10. The kinds a fold names
-------------------------------------------------------------------------------
do
    local cf = newGame(false)
    SlashCmdList.CHATFOLD("guild on"); SlashCmdList.CHATFOLD("say on"); tick()
    cf:RemoveMessagesByPredicate(function() return true end)    -- drop the replies
    local kinds = { "SYSTEM", "SYSTEM", "LOOT", "addon", "addon", "addon" }
    for i, kind in ipairs(kinds) do say(cf, kind, "k" .. i) end
    check("two kinds", cf:Lines()[1], see(1, 3, "System and Loot"))
    say(cf, "COMBAT_XP_GAIN", "k7"); say(cf, "GUILD", "k8"); say(cf, "SAY", "k9")
    check("three kinds, most lines first", cf:Lines()[1], see(1, 6, "Addon, System and Loot"))
    say(cf, "SAY", "k10")
    check("past three it says and more; a tie goes in list order", cf:Lines()[1],
        see(1, 7, "Addon, System, Progress and more"))
    click("addon:ChatFold:1:t")
    check("the open fold says the same", cf:Lines()[1]:find("Hide 7 Addon, System, Progress and more messages", 1, true) ~= nil, true)
    check("no errors", #errors, 0)
end

-------------------------------------------------------------------------------
--  11. Fold now: every run folds whole, open folds close, other lines stay
-------------------------------------------------------------------------------
do
    local cf, mirror = newGame(true)
    local kinds = { "addon", "addon", "GUILD", "SYSTEM", "SYSTEM", "SYSTEM", "GUILD", "addon", "GUILD",
                    "addon", "addon", "addon", "addon", "addon", "addon" }
    for i, kind in ipairs(kinds) do say(cf, kind, "n" .. i) end
    check("before", dump(cf),
        "00:01 n1 / 00:02 n2 / 00:03 n3 / 00:04 n4 / 00:05 n5 / 00:06 n6 / 00:07 n7 / 00:08 n8 / 00:09 n9 / "
        .. see(1, 3) .. " / 00:13 n13 / 00:14 n14 / 00:15 n15")
    click("addon:ChatFold:1:t")
    check("said", shared.FoldNow(), "Folded 8 lines.")
    check("after", dump(cf),
        see(3, 2) .. " / 00:03 n3 / " .. see(2, 3, "System") .. " / 00:07 n7 / 00:08 n8 / 00:09 n9 / " .. see(1, 6))
    check("copies match", dump(mirror), dump(cf))
    check("a second time finds nothing", shared.FoldNow(), "Nothing to fold.")
    mirror.buf:Get(1).message = "changed behind our back"
    say(cf, "GUILD", "n15b"); say(cf, "addon", "x1"); say(cf, "addon", "x2")
    mirror.buf:Get(1).message = "changed behind our back"
    check("a copy that does not match is left alone and said so", shared.FoldNow(),
        "Nothing to fold. EllesmereUI's copy of 1 window was not ready; try again in a moment.")
    mirror.buf:Get(1).message = cf.buf:Get(1).message
    mirror.buf:Get(4).message = cf.buf:Get(4).message
    check("copies back in step", dump(mirror), dump(cf))
    check("then it folds", shared.FoldNow(), "Folded 2 lines.")
    for i = 16, 18 do say(cf, "addon", "n" .. i) end
    check("the next lines stay until there are more than the three kept", cf:GetNumMessages(), 12)
    say(cf, "addon", "n19")
    check("then go into the fold above them", cf:Lines()[9], see(4, 3))
    check("copies match afterwards", dump(mirror), dump(cf))

    -- It works with folding switched off, and leaves a scrolled-up window.
    -- The reply to "off" sits between n19 and n20 and splits the run: four
    -- lines make a new fold and the three above the reply join the old one.
    SlashCmdList.CHATFOLD("off"); tick()
    for i = 20, 23 do say(cf, "addon", "n" .. i) end
    cf.offset = 2
    check("scrolled up", shared.FoldNow(), "Nothing to fold. 1 scrolled-up window was left alone.")
    cf.offset = 0
    SlashCmdList.CHATFOLD("now"); tick()
    local lines = cf:Lines()
    check("folded while off, and the slash command says so",
        lines[#lines - 1] .. " / " .. lines[#lines],
        see(5, 4) .. " / 00:26 |cffffb347Chat Fold:|r Folded 7 lines.")
    check("copies still match", dump(mirror), dump(cf))
    check("no errors", #errors, 0)
    local out = {}
    DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) out[#out + 1] = m end }
    SlashCmdList.CHATFOLD("debug")
    check("no fault", out[1]:find("No faults", 1, true) ~= nil, true)
end

-------------------------------------------------------------------------------
--  12. Settings take effect at once; the settings window drives them
-------------------------------------------------------------------------------
do
    local cf = newGame(false)
    for i = 1, 4 do say(cf, "GUILD", "g" .. i) end
    for i = 1, 4 do say(cf, "addon", "a" .. i) end
    check("nothing folded yet", cf:GetNumMessages(), 8)
    check("keep refuses a fraction", shared.SetNumber("keep", 2.5), false)
    check("keep refuses out of range", shared.SetNumber("keep", 0), false)
    shared.SetNumber("keep", 2); tick()
    check("a lower keep folds without a new line", dump(cf), "g1 / g2 / g3 / g4 / " .. see(1, 2) .. " / a3 / a4")
    check("unknown kind refused", shared.SetKind("nonsense", true), false)

    -- A stand-in for the game's widgets: enough for Options.lua to build its
    -- window and for the test to click it.
    local made = {}
    local function widget(kind, template)
        local w = { kind = kind, template = template, scripts = {}, shown = true }
        local methods = {}
        function methods:SetScript(name, fn) self.scripts[name] = fn end
        function methods:CreateFontString() return widget("FontString") end
        function methods:CreateTexture() return widget("Texture") end
        function methods:GetStringWidth() return 40 end
        function methods:SetText(t) self.text = t end
        function methods:GetText() return self.text end
        function methods:SetChecked(v) self.checked = v and true or false end
        function methods:GetChecked() return self.checked end
        function methods:SetValue(v)
            if v ~= self.value then
                self.value = v
                if self.scripts.OnValueChanged then self.scripts.OnValueChanged(self, v) end
            end
        end
        function methods:IsShown() return self.shown end
        function methods:Hide() self.shown = false end
        function methods:Show()
            self.shown = true
            if self.scripts.OnShow then self.scripts.OnShow(self) end
        end
        function methods:Click()
            if self.kind == "CheckButton" then self.checked = not self.checked end
            self.scripts.OnClick(self)
        end
        return setmetatable(w, { __index = function(_, key)
            if methods[key] then return methods[key] end
            if key:find("^Set") or key:find("^Clear") or key:find("^Register") or key:find("^Enable")
                or key:find("^Start") or key:find("^Stop") then
                return function() end
            end
        end })
    end
    function CreateFrame(kind, _, _, template)
        if template == "UISliderTemplate" then error("no such template") end
        local w = widget(kind, template)
        made[#made + 1] = w
        return w
    end
    UIParent, UISpecialFrames, GameFontHighlight = {}, {}, {}
    assert(loadfile("Options.lua"))("ChatFold", shared)

    SlashCmdList.CHATFOLD("")
    local window, checks_, sliders, buttons = made[1], {}, {}, {}
    for _, w in ipairs(made) do
        if w.kind == "CheckButton" then checks_[#checks_ + 1] = w end
        if w.kind == "Slider" then sliders[#sliders + 1] = w end
        if w.template == "UIPanelButtonTemplate" then buttons[#buttons + 1] = w end
    end
    check("window opens", window.shown, true)
    check("Esc closes it", UISpecialFrames[1], "ChatFoldSettings")
    check("one box for folding and one per kind", #checks_, 15)
    check("folding box filled in", checks_[1].checked, true)
    check("system box filled in", checks_[2].checked, true)
    check("guild box filled in", checks_[14].checked, false)
    check("keep slider filled in", sliders[1].value, 2)
    check("page slider filled in", sliders[2].value, 12)

    checks_[14]:Click(); tick()
    check("ticking guild folds guild", ChatFoldDB.kinds.guild, true)
    check("lines above an older fold wait for Fold now", dump(cf), "g1 / g2 / g3 / g4 / " .. see(1, 2) .. " / a3 / a4")
    sliders[1]:SetValue(1); tick()
    check("the slider sets keep", ChatFoldDB.keep, 1)
    check("and the newest run shows it at once", dump(cf), "g1 / g2 / g3 / g4 / " .. see(1, 3) .. " / a4")
    sliders[2]:SetValue(7.2)
    check("the slider sets page to a whole number", ChatFoldDB.page, 7)
    checks_[1]:Click()
    check("the first box switches folding off", ChatFoldDB.enabled, false)
    buttons[1]:Click()
    check("Fold now reports in the window", window.status.text, "Folded 5 lines.")
    check("and folds the lot", dump(cf), see(2, 4, "Guild") .. " / " .. see(1, 4))
    SlashCmdList.CHATFOLD("guild off")
    check("an open window follows the slash command", checks_[14].checked, false)
    SlashCmdList.CHATFOLD("")
    check("/chatfold again closes it", window.shown, false)
    ChatFold_OnAddonCompartmentClick()
    check("the minimap entry opens it", window.shown, true)
    check("the last result is cleared on reopening", window.status.text, "")
    check("no errors", #errors, 0)
end

-------------------------------------------------------------------------------
--  13. A click that cannot be drawn changes nothing; a fold line missing
--      from Ellesmere's copy stops lines joining that fold
-------------------------------------------------------------------------------
do
    local cf, mirror = newGame(true)
    for i = 1, 5 do say(cf, "addon", "a" .. i) end
    local bg = EllesmereUI._chatCFD(cf).bg
    local children = bg.GetChildren
    bg.GetChildren = function() return {} end       -- the panel is there, the copy is not yet
    click("addon:ChatFold:1:t")
    check("no copy, no change", cf:Lines()[1], see(1, 2))
    bg.GetChildren = children
    click("addon:ChatFold:1:t")
    check("the next click opens it", cf:Lines()[1]:find("Hide 2 Addon messages", 1, true) ~= nil, true)
    click("addon:ChatFold:1:t")
    check("copies match", dump(mirror), dump(cf))

    local theirs = mirror.buf:Get(4)
    local text = theirs.message
    theirs.message = "00:00 not the fold line"
    local removes = cf.removes
    say(cf, "addon", "a6")
    check("nothing removed while the copy lacks the fold line", cf.removes, removes)
    theirs.message = text
    say(cf, "addon", "a7")
    check("folds again once it is back", cf:Lines()[1], see(1, 4))
    check("copies match again", dump(mirror), dump(cf))
    check("no errors", #errors, 0)
end

-------------------------------------------------------------------------------
--  14. Fold ids start from the clock
-------------------------------------------------------------------------------
do
    function time() return 1234567890 end
    local cf = newGame(false)
    for i = 1, 5 do say(cf, "addon", "a" .. i) end
    check("id carries the session", cf:Lines()[1], see(567890001, 2))
    click("addon:ChatFold:567890001:t")
    check("and still opens", cf:Lines()[1]:find("Hide 2 Addon messages", 1, true) ~= nil, true)
    function time() return 0 end
end

-------------------------------------------------------------------------------
--  /chatfold debug says why each of the newest lines does or does not fold
-------------------------------------------------------------------------------
do
    local cf, mirror = newGame(true)
    for i, kind in ipairs({ "CHANNEL3", "GUILD", "LOOT", "SAY", "LOOT", "LOOT" }) do say(cf, kind, "m" .. i) end
    cf.buf:Get(2).message = SECRET
    mirror.buf:Get(4).message = "drifted"
    local out = {}
    local real = DEFAULT_CHAT_FRAME
    DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) out[#out + 1] = m end }
    SlashCmdList.CHATFOLD("debug")
    DEFAULT_CHAT_FRAME = real
    local function has(line, text) return out[line] ~= nil and out[line]:find(text, 1, true) ~= nil end
    check("window line counts the passes", has(2, "ChatFrame1: 6 lines, EllesmereUI copy with 6 lines, 6 passes, the last read a run of 2"), true)
    check("newest line folds, with its type", has(3, "6 folds as loot (LOOT 5)"), true)
    check("a secret line is named", has(4, "5 ends a run: its text is secret"), true)
    check("a kind that is off is named", has(5, "4 ends a run: say is switched off (SAY 7)"), true)
    check("a line the copy holds differently is shown", has(6, "3 folds as loot (LOOT 5), the copy reads |cff909090drifted|r"), true)
    check("a line's own codes are shown, not drawn", has(8, "ends a run: channel is switched off (CHANNEL3 6)  |cff90909000:01 m1|r"), true)
    check("the report is kept in the saved settings", #ChatFoldDB.report.lines, #out)
    check("printing it changed no window", cf:GetNumMessages(), 6)
    check("no errors", #errors, 0)
end

-------------------------------------------------------------------------------
--  Chat types are named however ChatTypeInfo is kept
-------------------------------------------------------------------------------
do
    local game = ChatTypeInfo
    local function fiveLoot()
        local cf = newGame(false)
        for i = 1, 5 do say(cf, "LOOT", "l" .. i) end
        return dump(cf)
    end
    check("the game's emptied table still names its types", fiveLoot(), see(1, 2, "Loot") .. " / l3 / l4 / l5")
    -- The kept table out of reach: names this file knows are looked up one by one.
    ChatTypeInfo = setmetatable({}, { __index = typeInfoKept, __metatable = false })
    check("types are named without the kept table", fiveLoot(), see(1, 2, "Loot") .. " / l3 / l4 / l5")
    -- A plain table, as older clients have and as the game's is before it is emptied.
    ChatTypeInfo = typeInfoKept
    check("types are named from a plain table", fiveLoot(), see(1, 2, "Loot") .. " / l3 / l4 / l5")
    ChatTypeInfo = game
end

print(("%d checks, %d failures"):format(checks, failures))
for _, e in ipairs(errors) do print("error handler got: " .. tostring(e)) end
os.exit(failures == 0 and 0 or 1)
