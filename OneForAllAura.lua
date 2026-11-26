-- OneForAllAura
-- Addon SEPARE : ne modifie aucun fichier de OneForAll.
-- Le .toc declare "Dependencies: OneForAll" => sans OneForAll, WoW ne charge pas cet addon.
-- Le test ci-dessous est un second garde-fou.
--
-- Comme le "Loot feed" de OneForAll, une icone flotte a cote du personnage puis s'efface :
--   Sorts conditionnels :  "+ [icone]" vert (disponible)  /  "- [icone]" rouge (indisponible)
--   Sorts a delai          :  "+ [icone]" vert quand le sort est de nouveau pret (jamais de "-")
-- Options : Echap > Options > AddOns > OneForAllAura  (ou /oaura)

local function OneForAllLoaded()
    if C_AddOns and C_AddOns.IsAddOnLoaded then
        return C_AddOns.IsAddOnLoaded("OneForAll")
    end
    return IsAddOnLoaded and IsAddOnLoaded("OneForAll")
end
if not OneForAllLoaded() then return end

local PREFIX = "|cff66ccff[OneForAllAura]|r "
local GREEN, RED = "ff33ff33", "ffff3333"
local DURATION, HOLD, DISTANCE = 2.5, 0.8, 50
local SPAWN_GAP, POLL = 0.45, 0.2
local COMMON = "Commun"

---------------------------------------------------------------------------
-- Sorts conditionnels par classe (id = un ID de sort quelconque ; le plus haut
-- rang connu est retrouve par le nom, localise automatiquement).
-- off = true : desactive par defaut (sorts de furtivite).
---------------------------------------------------------------------------
local CLASS_SPELLS = {
    HUNTER  = { { id = 1495 },  { id = 19306 }, { id = 34026 } },
    WARRIOR = { { id = 7384 },  { id = 6572 },  { id = 5308 }, { id = 34428 } },
    ROGUE   = { { id = 14251 }, { id = 8676, off = true }, { id = 703, off = true }, { id = 1833, off = true } },
    PALADIN = { { id = 24275 } },
    DRUID   = { { id = 9005, off = true }, { id = 6785, off = true } },
}

local _, CLASS = UnitClass("player")
local CHAR = (UnitName("player") or "?") .. "-" .. (GetRealmName() or "?")

local DEFAULTS = {
    point = "CENTER", x = 150, y = 40, anchor = nil, dir = 1, iconSize = 24,
    enabled = {}, custom = {},
    cdEnabled = true, cdMin = 5, cdIgnored = {},
}

local G, S, Char          -- G = base, S = profil actif, Char = donnees du personnage
local panelRefresh = function() end
local refreshing = false

---------------------------------------------------------------------------
-- Outils
---------------------------------------------------------------------------
local function DeepCopy(t)
    if type(t) ~= "table" then return t end
    local c = {}
    for k, v in pairs(t) do c[k] = DeepCopy(v) end
    return c
end

local function FillDefaults(p)
    for k, v in pairs(DEFAULTS) do
        if p[k] == nil then p[k] = DeepCopy(v) end
    end
end

local function SpellInfo(x)
    if C_Spell and C_Spell.GetSpellInfo then
        local ok, i = pcall(C_Spell.GetSpellInfo, x)
        if ok and i then return i.name, i.iconID, i.spellID end
        return
    end
    if GetSpellInfo then
        local name, _, icon, _, _, _, sid = GetSpellInfo(x)
        return name, icon, sid
    end
end

local function IsKnown(id)
    if C_SpellBook and C_SpellBook.IsSpellKnown then return C_SpellBook.IsSpellKnown(id) end
    if IsSpellKnown then return IsSpellKnown(id) end
    return false
end

local function IsUsable(id)
    local ok, res = pcall(function()
        local u
        if C_Spell and C_Spell.IsSpellUsable then u = C_Spell.IsSpellUsable(id)
        elseif IsUsableSpell then u = IsUsableSpell(id) end
        return u and true or false
    end)
    return ok and res or false
end

