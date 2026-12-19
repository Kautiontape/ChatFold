-------------------------------------------------------------------------------
--  Chat Fold: the settings window
--
--  Opened by /chatfold or from the addon list on the minimap. Everything it
--  changes goes through the functions ChatFold.lua puts on the shared table,
--  the same ones the slash command uses, and takes effect at once.
-------------------------------------------------------------------------------
local _, ns = ...

local WIDTH, HEIGHT = 580, 416
local PAD = 20
local ROW = 24
local SECOND_COLUMN = 320    -- where the right-hand column of kinds starts
local SLIDER_WIDTH = 190

local window

local function Label(parent, font, text)
    local label = parent:CreateFontString(nil, "OVERLAY", font)
    label:SetText(text)
    return label
end

-- A checkbox with a name and, in smaller grey type after it, what it covers.
-- The words click as well as the box.
local function Check(parent, name, detail, onClick)
    local box = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    box:SetSize(ROW, ROW)
    local label = box.Text or box.text or box:CreateFontString(nil, "ARTWORK")
    label:SetFontObject(GameFontHighlight)
    label:ClearAllPoints()
    label:SetPoint("LEFT", box, "RIGHT", 2, 1)
    label:SetText(name)
    local width = label:GetStringWidth() or 0
    if detail and detail ~= "" then
        local more = Label(box, "GameFontDisableSmall", detail)
        more:SetPoint("BOTTOMLEFT", label, "BOTTOMRIGHT", 6, 1)
        width = width + 6 + (more:GetStringWidth() or 0)
    end
    box:SetHitRectInsets(0, -(width + 4), 0, 0)
    box:SetScript("OnClick", function(self)
        onClick(self:GetChecked() and true or false)
    end)
    return box
end

-- A whole-number slider for the "keep" or "page" setting, with its value
-- written to its right.
local function NumberSlider(parent, key, text, y)
    Label(parent, "GameFontHighlight", text):SetPoint("TOPLEFT", PAD + 6, y)

    local ok, slider = pcall(CreateFrame, "Slider", nil, parent, "UISliderTemplate")
    if not ok then
        -- No such template in this client: a bare slider with its own art.
        slider = CreateFrame("Slider", nil, parent)
        slider:SetOrientation("HORIZONTAL")
        slider:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
        local track = slider:CreateTexture(nil, "BACKGROUND")
        track:SetColorTexture(1, 1, 1, 0.18)
        track:SetHeight(4)
        track:SetPoint("LEFT")
        track:SetPoint("RIGHT")
    end
    slider:SetSize(SLIDER_WIDTH, 18)
    slider:SetPoint("TOPLEFT", SECOND_COLUMN, y + 2)
    slider:SetMinMaxValues(ns.LIMITS[key][1], ns.LIMITS[key][2])
    slider:SetValueStep(1)
    slider:SetObeyStepOnDrag(true)

    local value = Label(parent, "GameFontNormal", "")
    value:SetPoint("LEFT", slider, "RIGHT", 10, 0)
    slider:SetScript("OnValueChanged", function(_, v)
        v = math.floor(v + 0.5)
        value:SetText(tostring(v))
        if v ~= ns.Get(key) then ns.SetNumber(key, v) end
    end)
    -- Filling the window in sets the slider, which only calls the script
    -- above when the value is a new one, so the number is written here too.
    slider.Fill = function(self)
        value:SetText(tostring(ns.Get(key)))
        self:SetValue(ns.Get(key))
    end
    return slider
end

local function Refresh()
    local f = window
    f.enabled:SetChecked(ns.Get("enabled"))
    f.keep:Fill()
    f.page:Fill()
    for key, box in pairs(f.kinds) do
        box:SetChecked(ns.GetKind(key))
    end
    local fault = ns.FaultReason()
    if fault then
        f.status:SetText("|cffff6060Folding is off until /reload: " .. fault .. ".|r")
    else
        f.status:SetText(f.said or "")
    end
end

local function Build()
    local f = CreateFrame("Frame", "ChatFoldSettings", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    if f.SetBackdrop then
        f:SetBackdrop({ bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true, tileSize = 32, edgeSize = 32,
            insets = { left = 8, right = 8, top = 8, bottom = 8 } })
    end
    f:SetSize(WIDTH, HEIGHT)
    f:SetPoint("CENTER")
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    table.insert(UISpecialFrames, "ChatFoldSettings")       -- Esc closes it
    CreateFrame("Button", nil, f, "UIPanelCloseButton"):SetPoint("TOPRIGHT", -4, -4)
    Label(f, "GameFontNormalLarge", "Chat Fold"):SetPoint("TOP", 0, -16)

    f.enabled = Check(f, "Fold chat lines as they arrive", nil, ns.SetEnabled)
    f.enabled:SetPoint("TOPLEFT", PAD, -42)
    f.keep = NumberSlider(f, "keep", "Newest lines of a run left showing", -80)
    f.page = NumberSlider(f, "page", "Lines an open fold shows at a time", -108)

    Label(f, "GameFontNormal", "Kinds of message that fold"):SetPoint("TOPLEFT", PAD + 6, -144)
    local rows = math.ceil(#ns.KINDS / 2)
    f.kinds = {}
    for i, kind in ipairs(ns.KINDS) do
        local key, name, detail = kind[1], kind[3], kind[4]
        local box = Check(f, name, detail, function(on) ns.SetKind(key, on) end)
        local column, row = i > rows and 1 or 0, (i - 1) % rows
        box:SetPoint("TOPLEFT", PAD + column * (SECOND_COLUMN - PAD), -164 - row * ROW)
        f.kinds[key] = box
    end

    local y = -164 - rows * ROW - 14
    local now = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    now:SetSize(110, 24)
    now:SetPoint("TOPLEFT", PAD + 4, y)
    now:SetText("Fold now")
    now:SetScript("OnClick", function()
        f.said = ns.FoldNow()
        Refresh()
    end)
    local note = Label(f, "GameFontDisableSmall", "Folds every run in chat now, the newest lines too, and closes open folds.")
    note:SetPoint("LEFT", now, "RIGHT", 10, 0)
    note:SetWidth(WIDTH - PAD - 4 - 110 - 10 - PAD)
    note:SetJustifyH("LEFT")

    f.status = Label(f, "GameFontHighlight", "")
    f.status:SetPoint("TOPLEFT", now, "BOTTOMLEFT", 2, -10)

    f:SetScript("OnShow", function(self)
        self.said = nil
        Refresh()
    end)
    f:Hide()    -- a new frame starts shown; hidden first so that showing it fills it in
    return f
end

function ns.ToggleWindow()
    window = window or Build()
    if window:IsShown() then window:Hide() else window:Show() end
end

-- Called by ChatFold.lua when a setting changes or folding switches itself
-- off, so an open window follows /chatfold commands too.
function ns.OnChanged()
    if window and window:IsShown() then Refresh() end
end

-- The addon list on the minimap (## AddonCompartmentFunc in the .toc).
function ChatFold_OnAddonCompartmentClick()
    ns.ToggleWindow()
end