local function CooldownInfo(id)
    local ok, start, dur = pcall(function()
        if C_Spell and C_Spell.GetSpellCooldown then
            local c = C_Spell.GetSpellCooldown(id)
            if c then return c.startTime, c.duration end
        elseif GetSpellCooldown then
            local s, d = GetSpellCooldown(id)
            return s, d
        end
    end)
    if ok then return start, dur end
end

local function BaseCD(id)
    local f = (C_Spell and C_Spell.GetSpellBaseCooldown) or GetSpellBaseCooldown
    if not f then return nil end
    local ok, ms = pcall(f, id)
    if ok and type(ms) == "number" then return ms / 1000 end
end

local function Resolve(base)
    local name, icon = SpellInfo(base)
    if not name then return end
    local _, icon2, sid = SpellInfo(name)
    if sid and IsKnown(sid) then return sid, name, icon2 or icon end
    if IsKnown(base) then return base, name, icon end
end

local function IsEnabled(entry)
    local v = S.enabled[entry.id]
    if v == nil then return not entry.off end
    return v
end

local function Tracked()
    local list = {}
    for _, e in ipairs(CLASS_SPELLS[CLASS] or {}) do
        if IsEnabled(e) then list[#list + 1] = e.id end
    end
    for _, id in ipairs(S.custom) do list[#list + 1] = id end
    return list
end

---------------------------------------------------------------------------
-- Zone d'affichage
---------------------------------------------------------------------------
local anchorFrame = CreateFrame("Frame", "OneForAllAuraAnchor", UIParent)
anchorFrame:SetSize(200, 32)
anchorFrame:SetMovable(true)
anchorFrame:SetClampedToScreen(true)
anchorFrame:RegisterForDrag("LeftButton")

local handle = anchorFrame:CreateTexture(nil, "BACKGROUND")
handle:SetAllPoints()
handle:SetColorTexture(0, 0.6, 1, 0.3)
handle:Hide()
local handleText = anchorFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
handleText:SetPoint("CENTER")
handleText:SetText("OneForAllAura - glisser")
handleText:Hide()

local function ApplyPosition()
    anchorFrame:SetHeight(S.iconSize + 8)
    anchorFrame:ClearAllPoints()
    local a = S.anchor and _G[S.anchor]
    if a and a.GetObjectType then
        anchorFrame:SetPoint("LEFT", a, "CENTER", 0, 0)
    else
        anchorFrame:SetPoint(S.point, UIParent, S.point, S.x, S.y)
    end
end

anchorFrame:SetScript("OnDragStart", function(self) if not G.locked then self:StartMoving() end end)
anchorFrame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local cx, cy = UIParent:GetCenter()
    local x, y = self:GetCenter()
    S.point, S.x, S.y, S.anchor = "CENTER", x - cx, y - cy, nil
    ApplyPosition()
end)

local function SetLocked(lock)
    G.locked = lock and true or false
    anchorFrame:EnableMouse(not G.locked)
    handle:SetShown(not G.locked)
    handleText:SetShown(not G.locked)
    panelRefresh()
end

---------------------------------------------------------------------------
-- Icones flottantes
---------------------------------------------------------------------------
local active, pool, queue = {}, {}, {}
local sinceSpawn = SPAWN_GAP

local function Push(icon, usable)
    local sign, color = "-", RED
    if usable then sign, color = "+", GREEN end
    local s = S.iconSize
    if #queue >= 8 then table.remove(queue, 1) end
    queue[#queue + 1] = ("|c%s%s|r |T%s:%d:%d:0:0:64:64:5:59:5:59|t"):format(color, sign, icon or 134400, s, s)
end

local function Spawn(text)
    local fs = table.remove(pool)
    if not fs then
        fs = anchorFrame:CreateFontString(nil, "OVERLAY")
        fs:SetJustifyH("LEFT")
    end
    fs:SetFont(STANDARD_TEXT_FONT, math.max(10, S.iconSize), "OUTLINE")
    fs:SetText(text)
    fs:SetAlpha(1)
    fs:ClearAllPoints()
    fs:SetPoint("LEFT", anchorFrame, "LEFT", 0, 0)
    fs:Show()
    active[#active + 1] = { fs = fs, age = 0 }
end

local function Animate(dt)
    for i = #active, 1, -1 do
        local e = active[i]
        e.age = e.age + dt
        if e.age >= DURATION then
            e.fs:Hide()
            pool[#pool + 1] = e.fs
            table.remove(active, i)
        else
            local alpha = 1
            if e.age > HOLD then alpha = 1 - (e.age - HOLD) / (DURATION - HOLD) end
            e.fs:SetAlpha(alpha)
            e.fs:ClearAllPoints()
            e.fs:SetPoint("LEFT", anchorFrame, "LEFT", 0, S.dir * DISTANCE * (e.age / DURATION))
        end
    end
end

local function DemoIcon()
    local base = (CLASS_SPELLS[CLASS] and CLASS_SPELLS[CLASS][1] and CLASS_SPELLS[CLASS][1].id) or 1495
    local _, icon = SpellInfo(base)
    return icon
end

local function PushDemo()
    local icon = DemoIcon()
    Push(icon, true)
    Push(icon, false)
end

---------------------------------------------------------------------------
-- Sorts conditionnels : + / -
---------------------------------------------------------------------------
local last = {}

local function Check()
    for _, base in ipairs(Tracked()) do
        local id, _, icon = Resolve(base)
        if id then
            local ok = IsUsable(id)
            local prev = last[base]
            if prev ~= nil and prev ~= ok then Push(icon, ok) end
            last[base] = ok
        else
            last[base] = nil
        end
    end
end

---------------------------------------------------------------------------
-- Sorts a delai de recuperation : "+" uniquement quand le sort est pret
---------------------------------------------------------------------------
local cdSpells = {}     -- [nom] = { id, icon }
local cdState = {}      -- [nom] = true tant que le sort est en recuperation
local condNames = {}    -- noms deja geres par les sorts conditionnels
local scanDirty = true
local RebuildCdList = function() end

local function ForEachSpell(fn)
    if C_SpellBook and C_SpellBook.GetNumSpellBookSkillLines then
        local bank = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player
        for line = 1, C_SpellBook.GetNumSpellBookSkillLines() do
            local info = C_SpellBook.GetSpellBookSkillLineInfo(line)
            if info then
                for i = info.itemIndexOffset + 1, info.itemIndexOffset + info.numSpellBookItems do
                    local item = C_SpellBook.GetSpellBookItemInfo(i, bank)
                    if item and item.spellID and not item.isPassive then fn(item.spellID) end
                end
            end
        end
    elseif GetNumSpellTabs then
        for tab = 1, GetNumSpellTabs() do
            local _, _, offset, num = GetSpellTabInfo(tab)
            for i = offset + 1, offset + num do
                local kind, id = GetSpellBookItemInfo(i, "spell")
                if kind == "SPELL" and id then fn(id) end
            end
        end
    end
end

local function Scan()
    scanDirty = false
    wipe(condNames)
    for _, e in ipairs(CLASS_SPELLS[CLASS] or {}) do
        local n = SpellInfo(e.id)
        if n then condNames[n] = true end
    end
    for _, id in ipairs(S.custom) do
        local n = SpellInfo(id)
        if n then condNames[n] = true end
    end

    local found = {}
    local function add(id)
        local name, icon = SpellInfo(id)
        if not name or condNames[name] or found[name] then return end
        local _, icon2, sid = SpellInfo(name)
        found[name] = { id = sid or id, icon = icon2 or icon }
    end
    pcall(ForEachSpell, function(id)
        local cd = BaseCD(id)
        if cd and cd >= 2 then add(id) end
    end)
    for id in pairs(Char.learned) do add(id) end
    cdSpells = found
    RebuildCdList()
end

local function CheckCooldowns()
    if not S.cdEnabled then return end
    for name, sp in pairs(cdSpells) do
        if not S.cdIgnored[name] then
            local start, dur = CooldownInfo(sp.id)
            local ok, onCD = pcall(function()
                return (start and dur and start > 0 and dur >= S.cdMin
                        and (start + dur - GetTime()) > 0.05) and true or false
            end)
            if ok then
                if cdState[name] and not onCD then Push(sp.icon, true) end
                cdState[name] = onCD or nil
            end
        end
    end
end

---------------------------------------------------------------------------
-- Profils
---------------------------------------------------------------------------
local function ProfileNames()
    local t = {}
    for n in pairs(G.profiles) do t[#t + 1] = n end
    table.sort(t)
    return t
end

local function SwitchProfile(name)
    if not G.profiles[name] then return end
    Char.profile = name
    S = G.profiles[name]
    FillDefaults(S)
    wipe(last); wipe(cdState)
    ApplyPosition()
    scanDirty = true
    panelRefresh()
end

local function ValidName(n)
    if n == "" then return false, "Entrez un nom de profil." end
    if #n > 30 then return false, "Nom trop long (30 caracteres max)." end
    if G.profiles[n] then return false, "Ce profil existe deja." end
    return true
end

local function Trim(s) return (s or ""):match("^%s*(.-)%s*$") end

local function CopyProfile(n)
    local ok, err = ValidName(n)
    if not ok then print(PREFIX .. err) return false end
    G.profiles[n] = DeepCopy(S)
    SwitchProfile(n)
    print(PREFIX .. "Profil copie : " .. n)
    return true
end

local function RenameProfile(n)
    local ok, err = ValidName(n)
    if not ok then print(PREFIX .. err) return false end
    local old = Char.profile
    G.profiles[n] = G.profiles[old]
    G.profiles[old] = nil
    for _, c in pairs(G.chars) do
        if c.profile == old then c.profile = n end
    end
    S = G.profiles[n]
    panelRefresh()
    print(PREFIX .. "Profil renomme : " .. old .. " -> " .. n)
    return true
end

local function DeleteProfile(name)
    local names = ProfileNames()
    if #names <= 1 then print(PREFIX .. "Impossible de supprimer le dernier profil.") return end
    G.profiles[name] = nil
    local fallback = (name ~= COMMON and G.profiles[COMMON]) and COMMON or nil
    if not fallback then
        for _, n in ipairs(names) do if n ~= name then fallback = n break end end
    end
    for _, c in pairs(G.chars) do
        if c.profile == name then c.profile = fallback end
    end
    SwitchProfile(Char.profile)
    print(PREFIX .. "Profil supprime : " .. name)
end

local function CycleProfile(d)
    local names = ProfileNames()
    local idx = 1
    for i, n in ipairs(names) do if n == Char.profile then idx = i end end
    idx = ((idx - 1 + d) % #names) + 1
    SwitchProfile(names[idx])
end

local function UseShared()
    if not G.profiles[COMMON] then G.profiles[COMMON] = DeepCopy(S) end
    SwitchProfile(COMMON)
end

local function UseOwn()
    if not G.profiles[CHAR] then G.profiles[CHAR] = DeepCopy(S) end
    SwitchProfile(CHAR)
end

StaticPopupDialogs["ONEFORALLAURA_DELETE"] = {
    text = "Supprimer le profil \"%s\" ?",
    button1 = YES, button2 = NO,
    OnAccept = function(_, data) DeleteProfile(data) end,
    timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
}

---------------------------------------------------------------------------
-- Interface d'options
---------------------------------------------------------------------------
local panel, category, content

local function BuildPanel()
    panel = CreateFrame("Frame", "OneForAllAuraPanel")
    panel.name = "OneForAllAura"

    local scroll = CreateFrame("ScrollFrame", "OneForAllAuraScroll", panel, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 0, -4)
    scroll:SetPoint("BOTTOMRIGHT", -28, 4)
    content = CreateFrame("Frame", nil, scroll)
    content:SetSize(560, 1400)
    scroll:SetScrollChild(content)
    scroll:SetScript("OnSizeChanged", function(_, w) if w and w > 0 then content:SetWidth(w) end end)

    local function Label(text, x, y, tpl)
        local fs = content:CreateFontString(nil, "ARTWORK", tpl or "GameFontNormal")
        fs:SetPoint("TOPLEFT", x, y)
        fs:SetText(text)
        return fs
    end
    local function Check(text, x, y, onClick)
        local cb = CreateFrame("CheckButton", nil, content, "UICheckButtonTemplate")
        cb:SetPoint("TOPLEFT", x, y)
        local t = cb:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
        t:SetPoint("LEFT", cb, "RIGHT", 4, 0)
        t:SetText(text)
        cb:SetScript("OnClick", function(self) onClick(self:GetChecked() and true or false) end)
        return cb
    end
    local function Button(text, w, x, y, onClick)
        local b = CreateFrame("Button", nil, content, "UIPanelButtonTemplate")
        b:SetSize(w, 22)
        b:SetPoint("TOPLEFT", x, y)
        b:SetText(text)
        b:SetScript("OnClick", onClick)
        return b
    end
    local function Slider(x, y, w, lo, hi, onChange)
        local s = CreateFrame("Slider", nil, content)
        s:SetOrientation("HORIZONTAL")
        s:SetSize(w, 16)
        s:SetPoint("TOPLEFT", x, y)
        s:SetMinMaxValues(lo, hi)
        s:SetValueStep(1)
        if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end
        s:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
        local track = s:CreateTexture(nil, "BACKGROUND")
        track:SetPoint("LEFT"); track:SetPoint("RIGHT"); track:SetHeight(4)
        track:SetColorTexture(0.4, 0.4, 0.4, 0.8)
        local txt = content:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
        txt:SetPoint("LEFT", s, "RIGHT", 10, 0)
        s:SetScript("OnValueChanged", function(_, v)
            v = math.floor(v + 0.5)
            txt:SetText(v)
            if not refreshing then onChange(v) end
        end)
        return s, txt
    end

    local y = -14
    Label("OneForAllAura", 16, y, "GameFontNormalLarge"); y = y - 24
    Label("Icones flottantes : + vert = disponible, - rouge = indisponible (sorts a delai : + uniquement).", 16, y, "GameFontHighlightSmall")
    y = y - 34

    -- ===== Profils =====
    Label("Profil", 16, y); y = y - 26
    local profName = content:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    profName:SetPoint("TOPLEFT", 60, y - 5)
    profName:SetWidth(200); profName:SetJustifyH("CENTER")
    Button("<", 30, 24, y, function() CycleProfile(-1) end)
    Button(">", 30, 268, y, function() CycleProfile(1) end)
    y = y - 30
    local cbCommon = Check("Un profil commun a tous les personnages", 16, y, function() UseShared() end); y = y - 26
    local cbOwn = Check("Un profil propre a ce personnage", 16, y, function() UseOwn() end); y = y - 34
    Label("Nom :", 20, y - 3, "GameFontHighlightSmall")
    local nameBox = CreateFrame("EditBox", nil, content, "InputBoxTemplate")
    nameBox:SetSize(170, 20)
    nameBox:SetPoint("TOPLEFT", 66, y)
    nameBox:SetAutoFocus(false)
    nameBox:SetMaxLetters(30)
    nameBox:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    nameBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    y = y - 28
    Button("Copier", 90, 20, y, function()
        if CopyProfile(Trim(nameBox:GetText())) then nameBox:SetText("") end
    end)
    Button("Renommer", 90, 116, y, function()
        if RenameProfile(Trim(nameBox:GetText())) then nameBox:SetText("") end
    end)
    Button("Supprimer", 90, 212, y, function()
        StaticPopup_Show("ONEFORALLAURA_DELETE", Char.profile, nil, Char.profile)
    end)
    y = y - 22
    Label("Copier = nouveau profil (copie du profil actif) ; Renommer = renomme le profil actif.", 20, y, "GameFontDisableSmall")
    y = y - 36

    -- ===== Position =====
    Label("Position", 16, y); y = y - 22
    local cbLock = Check("Verrouiller la position (decochez pour deplacer la zone a la souris)", 16, y, function(v) SetLocked(v) end)
    y = y - 34
    Button("Tester", 80, 24, y, function() PushDemo() end)
    Button("Reinitialiser", 110, 112, y, function()
        S.point, S.x, S.y, S.anchor = DEFAULTS.point, DEFAULTS.x, DEFAULTS.y, nil
        ApplyPosition()
    end)
    y = y - 40

    -- ===== Sens =====
    Label("Sens du deplacement", 16, y); y = y - 22
    local cbUp = Check("Vers le haut", 16, y, function() S.dir = 1; panelRefresh() end)
    local cbDown = Check("Vers le bas", 160, y, function() S.dir = -1; panelRefresh() end)
    y = y - 40

    -- ===== Taille des icones =====
    Label("Taille des icones", 16, y); y = y - 24
    local preview = content:CreateFontString(nil, "ARTWORK")
    local sizeSlider, sizeText
    local function UpdatePreview()
        local s = S.iconSize
        preview:SetFont(STANDARD_TEXT_FONT, math.max(10, s), "OUTLINE")
        local icon = DemoIcon() or 134400
        preview:SetText(("|cff33ff33+|r |T%s:%d:%d:0:0:64:64:5:59:5:59|t    |cffff3333-|r |T%s:%d:%d:0:0:64:64:5:59:5:59|t")
            :format(icon, s, s, icon, s, s))
    end
    sizeSlider, sizeText = Slider(24, y, 250, 12, 64, function(v)
        S.iconSize = v
        anchorFrame:SetHeight(v + 8)
        UpdatePreview()
    end)
    y = y - 22
    preview:SetPoint("TOPLEFT", 24, y)
    y = y - 76

    -- ===== Sorts conditionnels =====
    Label("Sorts conditionnels (" .. tostring(UnitClass("player") or CLASS) .. ")", 16, y); y = y - 22
    local spellChecks = {}
    for _, entry in ipairs(CLASS_SPELLS[CLASS] or {}) do
        local name, icon = SpellInfo(entry.id)
        if name then
            local text = (icon and ("|T" .. icon .. ":16|t ") or "") .. name .. (entry.off and "  (furtif, desactive par defaut)" or "")
            local cb = Check(text, 16, y, function(v) S.enabled[entry.id] = v end)
            spellChecks[#spellChecks + 1] = { cb = cb, entry = entry }
            y = y - 24
        end
    end
    if #spellChecks == 0 then
        Label("Aucun sort conditionnel connu pour cette classe. Ajoutez-en avec /oaura add <spellID>.", 16, y, "GameFontHighlightSmall")
        y = y - 20
    end
    y = y - 20

    -- ===== Sorts a delai =====
    Label("Sorts a delai de recuperation", 16, y); y = y - 22
    local cbCd = Check("Afficher un + quand un sort est de nouveau pret", 16, y, function(v) S.cdEnabled = v end)
    y = y - 34
    Label("Delai minimum (secondes) :", 20, y - 1, "GameFontHighlightSmall"); y = y - 20
    local cdSlider, cdText = Slider(24, y, 250, 2, 60, function(v) S.cdMin = v end)
    y = y - 32
    Label("Decochez un sort pour l'ignorer :", 20, y, "GameFontHighlightSmall"); y = y - 24

    local cdListY = y
    local cdRows = {}
    local emptyText = Label("Aucun sort a delai detecte pour l'instant (lancez-en un pour qu'il soit detecte).", 20, cdListY, "GameFontDisableSmall")

    RebuildCdList = function()
        if not content or not S then return end
        local names = {}
        for n in pairs(cdSpells) do names[#names + 1] = n end
        table.sort(names)
        emptyText:SetShown(#names == 0)
        for i, name in ipairs(names) do
            local row = cdRows[i]
            if not row then
                row = CreateFrame("CheckButton", nil, content, "UICheckButtonTemplate")
                row.text = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
                row.text:SetPoint("LEFT", row, "RIGHT", 4, 0)
                row:SetScript("OnClick", function(self)
                    if self:GetChecked() then S.cdIgnored[self.spellName] = nil
                    else S.cdIgnored[self.spellName] = true end
                end)
                cdRows[i] = row
            end
            row.spellName = name
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", 16, cdListY - (i - 1) * 24)
            row.text:SetText(("|T%s:16|t %s"):format(cdSpells[name].icon or 134400, name))
            row:SetChecked(not S.cdIgnored[name])
            row:Show()
        end
        for i = #names + 1, #cdRows do cdRows[i]:Hide() end
        content:SetHeight(math.abs(cdListY) + math.max(1, #names) * 24 + 40)
    end

    panelRefresh = function()
        if not S or not content then return end
        refreshing = true
        profName:SetText(Char.profile)
        cbCommon:SetChecked(Char.profile == COMMON)
        cbOwn:SetChecked(Char.profile == CHAR)
        cbLock:SetChecked(G.locked)
        cbUp:SetChecked(S.dir == 1)
        cbDown:SetChecked(S.dir == -1)
        sizeSlider:SetValue(S.iconSize); sizeText:SetText(S.iconSize)
        UpdatePreview()
        for _, s in ipairs(spellChecks) do s.cb:SetChecked(IsEnabled(s.entry)) end
        cbCd:SetChecked(S.cdEnabled)
        cdSlider:SetValue(S.cdMin); cdText:SetText(S.cdMin)
        RebuildCdList()
        refreshing = false
    end
    panel:SetScript("OnShow", function() scanDirty = true; panelRefresh() end)
    panel.refresh = panelRefresh

    if Settings and Settings.RegisterCanvasLayoutCategory then
        category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
        Settings.RegisterAddOnCategory(category)
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(panel)
    end
end

local function OpenOptions()
    if Settings and Settings.OpenToCategory and category then
        local ok = pcall(Settings.OpenToCategory, category:GetID())
        if not ok then pcall(Settings.OpenToCategory, category) end
    elseif InterfaceOptionsFrame_OpenToCategory and panel then
        InterfaceOptionsFrame_OpenToCategory(panel)
        InterfaceOptionsFrame_OpenToCategory(panel)
    end
end

---------------------------------------------------------------------------
-- Initialisation de la base (+ migration depuis l'ancienne version)
---------------------------------------------------------------------------
local function InitDB()
    OneForAllAuraDB = OneForAllAuraDB or {}
    G = OneForAllAuraDB
    if not G.profiles then
        local p = {}
        for _, k in ipairs({ "point", "x", "y", "anchor", "dir", "enabled", "custom" }) do
            if G[k] ~= nil then p[k] = G[k]; G[k] = nil end
        end
        G.font, G.size = nil, nil
        G.profiles = { [COMMON] = p }
    end
    if next(G.profiles) == nil then G.profiles[COMMON] = {} end
    G.chars = G.chars or {}
    G.chars[CHAR] = G.chars[CHAR] or {}
    Char = G.chars[CHAR]
    Char.learned = Char.learned or {}
    if G.locked == nil then G.locked = true end
    if not (Char.profile and G.profiles[Char.profile]) then
        Char.profile = G.profiles[COMMON] and COMMON or next(G.profiles)
    end
    S = G.profiles[Char.profile]
    FillDefaults(S)
end

---------------------------------------------------------------------------
-- Boucle + evenements
---------------------------------------------------------------------------
local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")

local acc, scanTimer = 0, 0
ev:SetScript("OnUpdate", function(_, dt)
    if not S then return end
    acc = acc + dt
    if acc >= POLL then acc = 0; Check(); CheckCooldowns() end

    if scanDirty then
        scanTimer = scanTimer + dt
        if scanTimer >= 1 then scanTimer = 0; Scan() end
    end

    sinceSpawn = sinceSpawn + dt
    if #queue > 0 and sinceSpawn >= SPAWN_GAP then
        sinceSpawn = 0
        Spawn(table.remove(queue, 1))
    end
    Animate(dt)
end)

ev:SetScript("OnEvent", function(_, event, ...)
    if event == "PLAYER_LOGIN" then
        InitDB()
        SetLocked(G.locked)
        ApplyPosition()
        BuildPanel()
        panelRefresh()
        for _, e in ipairs({ "SPELL_UPDATE_USABLE", "ACTIONBAR_UPDATE_USABLE", "SPELL_UPDATE_COOLDOWN" }) do
            pcall(ev.RegisterEvent, ev, e)
        end
        pcall(ev.RegisterEvent, ev, "SPELLS_CHANGED")
        pcall(ev.RegisterUnitEvent, ev, "UNIT_SPELLCAST_SUCCEEDED", "player")
        return
    end
    if not S then return end
    if event == "SPELLS_CHANGED" then
        scanDirty = true
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        -- Decouverte de secours : un sort lance qui a un delai est ajoute a la liste
        local _, _, spellID = ...
        if type(spellID) == "number" and not Char.learned[spellID] and C_Timer then
            C_Timer.After(0.3, function()
                local start, dur = CooldownInfo(spellID)
                pcall(function()
                    if start and dur and start > 0 and dur >= 2 then
                        Char.learned[spellID] = true
                        scanDirty = true
                    end
                end)
            end)
        end
    else
        Check(); CheckCooldowns()
    end
end)

---------------------------------------------------------------------------
-- Commandes : /oaura
---------------------------------------------------------------------------
local function FindFrames()
    local n = 0
    for k, v in pairs(_G) do
        if type(k) == "string" and type(v) == "table" and v.GetObjectType and not k:find("^OneForAllAura") then
            local l = k:lower()
            if l:find("loot") and (l:find("ofa") or l:find("oneforall") or l:find("feed") or l:find("float")) then
                print(PREFIX .. k); n = n + 1
                if n >= 20 then break end
            end
        end
    end
    if n == 0 then print(PREFIX .. "Aucune frame trouvee.") end
end

SLASH_ONEFORALLAURA1 = "/oaura"
SLASH_ONEFORALLAURA2 = "/ofaura"
SlashCmdList["ONEFORALLAURA"] = function(msg)
    if not S then return end
    local cmd, arg = (msg or ""):match("^(%S*)%s*(.-)$")
    cmd = cmd:lower()
    if cmd == "" or cmd == "options" then
        OpenOptions()
    elseif cmd == "unlock" then
        SetLocked(false); print(PREFIX .. "Deverrouille : deplacez la zone, puis /oaura lock.")
    elseif cmd == "lock" then
        SetLocked(true); print(PREFIX .. "Verrouille.")
    elseif cmd == "test" then
        PushDemo()
    elseif cmd == "profile" then
        if G.profiles[arg] then SwitchProfile(arg); print(PREFIX .. "Profil : " .. arg)
        else print(PREFIX .. "Profils : " .. table.concat(ProfileNames(), ", ")) end
    elseif cmd == "find" then
        FindFrames()
    elseif cmd == "anchor" then
        if arg == "" then S.anchor = nil; print(PREFIX .. "Ancrage retire.")
        elseif _G[arg] and _G[arg].GetObjectType then S.anchor = arg; print(PREFIX .. "Ancre sur : " .. arg)
        else print(PREFIX .. "Frame introuvable : " .. arg) end
        ApplyPosition()
    elseif cmd == "add" then
        local id = tonumber(arg)
        if id and SpellInfo(id) then
            table.insert(S.custom, id); scanDirty = true
            print(PREFIX .. "Ajoute : " .. SpellInfo(id))
        else
            print(PREFIX .. "Usage : /oaura add <spellID>")
        end
    elseif cmd == "remove" then
        local id = tonumber(arg)
        for i = #S.custom, 1, -1 do if S.custom[i] == id then table.remove(S.custom, i) end end
        scanDirty = true
        print(PREFIX .. "Retire : " .. tostring(id))
    else
        print(PREFIX .. "/oaura (options) | unlock | lock | test | profile <nom> | anchor <Frame> | find | add <id> | remove <id>")
    end
end
