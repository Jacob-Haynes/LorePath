-- LorePath window: zone list on the left, the selected zone's storylines drawn as
-- quest graphs on the right. Click a quest for its details (Detail.lua); Ctrl+click
-- sets a waypoint where it starts.

local addonName, ns = ...

BINDING_HEADER_LOREPATH = "LorePath"
BINDING_NAME_LOREPATH_TOGGLE = "Open / close LorePath"

local S = ns.STATUS

-- Quest boxes are tinted by status (Attune style); the quest name is coloured by
-- difficulty, the same way your quest log colours it.
local STATUS_STYLE = {
    [S.DONE]      = { bg = { 0.20, 0.36, 0.15 }, border = { 0.42, 0.66, 0.30 }, text = { 1, 1, 1 } },
    [S.ACTIVE]    = { bg = { 0.42, 0.33, 0.07 }, border = { 0.90, 0.72, 0.22 }, text = { 1, 1, 1 } },
    [S.AVAILABLE] = { bg = { 0.12, 0.12, 0.12 }, border = { 0.45, 0.45, 0.45 } }, -- text: difficulty colour
    [S.LEVEL]     = { bg = { 0.10, 0.10, 0.10 }, border = { 0.32, 0.32, 0.32 } },             -- text: difficulty colour
    [S.BLOCKED]   = { bg = { 0.08, 0.08, 0.08 }, border = { 0.26, 0.26, 0.26 }, text = { 0.55, 0.55, 0.55 } },
    [S.MISSED]    = { bg = { 0.06, 0.06, 0.06 }, border = { 0.18, 0.18, 0.18 }, text = { 0.40, 0.40, 0.40 } },
    [S.REPEATABLE] = { bg = { 0.07, 0.14, 0.26 }, border = { 0.35, 0.65, 1.00 } }, -- text: difficulty colour
}

-- WoW's daily/repeatable quest blue, for the "!" marker and the border.
local REPEATABLE_BLUE = { 0.35, 0.65, 1.00 }
-- A repeatable quest you can't take yet keeps its locked look, with a dim blue border.
local REPEATABLE_LOCKED_BORDER = { 0.20, 0.36, 0.55 }

local STATUS_TEXT = {
    [S.DONE]      = "Completed",
    [S.ACTIVE]    = "In your quest log",
    [S.AVAILABLE] = "Available now",
    [S.LEVEL]     = "Your level is too low",
    [S.BLOCKED]   = "Needs an earlier quest",
    [S.MISSED]    = "Skipped (you went past this breadcrumb)",
    [S.REPEATABLE] = "Repeatable: you can take it again and again",
}

-- Second line of a quest box.
local STATUS_SHORT = {
    [S.DONE]      = "Completed",
    [S.ACTIVE]    = "In quest log",
    [S.AVAILABLE] = "Available",
    [S.LEVEL]     = "Too high level",
    [S.BLOCKED]   = "Locked",
    [S.MISSED]    = "Skipped",
    [S.REPEATABLE] = "Repeatable",
}

-- Small marker drawn on the corner of a quest's icon.
local STATUS_MARK = {
    [S.DONE]      = "Interface\\RaidFrame\\ReadyCheck-Ready",
    [S.ACTIVE]    = "Interface\\GossipFrame\\ActiveQuestIcon",
    [S.AVAILABLE] = "Interface\\GossipFrame\\AvailableQuestIcon",
    [S.BLOCKED]   = "Interface\\LFGFrame\\UI-LFG-ICON-LOCK",
    [S.MISSED]    = "Interface\\RaidFrame\\ReadyCheck-NotReady",
}

local LEGEND_ORDER = { S.DONE, S.ACTIVE, S.AVAILABLE, S.REPEATABLE, S.LEVEL, S.BLOCKED }

-- WoW's quest difficulty colours (QuestDifficultyColors in Blizzard's UI code).
local DIFFICULTY = {
    impossible    = { 1.00, 0.10, 0.10 },
    verydifficult = { 1.00, 0.50, 0.25 },
    difficult     = { 1.00, 0.82, 0.00 },
    standard      = { 0.25, 0.75, 0.25 },
    trivial       = { 0.50, 0.50, 0.50 },
}

local QUEST_ICON = "Interface\\Icons\\INV_Misc_Note_01"
local BREADCRUMB_ICON = "Interface\\Icons\\INV_Letter_15"
local ROCK = "Interface\\FrameGeneral\\UI-Background-Rock"
local PLUS = "Interface\\Buttons\\UI-PlusButton-Up"
local MINUS = "Interface\\Buttons\\UI-MinusButton-Up"

-- 1140 wide leaves the graph room for four quests side by side before a long
-- storyline wraps (four need 874 of its 888).
local FRAME_W, FRAME_H = 1140, 660
local LIST_W = 220
local NODE_W, NODE_H = 186, 36
local COL_GAP, ROW_GAP = 34, 10
local PAD = 14
local HEADER_H = 26
local SECTION_GAP = 18

local frame
local history = {} -- where you were before each jump to a quest: { zone, v, h }
local HISTORY_MAX = 20

local function UpdateBackButton()
    if frame and frame.backButton then
        frame.backButton:SetShown(#history > 0)
    end
end

local function ClearHistory()
    wipe(history)
    UpdateBackButton()
end
local selectedZone
local zoneRows = {}
local searchText = "" -- while not empty, the zone list shows quest search results
local renderedKeys = {}
local pools = { nodes = {}, lines = {}, sections = {}, texts = {}, sources = {} }
local used = { nodes = 0, lines = 0, sections = 0, texts = 0, sources = 0 }

-- ============================================================================
-- Small helpers
-- ============================================================================

local function ItemText(itemID)
    local name = C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(itemID)
    if not name then
        if C_Item and C_Item.RequestLoadItemDataByID then
            C_Item.RequestLoadItemDataByID(itemID)
        end
        return "Item #" .. itemID
    end
    local quality = C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(itemID)
    local color = quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
    if color and color.hex then
        return color.hex .. name .. "|r"
    end
    return name
end

local function NameList(ids)
    local names = {}
    for _, id in ipairs(ids) do
        table.insert(names, ns.GetQuestNameOrID(id))
    end
    return table.concat(names, ", ")
end

-- The level below which quests turn grey (Classic's formula).
local function GrayLevel(level)
    if level <= 5 then
        return 0
    elseif level <= 39 then
        return level - math.floor(level / 10) - 5
    end
    return level - math.floor(level / 5) - 1
end

-- Colour for a quest of this level, matching the quest log.
local function LevelRangeText(low, high)
    return low == high and tostring(low) or (low .. "-" .. high)
end

local function DifficultyColor(questLevel)
    local level = UnitLevel("player") or 1
    local diff = questLevel - level
    if diff >= 5 then
        return DIFFICULTY.impossible
    elseif diff >= 3 then
        return DIFFICULTY.verydifficult
    elseif diff >= -2 then
        return DIFFICULTY.difficult
    elseif questLevel > GrayLevel(level) then
        return DIFFICULTY.standard
    end
    return DIFFICULTY.trivial
end

local function Hex(c)
    return string.format("|cff%02x%02x%02x", math.floor(c[1] * 255 + 0.5), math.floor(c[2] * 255 + 0.5), math.floor(c[3] * 255 + 0.5))
end

-- Quests picked up inside a dungeon or raid show its entrance portal, the
-- swirl the map uses (an atlas on newer clients; a portal icon otherwise).
local PORTAL_ATLAS = { dungeon = "Dungeon", raid = "Raid" }
local PORTAL_ICON = "Interface\\Icons\\Spell_Arcane_PortalUnderCity"

-- The icon of the item that starts a quest (a dropped note, say), or nil.
local function StartItemIcon(q)
    if not q.si then
        return nil
    end
    local getIcon = (C_Item and C_Item.GetItemIconByID) or GetItemIcon
    if type(getIcon) == "function" then
        local ok, icon = pcall(getIcon, q.si)
        if ok and icon then
            return icon
        end
    end
    return nil
end

-- Icon for a quest box, most telling first: a portal for quests picked up
-- inside a dungeon or raid, your class icon for class quests, the profession's
-- icon for profession quests, the icon of the item that starts it, a letter
-- for breadcrumbs, and a scroll for everything else.
local function QuestIcon(q)
    if q.di then
        return PORTAL_ICON
    end
    if q.cl then
        local _, token = UnitClass("player")
        if token then
            return "Interface\\Icons\\ClassIcon_" .. token:sub(1, 1) .. token:sub(2):lower()
        end
    end
    if q.sk then
        return ns.ProfessionIcon(ns.ProfessionOf(q))
    end
    local itemIcon = StartItemIcon(q)
    if itemIcon then
        return itemIcon
    end
    if q.bc then
        return BREADCRUMB_ICON
    end
    return QUEST_ICON
end

-- Puts a quest's icon on a texture, using the map's portal art for quests
-- picked up inside an instance when the client has it.
local function SetQuestIcon(tex, q)
    local atlas = q.di and PORTAL_ATLAS[ns.GetInstanceKind(q.di) or ""]
    if atlas and C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(atlas) then
        tex:SetAtlas(atlas)
        return
    end
    tex:SetTexture(QuestIcon(q))
    tex:SetTexCoord(0.08, 0.92, 0.08, 0.92) -- trim the icon border (an atlas resets this)
end

-- Zone list icons (issue #15). Zones and most instances use AllTheThings' icon
-- for them (ns.ZoneIcons, ns.InstanceInfo[].ic); the rest fall back to a hand
-- pick, then their continent's icon, then a generic one.
local GENERIC_ICON = {
    map = "Interface\\Icons\\INV_Misc_Map_01",
    dungeon = "Interface\\Icons\\INV_Misc_Key_03",
    raid = "Interface\\Icons\\INV_Misc_Head_Dragon_01",
    battleground = "Interface\\Icons\\INV_BannerPVP_02",
}
-- Zones whose ATT icon is ATT's own texture, which LorePath doesn't ship.
local ZONE_ICON_OVERRIDES = {
    [2521] = "Interface\\Icons\\Spell_Nature_Cyclone", -- Zephras Isle, an island in the sky
}

local function ZoneIcon(zoneID)
    local att = ns.GetAttunement(zoneID)
    if zoneID == "class" then
        local _, token = UnitClass("player")
        return token and ("Interface\\Icons\\ClassIcon_" .. token:sub(1, 1) .. token:sub(2):lower()) or GENERIC_ICON.map
    elseif att then
        return ZoneIcon(att.instance) -- its dungeon's or raid's icon
    elseif ns.IsSpecialPage(zoneID) then
        return ns.ProfessionIcon(tonumber(string.match(zoneID, "%d+")))
    end
    local icon = ZONE_ICON_OVERRIDES[zoneID] or (ns.ZoneIcons and ns.ZoneIcons[zoneID])
    if icon then
        return icon
    end
    local kind = ns.GetInstanceKind(zoneID)
    if kind then
        local info = ns.InstanceInfo and ns.InstanceInfo[zoneID]
        return info and info.ic or GENERIC_ICON[kind] or GENERIC_ICON.dungeon
    end
    local continent = ns.ZoneContinents and ns.ZoneContinents[zoneID]
    if continent and continent ~= 0 and continent ~= zoneID and ns.ZoneIcons and ns.ZoneIcons[continent] then
        return ns.ZoneIcons[continent]
    end
    return GENERIC_ICON.map
end

-- Icon for a zone list heading: the continent's, or Dungeons / Raids.
local function HeadingIcon(group)
    if group.icon then
        return group.icon
    end
    if group.kind then
        return GENERIC_ICON[group.kind] or GENERIC_ICON.dungeon
    end
    return group.continentID and ns.ZoneIcons and ns.ZoneIcons[group.continentID] or GENERIC_ICON.map
end

-- 1px border made of four textures, so it works without BackdropTemplate.
local function AddBorder(f, layer)
    local edges = {}
    for i = 1, 4 do
        edges[i] = f:CreateTexture(nil, layer or "BORDER")
    end
    edges[1]:SetPoint("TOPLEFT"); edges[1]:SetPoint("TOPRIGHT"); edges[1]:SetHeight(1)
    edges[2]:SetPoint("BOTTOMLEFT"); edges[2]:SetPoint("BOTTOMRIGHT"); edges[2]:SetHeight(1)
    edges[3]:SetPoint("TOPLEFT"); edges[3]:SetPoint("BOTTOMLEFT"); edges[3]:SetWidth(1)
    edges[4]:SetPoint("TOPRIGHT"); edges[4]:SetPoint("BOTTOMRIGHT"); edges[4]:SetWidth(1)
    f.SetBorderColor = function(_, r, g, b, a)
        for _, e in ipairs(edges) do
            e:SetColorTexture(r, g, b, a or 1)
        end
    end
end

-- Horizontal fade, used for header underlines. Falls back to a flat colour.
local function SetFade(tex, r, g, b, a)
    tex:SetColorTexture(1, 1, 1, 1)
    local ok = CreateColor and pcall(tex.SetGradient, tex, "HORIZONTAL", CreateColor(r, g, b, a), CreateColor(r, g, b, 0))
    if not ok then
        tex:SetColorTexture(r, g, b, a * 0.5)
    end
end

-- How far (in pixels) the cursor must move with the button held before a press
-- becomes a drag. Below it, a press on a quest or header is still a click.
local PAN_THRESHOLD = 5

-- Starts a possible pan of `scroll` from where the cursor is now.
local function BeginPan(scroll)
    local cx, cy = GetCursorPosition()
    scroll.pan = { cx = cx, cy = cy, x = scroll:GetHorizontalScroll(), y = scroll:GetVerticalScroll() }
    scroll.dragged = false
end

-- Makes a scroll frame scroll with the mouse wheel (shift for sideways) and pan
-- when dragged with the left mouse button.
local function MakeScrollable(scroll, allowPan)
    scroll:EnableMouseWheel(true)
    scroll:SetScript("OnMouseWheel", function(self, delta)
        if IsShiftKeyDown() then
            local x = self:GetHorizontalScroll() - delta * 60
            self:SetHorizontalScroll(math.max(0, math.min(x, self:GetHorizontalScrollRange())))
        else
            local y = self:GetVerticalScroll() - delta * 60
            self:SetVerticalScroll(math.max(0, math.min(y, self:GetVerticalScrollRange())))
        end
    end)
    if not allowPan then
        return
    end
    scroll:EnableMouse(true)
    scroll:SetScript("OnMouseDown", function(self, button)
        if button == "LeftButton" then
            BeginPan(self)
        end
    end)
    scroll:SetScript("OnMouseUp", function(self)
        self.pan = nil
    end)
    scroll:SetScript("OnUpdate", function(self)
        local pan = self.pan
        if not pan then
            return
        end
        if not IsMouseButtonDown("LeftButton") then
            self.pan = nil
            return
        end
        local cx, cy = GetCursorPosition()
        local scale = self:GetEffectiveScale()
        local dx, dy = (cx - pan.cx) / scale, (cy - pan.cy) / scale
        if not self.dragged then
            if math.abs(dx) < PAN_THRESHOLD and math.abs(dy) < PAN_THRESHOLD then
                return
            end
            self.dragged = true -- from here on it's a drag: the release won't click
            GameTooltip:Hide()
        end
        self:SetHorizontalScroll(math.max(0, math.min(pan.x - dx, self:GetHorizontalScrollRange())))
        self:SetVerticalScroll(math.max(0, math.min(pan.y + dy, self:GetVerticalScrollRange())))
    end)
end

-- Quest boxes and storyline headers sit on top of the graph and take the mouse,
-- so they start the graph's pan themselves. A press that turns into a drag pans;
-- one that doesn't is a normal click.
local function StartGraphPan(_, button)
    if button == "LeftButton" and frame and frame.graphScroll then
        BeginPan(frame.graphScroll)
    end
end

-- True if the press now being released was a drag (so it shouldn't click).
local function WasDragged()
    return frame and frame.graphScroll and frame.graphScroll.dragged or false
end

-- True while a drag is moving the graph (so hovering doesn't pop up tooltips).
local function IsPanning()
    local scroll = frame and frame.graphScroll
    return scroll and scroll.pan ~= nil and scroll.dragged or false
end

-- Shared with Detail.lua (the quest detail panel), so both draw quests the same way.
ns.ui = {
    Hex = Hex,
    DifficultyColor = DifficultyColor,
    ItemText = ItemText,
    QuestIcon = QuestIcon,
    AddBorder = AddBorder,
    SetFade = SetFade,
    MakeScrollable = MakeScrollable,
    ZoneIcon = ZoneIcon,
    STATUS_STYLE = STATUS_STYLE,
    STATUS_TEXT = STATUS_TEXT,
    DIFFICULTY = DIFFICULTY,
    REPEATABLE_BLUE = REPEATABLE_BLUE,
}

-- ============================================================================
-- Collapsed state (saved per account)
-- ============================================================================

local function CollapsedTable(name)
    if not LorePathDB then
        return {}
    end
    LorePathDB[name] = LorePathDB[name] or {}
    return LorePathDB[name]
end

-- Sections you haven't opened or closed yourself start collapsed once finished.
local function IsSectionCollapsed(key, complete)
    local value = CollapsedTable("collapsed")[key]
    if value == nil then
        return complete
    end
    return value
end

local RenderZone -- defined below

local function SetSectionCollapsed(key, collapsed)
    CollapsedTable("collapsed")[key] = collapsed
    RenderZone()
end

-- ============================================================================
-- Pools (frames are reused between renders)
-- ============================================================================

local function ResetPools()
    for kind, pool in pairs(pools) do
        for _, obj in ipairs(pool) do
            obj:Hide()
        end
        used[kind] = 0
    end
end

-- A quest's tooltip, shown by its box in the graph or its row in search results
-- (and by its world map pin, Pins.lua, which passes its own click hints).
local function ShowQuestTooltip(owner, id, storyline, hints)
    local q = ns.Quests[id]
    local status = ns.GetStatus(id)
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    GameTooltip:AddLine(ns.GetQuestNameOrID(id), 1, 0.82, 0)
    local dc = DifficultyColor(q.l or 1)
    GameTooltip:AddLine("Requires level " .. (q.l or 1), dc[1], dc[2], dc[3])
    local lock = ns.GetLockReason(id)
    local pending = status ~= S.DONE and status ~= S.ACTIVE
    if q.mr then
        local rc = (pending and ns.BelowMinRep(q)) and DIFFICULTY.impossible or { 0.75, 0.75, 0.75 }
        GameTooltip:AddLine("Requires " .. ns.ReputationText(q.mr), rc[1], rc[2], rc[3], true)
    end
    if q.xr then
        local rc = (pending and ns.AboveMaxRep(q)) and DIFFICULTY.impossible or { 0.75, 0.75, 0.75 }
        GameTooltip:AddLine("Only below " .. ns.ReputationText(q.xr), rc[1], rc[2], rc[3], true)
    end
    local style = STATUS_STYLE[status]
    local sc = style.text or { 1, 1, 1 }
    if status == S.DONE or status == S.ACTIVE or status == S.REPEATABLE then
        sc = style.border
    end
    local statusText = STATUS_TEXT[status]
    if status == S.LEVEL and lock == "minrep" then
        statusText = "Your reputation is too low"
    elseif status == S.LEVEL and lock == "skill" then
        statusText = ns.HasProfession(q.sk) and "Your skill is too low" or "You don't have this profession"
    elseif status == S.MISSED and lock == "maxrep" and not q.bc then
        statusText = "No longer available (your reputation is too high)"
    end
    GameTooltip:AddLine(statusText, sc[1], sc[2], sc[3])
    if status == S.BLOCKED then
        local missing = ns.MissingPrereq(id)
        if missing then
            GameTooltip:AddLine("Needs: " .. ns.GetQuestNameOrID(missing), 0.9, 0.9, 0.9, true)
        end
    elseif status == S.LEVEL and q.l and (UnitLevel("player") or 1) < q.l then
        GameTooltip:AddLine("Needs level " .. q.l, 0.9, 0.9, 0.9)
    elseif status == S.LEVEL and lock == "skill" then
        GameTooltip:AddLine("Needs " .. ns.SkillText(q), 0.9, 0.9, 0.9)
    elseif status == S.LEVEL and lock == "minrep" then
        GameTooltip:AddLine("Needs " .. ns.ReputationText(q.mr), 0.9, 0.9, 0.9, true)
    end
    if q.bc then
        GameTooltip:AddLine("Breadcrumb: leads you to another quest", 0.75, 0.75, 0.75)
    end
    if q.rp and status ~= S.REPEATABLE then
        local c = REPEATABLE_BLUE
        GameTooltip:AddLine("Repeatable: doesn't count towards progress", c[1], c[2], c[3])
    end
    if storyline then
        local before = storyline.parents[id]
        if before and #before > 0 then
            GameTooltip:AddLine("After: " .. NameList(before), 0.75, 0.75, 0.75, true)
        end
        local after = storyline.childrenOf and storyline.childrenOf[id]
        if after and #after > 0 then
            GameTooltip:AddLine("Leads to: " .. NameList(after), 0.75, 0.75, 0.75, true)
        end
    end
    if ns.IsSpecialPage(selectedZone) then
        -- The Class and profession pages gather quests from every zone.
        GameTooltip:AddLine("Zone: " .. ns.GetMapName(q.z), 0.75, 0.75, 0.75)
    end
    if q.m then
        GameTooltip:AddLine(string.format("Starts in %s (%.1f, %.1f)", ns.GetMapName(q.m), q.x, q.y), 0.75, 0.75, 0.75)
    else
        if q.di then
            GameTooltip:AddLine("Picked up inside " .. ns.GetMapName(q.di), 0.75, 0.75, 0.75)
        elseif not q.si then
            local hint = ns.ItemStartHint(id)
            if hint then
                GameTooltip:AddLine(hint, 0.75, 0.75, 0.75, true)
            else
                GameTooltip:AddLine("Start location unknown", 0.6, 0.6, 0.6)
            end
        end
    end
    -- An item that starts it, and its main source (or where players found it).
    if q.si then
        GameTooltip:AddLine("Starts from " .. ItemText(q.si), 0.75, 0.75, 0.75)
        local source = ns.QuestStarts and ns.QuestStarts[id] and ns.QuestStarts[id][1]
        local hint = not source and ns.ItemStartHint(id)
        if source then
            local what, where = ns.StartSourceText(source)
            GameTooltip:AddLine("  " .. what .. (where and (", " .. where) or ""), 0.75, 0.75, 0.75, true)
        elseif hint then
            GameTooltip:AddLine("  " .. hint, 0.75, 0.75, 0.75, true)
        end
    end
    -- Your other characters who have finished it.
    local others = ns.DoneOnOthers(id)
    if #others > 0 then
        GameTooltip:AddLine((ns.IsDone(id) and "Also done on " or "Done on ") .. table.concat(others, ", "),
            0.6, 0.8, 0.6, true)
    end
    if q.rw then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Rewards:", 1, 0.82, 0)
        for _, itemID in ipairs(q.rw) do
            GameTooltip:AddLine("  " .. ItemText(itemID), 1, 1, 1)
        end
    end
    -- The lore chapter it has revealed (the tile's book marker).
    local chapter = ns.RevealedChapter(id)
    if chapter then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Lore", 0.55, 0.77, 1)
        GameTooltip:AddLine(chapter.text, 0.78, 0.85, 0.95, true)
    end
    -- AllTheThings' note (also in the details), e.g. where its item drops.
    local note = ns.QuestNotes and ns.QuestNotes[id]
    if note then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Good to know:", 1, 0.82, 0)
        GameTooltip:AddLine(note, 0.65, 0.82, 1, true)
    end
    GameTooltip:AddLine(" ")
    if hints then
        for _, hint in ipairs(hints) do
            GameTooltip:AddLine(hint, 0.5, 0.8, 1)
        end
        GameTooltip:Show()
        return
    end
    GameTooltip:AddLine("Click for details.", 0.5, 0.8, 1)
    if q.m then
        GameTooltip:AddLine("Ctrl+click to set a waypoint where it starts.", 0.5, 0.8, 1)
    end
    if status == S.ACTIVE then
        GameTooltip:AddLine("Shift+click to open it in your quest log.", 0.5, 0.8, 1)
    end
    GameTooltip:Show()
end
ns.ui.ShowQuestTooltip = ShowQuestTooltip

local function ShowNodeTooltip(node)
    if IsPanning() then
        return -- passing over quests while dragging the graph
    end
    if node.link then
        -- A quest on another page: say where, and that clicking goes there.
        local zone = ns.GetMapName(ns.Quests[node.questID].z)
        local where = node.link.from and not node.link.to and ("This storyline starts from it, in " .. zone .. ".")
            or (node.link.to and not node.link.from and ("This storyline continues with it, in " .. zone .. "."))
            or ("This storyline passes through " .. zone .. " here.")
        ShowQuestTooltip(node, node.questID, node.storyline, { where, "Click to go to it." })
        return
    end
    ShowQuestTooltip(node, node.questID, node.storyline)
end

local LORE_MARK = "Interface\\Icons\\INV_Misc_Book_09"
local LORE_MARK_SIZE = 12
-- A quest another of your characters has finished: a small grey tick.
local ALT_MARK = "Interface\\Buttons\\UI-CheckBox-Check"
local ALT_MARK_SIZE = 14

local function AcquireNode(parent)
    used.nodes = used.nodes + 1
    local node = pools.nodes[used.nodes]
    if not node then
        node = CreateFrame("Button", nil, parent)
        node:SetSize(NODE_W, NODE_H)
        node.bg = node:CreateTexture(nil, "BACKGROUND")
        node.bg:SetAllPoints()
        AddBorder(node, "BORDER")
        node.icon = node:CreateTexture(nil, "ARTWORK")
        node.icon:SetSize(NODE_H - 8, NODE_H - 8)
        node.icon:SetPoint("LEFT", 4, 0)
        node.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        node.mark = node:CreateTexture(nil, "OVERLAY")
        node.mark:SetSize(20, 20)
        node.mark:SetPoint("BOTTOMRIGHT", node.icon, "BOTTOMRIGHT", 6, -4)
        -- A small book in the top right corner: this quest has revealed a lore chapter.
        node.lore = node:CreateTexture(nil, "OVERLAY")
        node.lore:SetSize(LORE_MARK_SIZE, LORE_MARK_SIZE)
        node.lore:SetPoint("TOPRIGHT", -3, -3)
        node.lore:SetTexture(LORE_MARK)
        node.lore:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        node.lore:SetAlpha(0.85)
        node.lore:Hide()
        node.alt = node:CreateTexture(nil, "OVERLAY")
        node.alt:SetSize(ALT_MARK_SIZE, ALT_MARK_SIZE)
        node.alt:SetTexture(ALT_MARK)
        node.alt:SetDesaturated(true)
        node.alt:SetVertexColor(0.75, 0.75, 0.75)
        node.alt:SetAlpha(0.9)
        node.alt:Hide()
        node.text = node:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        node.text:SetPoint("TOPLEFT", node.icon, "TOPRIGHT", 6, -1)
        node.text:SetPoint("RIGHT", -5, 0)
        node.text:SetJustifyH("LEFT")
        node.text:SetWordWrap(false)
        node.sub = node:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        node.sub:SetPoint("BOTTOMLEFT", node.icon, "BOTTOMRIGHT", 6, 1)
        node.sub:SetPoint("RIGHT", -5, 0)
        node.sub:SetJustifyH("LEFT")
        node.sub:SetWordWrap(false)
        local hl = node:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints()
        hl:SetColorTexture(1, 1, 1, 0.10)
        -- Gold wash on the quest you just jumped to.
        node.flash = node:CreateTexture(nil, "OVERLAY", nil, 2)
        node.flash:SetAllPoints()
        node.flash:SetColorTexture(1, 0.82, 0, 0.35)
        node.flash:Hide()
        node:SetScript("OnEnter", ShowNodeTooltip)
        node:SetScript("OnLeave", GameTooltip_Hide)
        -- Click opens the detail panel (again to close it); Ctrl+click sets the waypoint;
        -- Shift+click on a quest you're on opens it in the game's quest log.
        -- Dragging from a quest pans the graph instead.
        node:SetScript("OnMouseDown", StartGraphPan)
        node:SetScript("OnClick", function(self)
            if WasDragged() then
                return
            end
            if self.link and not IsControlKeyDown() then
                ns.FocusQuest(self.questID) -- a quest on another page: go there
            elseif IsControlKeyDown() then
                ns.ShowQuestStart(self.questID)
            elseif IsShiftKeyDown() and ns.IsOnQuest(self.questID) then
                ns.OpenInQuestLog(self.questID)
            else
                ns.ToggleDetail(self.questID)
            end
        end)
        pools.nodes[used.nodes] = node
    end
    node:SetParent(parent)
    node:Show()
    return node
end

local function AcquireLine(parent)
    used.lines = used.lines + 1
    local line = pools.lines[used.lines]
    if not line then
        line = parent:CreateLine(nil, "ARTWORK")
        line:SetThickness(3)
        pools.lines[used.lines] = line
    end
    line:Show()
    return line
end

local function AcquireText(parent, font)
    used.texts = used.texts + 1
    local text = pools.texts[used.texts]
    if not text then
        text = parent:CreateFontString(nil, "OVERLAY", font)
        text:SetJustifyH("LEFT")
        pools.texts[used.texts] = text
    end
    text:SetFontObject(font)
    text:ClearAllPoints()
    text:SetWidth(0) -- unconstrained, unless the caller wraps it
    text:Show()
    return text
end

-- "Sources" under lore: hover it for the wiki articles the text came from
-- (credited there, as the wiki's licence asks).
local function AcquireLoreSources(parent)
    used.sources = used.sources + 1
    local b = pools.sources[used.sources]
    if not b then
        b = CreateFrame("Button", nil, parent)
        b.text = b:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        b.text:SetPoint("LEFT")
        b.text:SetText("Sources")
        b:SetSize(b.text:GetStringWidth() + 4, 14)
        b:SetScript("OnEnter", function(self)
            self.text:SetFontObject("GameFontHighlightSmall")
            ns.ShowLoreSources(self, self.articles)
        end)
        b:SetScript("OnLeave", function(self)
            self.text:SetFontObject("GameFontDisableSmall")
            GameTooltip:Hide()
        end)
        pools.sources[used.sources] = b
    end
    b:SetParent(parent)
    b:ClearAllPoints()
    b:Show()
    return b
end

-- A collapsible section header: [+/-] Title  3 / 7   [Show on map]  Next: ...
local function AcquireSection(parent)
    used.sections = used.sections + 1
    local s = pools.sections[used.sections]
    if not s then
        s = CreateFrame("Button", nil, parent)
        s:SetHeight(HEADER_H)
        s.toggle = s:CreateTexture(nil, "ARTWORK")
        s.toggle:SetSize(14, 14)
        s.toggle:SetPoint("LEFT", 0, 0)
        s.title = s:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        s.title:SetPoint("LEFT", s.toggle, "RIGHT", 6, 0)
        s.count = s:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        s.count:SetPoint("LEFT", s.title, "RIGHT", 8, 0)
        s.next = CreateFrame("Button", nil, s, "UIPanelButtonTemplate")
        s.next:SetSize(100, 20)
        s.next:SetText("Show on map")
        s.next:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine("Show on map", 1, 0.82, 0)
            GameTooltip:AddLine(string.format("Sets a waypoint where %s starts%s.",
                ns.GetQuestNameOrID(self.targetQuest),
                ns.GetSetting("openMapOnWaypoint") and " and opens the world map" or ""), 1, 1, 1, true)
            GameTooltip:Show()
        end)
        s.next:SetScript("OnLeave", GameTooltip_Hide)
        -- "Next: ..." / "First finish: ..." - click to jump to that quest.
        s.stepButton = CreateFrame("Button", nil, s)
        s.stepButton:SetHeight(HEADER_H - 4)
        s.step = s.stepButton:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        s.step:SetPoint("LEFT", 2, 0)
        local stepHL = s.stepButton:CreateTexture(nil, "HIGHLIGHT")
        stepHL:SetAllPoints()
        stepHL:SetColorTexture(1, 1, 1, 0.08)
        s.stepButton:SetScript("OnMouseDown", StartGraphPan)
        s.stepButton:SetScript("OnClick", function(self)
            if not WasDragged() then
                ns.FocusQuest(self.targetQuest)
            end
        end)
        s.stepButton:SetScript("OnEnter", function(self)
            if IsPanning() then
                return
            end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine(ns.GetQuestNameOrID(self.targetQuest), 1, 0.82, 0)
            local q = ns.Quests[self.targetQuest]
            if q and q.z ~= selectedZone then
                GameTooltip:AddLine("In " .. ns.GetMapName(q.z), 0.75, 0.75, 0.75)
            end
            GameTooltip:AddLine("Click to show this quest.", 0.5, 0.8, 1)
            GameTooltip:Show()
        end)
        s.stepButton:SetScript("OnLeave", GameTooltip_Hide)
        -- A storyline's "Story so far": its finished quests' text, in order (issue #4).
        -- "Pop out": follow the storyline (on an attunement page, the whole
        -- attunement; in a dungeon's About header, all its quests) in a small
        -- frame of its own (issue #110). Again to close it.
        s.popout = CreateFrame("Button", nil, s, "UIPanelButtonTemplate")
        s.popout:SetSize(70, 20)
        s.popout:SetPoint("RIGHT", -4, 0)
        s.popout:SetText("Pop out")
        s.popout:SetScript("OnClick", function(self)
            ns.TogglePopout(self.page, self.first)
        end)
        s.popout:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine("Pop out", 1, 0.82, 0)
            local kind = not self.first and ns.GetInstanceKind(self.page)
            if ns.IsPoppedOut(self.page, self.first) then
                GameTooltip:AddLine(kind and "Close the small frame that lists this " .. kind .. "'s quests."
                    or "Close the small frame that follows this chain.", 1, 1, 1, true)
            elseif kind then
                GameTooltip:AddLine("List every quest for this " .. kind .. " in a small frame you can keep on screen, "
                    .. "with the quests in other zones that lead up to them.", 1, 1, 1, true)
            elseif not self.first then
                GameTooltip:AddLine("Follow this attunement in a small frame you can keep on screen: "
                    .. "each quest, in order, and its other steps.", 1, 1, 1, true)
            else
                GameTooltip:AddLine("Follow this chain in a small frame you can keep on screen, "
                    .. "including its quests in other zones.", 1, 1, 1, true)
            end
            GameTooltip:Show()
        end)
        s.popout:SetScript("OnLeave", GameTooltip_Hide)
        s.story = CreateFrame("Button", nil, s, "UIPanelButtonTemplate")
        s.story:SetSize(100, 20)
        s.story:SetPoint("RIGHT", s.popout, "LEFT", -4, 0)
        s.story:SetText("Story so far")
        s.story:SetScript("OnClick", function(self)
            ns.ToggleStory(self.storyline)
        end)
        s.story:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine("Story so far", 1, 0.82, 0)
            GameTooltip:AddLine("Read the text of the quests you've finished in this storyline, in order.", 1, 1, 1, true)
            GameTooltip:Show()
        end)
        s.story:SetScript("OnLeave", GameTooltip_Hide)
        s.line = s:CreateTexture(nil, "ARTWORK")
        s.line:SetPoint("BOTTOMLEFT", 0, 0)
        s.line:SetPoint("BOTTOMRIGHT", 0, 0)
        s.line:SetHeight(1)
        SetFade(s.line, 0.85, 0.68, 0.25, 0.7)
        local hl = s:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints()
        SetFade(hl, 1, 0.82, 0, 0.10)
        s:SetScript("OnMouseDown", StartGraphPan)
        s:SetScript("OnClick", function(self)
            if not WasDragged() then
                SetSectionCollapsed(self.key, not self.collapsed)
            end
        end)
        -- A storyline's header: where it starts, when that isn't obvious.
        s:SetScript("OnEnter", function(self)
            if IsPanning() or not self.tooltipLines then
                return
            end
            GameTooltip:SetOwner(self.title, "ANCHOR_TOPLEFT")
            GameTooltip:AddLine(self.title:GetText(), 1, 0.82, 0)
            for _, line in ipairs(self.tooltipLines) do
                GameTooltip:AddLine(line, 1, 1, 1, true)
            end
            GameTooltip:Show()
        end)
        s:SetScript("OnLeave", GameTooltip_Hide)
        pools.sections[used.sections] = s
    end
    s:SetParent(parent)
    s:Show()
    return s
end

local function StyleNode(node, id, storyline)
    local status = ns.GetStatus(id)
    local q = ns.Quests[id]
    local style = STATUS_STYLE[status]
    node.questID = id
    node.storyline = storyline
    node.link = nil
    node:SetAlpha(1)
    node.flash:SetShown(id == ns.focusedQuest)
    node.bg:SetColorTexture(style.bg[1], style.bg[2], style.bg[3], 0.95)
    local border = style.border
    if q.rp and (status == S.LEVEL or status == S.BLOCKED) then
        border = REPEATABLE_LOCKED_BORDER
    end
    if id == ns.detailQuest then
        border = { 1, 0.82, 0 } -- the quest shown in the detail panel
    end
    node:SetBorderColor(border[1], border[2], border[3], 1)
    -- The lore marker, once the quest has revealed its chapter; the name stops
    -- short of it.
    local revealed = ns.RevealedChapter(id) ~= nil
    node.lore:SetShown(revealed)
    -- Done on another of your characters, but not this one: a grey tick, left
    -- of the book if both show.
    local onAlt = not ns.IsDone(id) and #ns.DoneOnOthers(id) > 0
    node.alt:ClearAllPoints()
    node.alt:SetPoint("TOPRIGHT", revealed and -(LORE_MARK_SIZE + 5) or -2, -2)
    node.alt:SetShown(onAlt)
    local marks = (revealed and LORE_MARK_SIZE + 4 or 0) + (onAlt and ALT_MARK_SIZE + 2 or 0)
    node.text:SetPoint("RIGHT", marks > 0 and -(marks + 2) or -5, 0)
    SetQuestIcon(node.icon, q)
    node.icon:SetDesaturated(status == S.BLOCKED or status == S.MISSED)
    local mark = STATUS_MARK[status]
    node.mark:SetShown(mark ~= nil)
    if mark then
        node.mark:SetTexture(mark)
    end
    -- Too high for you yet: a grey "!", like a quest that isn't available yet.
    node.mark:SetDesaturated(status == S.LEVEL)
    node.mark:SetVertexColor(1, 1, 1)
    if status == S.LEVEL then
        node.mark:SetShown(true)
        node.mark:SetTexture(STATUS_MARK[S.AVAILABLE])
    elseif status == S.REPEATABLE then
        -- The blue "!" of a daily quest: the yellow one, desaturated and tinted.
        node.mark:SetShown(true)
        node.mark:SetTexture(STATUS_MARK[S.AVAILABLE])
        node.mark:SetDesaturated(true)
        node.mark:SetVertexColor(REPEATABLE_BLUE[1], REPEATABLE_BLUE[2], REPEATABLE_BLUE[3])
    end

    -- The level number carries the difficulty colour: red when it's too high for
    -- you, then yellow (your level), green (easy) or grey (low level), as in the
    -- quest log. Names of quests your level or skill is too low for stay neutral.
    -- A reputation lock isn't a level problem, so the name keeps its difficulty colour.
    local lock = ns.GetLockReason(id)
    local tc = style.text or DifficultyColor(q.l or 1)
    if status == S.LEVEL and lock ~= "minrep" then
        tc = { 0.85, 0.85, 0.85 }
    end
    node.text:SetText(ns.GetQuestNameOrID(id))
    node.text:SetTextColor(tc[1], tc[2], tc[3])
    if status == S.LEVEL and lock == "minrep" then
        node.sub:SetText("|cffccccccNeeds " .. ns.ReputationText(q.mr) .. "|r")
    elseif status == S.MISSED and lock == "maxrep" and not q.bc then
        node.sub:SetText("Closed at " .. ns.ReputationText(q.xr))
    elseif status == S.LEVEL then
        -- Shown even with levels turned off, since it's the only sign of why.
        local playerLevel = UnitLevel("player") or 1
        if q.l and playerLevel < q.l then
            node.sub:SetText(Hex(DIFFICULTY.impossible) .. "Lv " .. q.l .. "|r")
        else
            node.sub:SetText(Hex(DIFFICULTY.impossible) .. "Needs " .. ns.SkillText(q) .. "|r")
        end
    else
        local short = STATUS_SHORT[status]
        if status == S.REPEATABLE then
            short = Hex(REPEATABLE_BLUE) .. short .. "|r"
        end
        if ns.GetSetting("showLevels") then
            node.sub:SetText(Hex(DifficultyColor(q.l or 1)) .. "Lv " .. (q.l or 1) .. "|r  " .. short)
        else
            node.sub:SetText(short)
        end
    end
end

-- A quest on another page that leads into this storyline, or that it leads on
-- to: its usual tile, faded, with a blue border, its zone's icon, and where it
-- is instead of its status ("From Westfall", "Continues in Redridge
-- Mountains"). Clicking it goes there.
local LINK_BORDER = { 0.45, 0.70, 1.0 }
local LINK_TEXT = "|cff8cc4ff"
function ns.ui.LinkLabel(link)
    local zone = ns.GetMapName(ns.Quests[link.id].z)
    if link.from and link.to then
        return "Via " .. zone
    elseif link.from then
        return "< From " .. zone
    end
    return "Continues in " .. zone .. " >"
end

-- What a storyline's header tooltip says: which quest it starts with, when the
-- title is a later quest's (the first was an errand), and where its chain began,
-- when that's on another page. nil when there's nothing to add.
function ns.ui.StorylineHeaderLines(storyline, titleQuest)
    local lines = {}
    if titleQuest ~= storyline.first then
        table.insert(lines, "Starts with " .. ns.GetQuestNameOrID(storyline.first) .. ".")
    end
    if storyline.origin and ns.Quests[storyline.origin] then
        table.insert(lines, string.format("Part of a chain that starts with %s, in %s.",
            ns.GetQuestNameOrID(storyline.origin), ns.GetMapName(ns.Quests[storyline.origin].z)))
    end
    return #lines > 0 and lines or nil
end

local function StyleLinkNode(node, link, storyline)
    StyleNode(node, link.id, storyline)
    node.link = link
    node:SetAlpha(0.8)
    if link.id ~= ns.detailQuest then
        node:SetBorderColor(LINK_BORDER[1], LINK_BORDER[2], LINK_BORDER[3], 1)
    end
    node.icon:SetTexture(ZoneIcon(ns.Quests[link.id].z))
    node.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    node.sub:SetText(LINK_TEXT .. ns.ui.LinkLabel(link) .. "|r")
end

-- ============================================================================
-- Storyline rendering
-- ============================================================================

local function NextStepText(kind, id, detail)
    if kind == "available" then
        return "|cffffd100Next:|r " .. ns.GetQuestNameOrID(id)
    elseif kind == "active" then
        return "|cffffd100In progress:|r " .. ns.GetQuestNameOrID(id)
    elseif kind == "level" then
        return "|cffaaaaaaNext part at level " .. (detail or "?") .. "|r"
    elseif kind == "reputation" then
        return "|cffaaaaaaNext part needs " .. (detail or "more reputation") .. "|r"
    elseif kind == "blocked" then
        if detail then
            return "|cffaaaaaaFirst finish:|r " .. ns.GetQuestNameOrID(detail)
        end
        return "|cffaaaaaaWaiting on an earlier quest|r"
    end
    return "|cff6bd35fStoryline complete|r"
end
ns.ui.NextStepText = NextStepText

-- An attunement's step that isn't a quest (issue #16), as a line of text:
-- "Have [Drakefire Amulet] (in your bags or bank)", "Reach level 55", "Be Friendly with ...".
function ns.ui.RequirementText(req)
    if req.kind == "item" then
        return "Have " .. ItemText(req.item) .. " (in your bags or bank)"
    elseif req.kind == "level" then
        return "Reach level " .. req.level
    end
    return "Be " .. ns.ReputationText(req.rep)
end
ns.ui.READY = "Interface\\RaidFrame\\ReadyCheck-Ready"
ns.ui.NOT_READY = "Interface\\RaidFrame\\ReadyCheck-NotReady"

local function NodeX(col)
    return PAD + col * (NODE_W + COL_GAP)
end

local function NodeY(top, row)
    return top + row * (NODE_H + ROW_GAP)
end

-- Where a storyline's tiles go: as many columns as fit the window side by side,
-- then the rest in bands below, BAND_GAP apart. Returns
-- { Pos(n) -> x, y; Route(parent, child) -> line points; width; height; bands; perBand }.
local BAND_GAP = 22
function ns.ui.WrapLayout(storyline, viewWidth, graphTop)
    local perBand = math.max(2, math.floor((viewWidth - PAD * 2 + COL_GAP) / (NODE_W + COL_GAP)))
    if storyline.cols <= perBand then
        perBand = storyline.cols
    end
    local bands = math.ceil(storyline.cols / perBand)
    local bandH = storyline.rows * (NODE_H + ROW_GAP) + BAND_GAP
    local layout = {
        perBand = perBand,
        bands = bands,
        width = math.max(viewWidth - PAD * 2, perBand * (NODE_W + COL_GAP) - COL_GAP),
        height = HEADER_H + 8 + bands * bandH - BAND_GAP,
    }
    local function BandTop(band)
        return graphTop + band * bandH
    end
    function layout.Pos(n)
        local band = math.floor(n.col / perBand)
        return NodeX(n.col % perBand), NodeY(BandTop(band), n.row), band
    end
    function layout.Route(p, c)
        local px, py, pBand = layout.Pos(p)
        local cx, cy, cBand = layout.Pos(c)
        local x1, y1 = px + NODE_W, -(py + NODE_H / 2)
        local x2, y2 = cx, -(cy + NODE_H / 2)
        if pBand == cBand then
            if y1 == y2 then
                return { { x1, y1 }, { x2, y2 } }
            end
            local xm = x2 - COL_GAP / 2
            return { { x1, y1 }, { xm, y1 }, { xm, y2 }, { x2, y2 } }
        end
        local xr = x1 + COL_GAP / 2
        local xl = math.max(2, x2 - COL_GAP / 2)
        local yg = -(BandTop(cBand) - (BAND_GAP + ROW_GAP) / 2)
        return { { x1, y1 }, { xr, y1 }, { xr, yg }, { xl, yg }, { xl, y2 }, { x2, y2 } }
    end
    return layout
end

-- "3 / 10", plus "+4 repeatable" in blue. Repeatables are never "done", so they
-- sit outside the count; showing them stops a page of dailies reading as empty.
-- `short` gives the compact form for the zone list ("3/10 +4").
-- Colour of a zone list entry by how much of it you've done: grey before you
-- start, then a smooth gradient from red through orange and yellow to green
-- as you go. A finished entry is the full green, with a tick on its icon.
local PROGRESS_NOT_STARTED = { 0.62, 0.62, 0.62 }
local PROGRESS_DONE = { 0.42, 0.83, 0.37 } -- the same green as before
local PROGRESS_STOPS = { -- { fraction done, colour }
    { 0.0, { 1.00, 0.25, 0.25 } },  -- red: just started
    { 0.33, { 1.00, 0.55, 0.15 } }, -- orange
    { 0.67, { 1.00, 0.88, 0.20 } }, -- yellow
    { 1.0, PROGRESS_DONE },         -- green
}

local function ProgressColor(done, total)
    if total <= 0 or done <= 0 then
        return PROGRESS_NOT_STARTED
    end
    if done >= total then
        return PROGRESS_DONE
    end
    local p = done / total
    for i = 1, #PROGRESS_STOPS - 1 do
        local from, to = PROGRESS_STOPS[i], PROGRESS_STOPS[i + 1]
        if p <= to[1] then
            local t = (p - from[1]) / (to[1] - from[1])
            local a, b = from[2], to[2]
            return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t }
        end
    end
    return PROGRESS_STOPS[#PROGRESS_STOPS][2]
end
ns.ui.ProgressColor = ProgressColor

local function ProgressText(done, total, repeatables, complete, short)
    local text = ""
    if total > 0 or repeatables == 0 then
        local color = complete and "|cff6bd35f" or "|cffaaaaaa"
        text = color .. string.format(short and "%d/%d" or "%d / %d", done, total) .. "|r"
    end
    if repeatables > 0 then
        local extra = short and ("+" .. repeatables) or ("+" .. repeatables .. " repeatable")
        text = (text ~= "" and (text .. "  ") or "") .. Hex(REPEATABLE_BLUE) .. extra .. "|r"
    end
    return text
end

-- Draws a header and returns the y below it.
local function RenderSection(canvas, key, title, done, total, complete, width, top, repeatables)
    local collapsed = IsSectionCollapsed(key, complete)
    table.insert(renderedKeys, key)
    local s = AcquireSection(canvas)
    s.key, s.collapsed = key, collapsed
    s:ClearAllPoints()
    s:SetPoint("TOPLEFT", canvas, "TOPLEFT", PAD, -top)
    s:SetWidth(width)
    s.toggle:SetTexture(collapsed and PLUS or MINUS)
    s.title:SetText(title)
    s.count:SetText(ProgressText(done, total, repeatables or 0, complete))
    s.next:Hide()
    s.step:SetText("")
    s.stepButton.targetQuest = nil
    s.stepButton:EnableMouse(false)
    s.tooltipLines = nil
    s.story:Hide()
    s.story.storyline = nil
    s.popout:Hide()
    s.popout.page, s.popout.first = nil, nil
    return s, collapsed, top + HEADER_H + 8
end

local function RenderStoryline(canvas, storyline, top, viewWidth)
    -- Children within the storyline, for tooltips.
    storyline.childrenOf = {}
    for child, list in pairs(storyline.parents) do
        for _, parent in ipairs(list) do
            storyline.childrenOf[parent] = storyline.childrenOf[parent] or {}
            table.insert(storyline.childrenOf[parent], child)
        end
    end

    local ids = {}
    for _, n in ipairs(storyline.nodes) do
        table.insert(ids, n.id)
    end
    local done, total, repeatables = ns.CountProgress(ids)

    local kind, nextID, detail = ns.GetNextStep(storyline)
    local width = math.max(viewWidth - PAD * 2, storyline.cols * (NODE_W + COL_GAP) - COL_GAP)
    local titleQuest = ns.StorylineTitleQuest(storyline)
    local s, collapsed, graphTop = RenderSection(canvas, "s" .. storyline.first,
        ns.GetQuestNameOrID(titleQuest), done, total, kind == "complete", viewWidth - PAD * 2, top, repeatables)
    s.tooltipLines = ns.ui.StorylineHeaderLines(storyline, titleQuest)
    -- An attunement page pops out as a whole (its key too), however many
    -- storylines its quests make.
    s.popout.page = storyline.zone
    s.popout.first = not ns.GetAttunement(storyline.zone) and storyline.first or nil
    s.popout:Show()
    -- "Story so far" once there's a finished quest to read.
    if ns.StorySoFar and #ns.StorySoFar(storyline) > 0 then
        s.story.storyline = storyline
        s.story:Show()
    end

    local target = (kind == "available" or kind == "active") and nextID or nil
    if kind == "blocked" and detail and ns.Quests[detail] then
        target = detail
    end
    s.stepButton:ClearAllPoints()
    if target and ns.Quests[target] and ns.Quests[target].m then
        s.next:ClearAllPoints()
        s.next:SetPoint("LEFT", s.count, "RIGHT", 14, 0)
        s.next:Show()
        s.next.targetQuest = target
        s.next:SetScript("OnClick", function()
            ns.ShowQuestStart(target)
        end)
        s.stepButton:SetPoint("LEFT", s.next, "RIGHT", 6, 0)
    else
        s.stepButton:SetPoint("LEFT", s.count, "RIGHT", 12, 0)
    end
    s.step:SetText(NextStepText(kind, nextID, detail))
    -- The step text jumps to the quest it names: the next quest, or for a blocked
    -- storyline the earlier quest it's waiting on (which may be in another zone).
    local stepTarget = (kind == "blocked") and detail or nextID
    s.stepButton.targetQuest = stepTarget
    s.stepButton:SetWidth(s.step:GetStringWidth() + 6)
    -- An open storyline's next quest on this page is already its brightest tile,
    -- so the header only names it when it's somewhere you can't see: collapsed,
    -- in another zone, or waiting on an earlier quest elsewhere.
    local onPage = (kind == "available" or kind == "active") and not collapsed
        and ns.Quests[nextID] ~= nil and ns.Quests[nextID].z == selectedZone
    s.stepButton:SetShown(not onPage)
    s.stepButton:EnableMouse(stepTarget ~= nil and ns.Quests[stepTarget] ~= nil)

    if collapsed then
        return viewWidth, HEADER_H
    end

    -- A storyline longer than the window is wide wraps, like text: its columns
    -- fill the width, then carry on in another band below (a 29-quest Tier 0.5
    -- chain reads in a few bands instead of one long row to scroll along).
    local layout = ns.ui.WrapLayout(storyline, viewWidth, graphTop)
    local Pos = layout.Pos
    width = layout.width

    local cells = {}
    local function Place(n, link)
        local node = AcquireNode(canvas)
        local x, y = Pos(n)
        node:ClearAllPoints()
        node:SetPoint("TOPLEFT", canvas, "TOPLEFT", x, -y)
        node.px, node.py = x, y
        if link then
            StyleLinkNode(node, n, storyline)
        else
            StyleNode(node, n.id, storyline)
        end
        cells[n.id] = n
    end
    for _, n in ipairs(storyline.nodes) do
        Place(n, false)
    end
    -- Quests on other pages just before or after the storyline: linked tiles.
    for _, n in ipairs(storyline.links or {}) do
        Place(n, true)
    end

    -- Square connectors: right out of the parent, down/up at the gap, into the
    -- child. Into a later band: right out of the parent, down to the gap above
    -- the child's band, back along it, and down into the child.
    for child, list in pairs(storyline.parents) do
        local c = cells[child]
        for _, parent in ipairs(list) do
            local p = cells[parent]
            if c and p then
                local pDone = ns.IsDone(parent)
                local r, g, b, a = 0.32, 0.32, 0.32, 1
                if pDone then
                    r, g, b = 0.40, 0.66, 0.28
                end
                local points = layout.Route(p, c)
                for i = 1, #points - 1 do
                    local line = AcquireLine(canvas)
                    line:SetDrawLayer("ARTWORK", pDone and 2 or 1)
                    line:SetStartPoint("TOPLEFT", canvas, points[i][1], points[i][2])
                    line:SetEndPoint("TOPLEFT", canvas, points[i + 1][1], points[i + 1][2])
                    line:SetColorTexture(r, g, b, a)
                end
            end
        end
    end

    return PAD * 2 + width, layout.height
end

local function RenderOthers(canvas, others, top, viewWidth)
    local done, total, repeatables = ns.CountProgress(others)
    -- A section of only repeatables is never "finished", so it doesn't start collapsed.
    local complete = done == total and (total > 0 or repeatables == 0)
    local _, collapsed, gridTop = RenderSection(canvas, "o" .. selectedZone, "Other quests",
        done, total, complete, viewWidth - PAD * 2, top, repeatables)
    if collapsed then
        return HEADER_H
    end

    local perRow = math.max(1, math.floor((viewWidth - PAD * 2 + COL_GAP) / (NODE_W + COL_GAP)))
    for i, id in ipairs(others) do
        local col = (i - 1) % perRow
        local row = math.floor((i - 1) / perRow)
        local node = AcquireNode(canvas)
        node:ClearAllPoints()
        node:SetPoint("TOPLEFT", canvas, "TOPLEFT", NodeX(col), -NodeY(gridTop, row))
        node.px, node.py = NodeX(col), NodeY(gridTop, row)
        StyleNode(node, id, nil)
    end
    local rows = math.ceil(#others / perRow)
    return HEADER_H + 8 + rows * (NODE_H + ROW_GAP)
end

RenderZone = function()
    if not frame or not selectedZone then
        return
    end
    ResetPools()
    renderedKeys = {}
    local canvas = frame.canvas
    local viewWidth = frame.graphScroll:GetWidth()
    local storylines, others = ns.BuildStorylines(selectedZone)

    local top, maxWidth, hidden = PAD, viewWidth, 0
    local hideCompleted = ns.GetSetting("hideCompleted")

    -- About this zone (issue #5): a short summary from the Warcraft Wiki, with
    -- the articles it came from (the licence asks for that). Collapsible, and
    -- remembered per page like a storyline. The chapters of the zone's story are
    -- read in the side panel: the Zone story button in the header.
    frame.zoneStoryButton:Hide()
    local lore = ns.GetZoneLore(selectedZone)
    -- A dungeon, raid or battleground pops out as a whole: all its quests, and
    -- the ones that lead up to them. The button is in its About header.
    local wholePage = ns.GetInstanceKind(selectedZone) and #ns.GetZoneQuests(selectedZone) > 0
    if lore then
        local width = viewWidth - PAD * 2
        local s, collapsed
        s, collapsed, top = RenderSection(canvas, "lore:" .. selectedZone, "About " .. ns.LoreName(selectedZone),
            0, 0, false, width, top)
        s.count:SetText("")
        if wholePage then
            s.popout.page = selectedZone
            s.popout:Show()
        end
        local _, _, more = ns.GetLoreView(lore)
        if #ns.ZoneChapters(lore) > 0 then
            local button = frame.zoneStoryButton
            button.zone = selectedZone
            button:SetText(ns.StoryLabel(selectedZone))
            button:ClearAllPoints()
            if wholePage then
                button:SetPoint("RIGHT", s.popout, "LEFT", -4, 0)
            else
                button:SetPoint("RIGHT", s, "RIGHT", -4, 0)
            end
            button:Show()
        end
        if not collapsed then
            local body = AcquireText(canvas, "GameFontHighlight")
            body:SetPoint("TOPLEFT", canvas, "TOPLEFT", PAD + 8, -top)
            body:SetWidth(width - 16)
            body:SetText(ns.LinkPeople(lore.text, lore.people, ns.CanLink(canvas)))
            top = top + (body:GetStringHeight() or 0) + 8
            -- A dungeon's or raid's bosses, in order, each a link to their page.
            local bosses = ns.BossesLine(selectedZone, ns.CanLink(canvas))
            if bosses then
                local line = AcquireText(canvas, "GameFontHighlightSmall")
                line:SetPoint("TOPLEFT", canvas, "TOPLEFT", PAD + 8, -top)
                line:SetWidth(width - 16)
                line:SetText(bosses)
                top = top + (line:GetStringHeight() or 0) + 8
            end
            if more then
                -- Names no quest, so it gives nothing away.
                local hint = AcquireText(canvas, "GameFontNormalSmall")
                hint:SetPoint("TOPLEFT", canvas, "TOPLEFT", PAD + 8, -top)
                hint:SetText("More of " .. ns.Possessive(ns.LoreName(selectedZone)) .. " story to uncover")
                top = top + 18
            end
            local sources = AcquireLoreSources(canvas)
            sources.articles = lore.articles
            sources:SetPoint("TOPLEFT", canvas, "TOPLEFT", PAD + 8, -top)
            top = top + 16
        end
        top = top + SECTION_GAP
    end

    -- An attunement's steps that aren't quests (issue #16): its key, and any
    -- level or reputation it needs, ticked off above its quests.
    local requirements = ns.GetAttunement(selectedZone) and ns.GetAttunementRequirements(selectedZone) or {}
    if #requirements > 0 then
        local heading = AcquireText(canvas, "GameFontNormal")
        heading:SetPoint("TOPLEFT", canvas, "TOPLEFT", PAD, -top)
        heading:SetText("Also needed")
        top = top + 20
        for _, req in ipairs(requirements) do
            local icon = req.done and ns.ui.READY or ns.ui.NOT_READY
            local line = AcquireText(canvas, req.done and "GameFontHighlightSmall" or "GameFontDisableSmall")
            line:SetPoint("TOPLEFT", canvas, "TOPLEFT", PAD + 8, -top)
            line:SetText("|T" .. icon .. ":14|t " .. ns.ui.RequirementText(req))
            top = top + 18
        end
        top = top + SECTION_GAP
    end
    for _, storyline in ipairs(storylines) do
        if hideCompleted and ns.GetNextStep(storyline) == "complete" then
            hidden = hidden + 1
        else
            local w, h = RenderStoryline(canvas, storyline, top, viewWidth)
            maxWidth = math.max(maxWidth, w)
            top = top + h + SECTION_GAP
        end
    end
    if hidden > 0 then
        local note = AcquireText(canvas, "GameFontDisableSmall")
        note:SetPoint("TOPLEFT", canvas, "TOPLEFT", PAD, -top)
        note:SetText(string.format("%d finished %s hidden (see Settings)", hidden, hidden == 1 and "storyline" or "storylines"))
        top = top + 20 + SECTION_GAP
    end
    if #others > 0 and ns.GetSetting("showOthers") then
        top = top + RenderOthers(canvas, others, top, viewWidth) + SECTION_GAP
    end
    if #storylines == 0 and #others == 0 then
        local note = AcquireText(canvas, "GameFontNormal")
        note:SetPoint("TOPLEFT", canvas, "TOPLEFT", PAD, -top)
        note:SetText("No quests for your character in this zone.")
        top = top + 30
    end
    canvas:SetSize(maxWidth, math.max(top, frame.graphScroll:GetHeight()))
    if frame.graphScroll.UpdateScrollChildRect then
        frame.graphScroll:UpdateScrollChildRect()
    end

    local done, total, repeatables = ns.GetZoneProgress(selectedZone)
    frame.zoneTitle:SetText(ns.GetMapName(selectedZone))
    frame.zoneIcon:SetTexture(ZoneIcon(selectedZone))
    local summary = string.format(#requirements > 0 and "%d / %d steps done" or "%d / %d quests done", done, total)
    if repeatables > 0 then
        summary = summary .. "  -  " .. Hex(REPEATABLE_BLUE) .. repeatables .. " repeatable|r"
    end
    local low, high = ns.GetLevelRange(selectedZone)
    if low then
        summary = "Levels " .. LevelRangeText(low, high) .. "  -  " .. summary
    end
    frame.zoneSummary:SetText(summary .. string.format("  -  %d storylines", #storylines))
end

local function SetAllCollapsed(collapsed)
    local t = CollapsedTable("collapsed")
    for _, key in ipairs(renderedKeys) do
        t[key] = collapsed
    end
    RenderZone()
end

-- ============================================================================
-- Zone list
-- ============================================================================

-- Instance pages get their own headings, after the continents. Dungeons are
-- listed in level order, the rest by name.
local INSTANCE_GROUPS = {
    dungeon = { name = "Dungeons", rank = 1 },
    raid = { name = "Raids", rank = 2 },
    battleground = { name = "Battlegrounds", rank = 3 },
}

local function SortedZones()
    local zones = ns.GetZones()
    for _, z in ipairs(zones) do
        z.name = ns.GetMapName(z.id)
        local group = z.instance and INSTANCE_GROUPS[z.instance]
        if group then
            z.continentName, z.groupRank = group.name, group.rank
            if z.instance == "dungeon" then
                z.low, z.high = ns.GetLevelRange(z.id)
            end
        else
            z.continentName = (z.continent ~= 0 and z.continent ~= z.id) and ns.GetMapName(z.continent) or "Other"
            z.groupRank = 0
        end
    end
    table.sort(zones, function(a, b)
        if a.groupRank ~= b.groupRank then
            return a.groupRank < b.groupRank
        end
        if a.continentName ~= b.continentName then
            return a.continentName < b.continentName
        end
        -- Dungeons go in level order, lowest first; any the game gives no
        -- range for go after them, by name.
        if (a.low ~= nil) ~= (b.low ~= nil) then
            return a.low ~= nil
        end
        if a.low and a.low ~= b.low then
            return a.low < b.low
        end
        if a.high and a.high ~= b.high then
            return a.high < b.high
        end
        return a.name < b.name
    end)
    return zones
end
ns.ui.SortedZones = SortedZones

local RenderZoneList

local function SelectZone(zoneID)
    selectedZone = zoneID
    ns.focusedQuest = nil
    ClearHistory() -- picking a zone yourself starts a fresh trail
    if LorePathDB then
        LorePathDB.lastZone = zoneID
    end
    for _, row in ipairs(zoneRows) do
        if row.selected then
            row.selected:SetShown(row.zoneID ~= nil and row.zoneID == zoneID)
        end
    end
    frame.graphScroll:SetVerticalScroll(0)
    frame.graphScroll:SetHorizontalScroll(0)
    RenderZone()
end

RenderZoneList = function()
    local list = frame.listContent
    for _, row in ipairs(zoneRows) do
        row:Hide()
    end
    local y, index = 6, 0
    local function NextRow(height)
        index = index + 1
        local row = zoneRows[index]
        if not row then
            row = CreateFrame("Button", nil, list)
            row.toggle = row:CreateTexture(nil, "ARTWORK")
            row.toggle:SetSize(12, 12)
            row.toggle:SetPoint("LEFT", 4, 0)
            row.icon = row:CreateTexture(nil, "ARTWORK")
            row.icon:SetSize(16, 16)
            row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            -- A small tick on the icon of a zone you've finished, like the quest boxes.
            row.check = row:CreateTexture(nil, "OVERLAY")
            row.check:SetSize(12, 12)
            row.check:SetPoint("BOTTOMRIGHT", row.icon, "BOTTOMRIGHT", 4, -3)
            row.check:SetTexture("Interface\\RaidFrame\\ReadyCheck-Ready")
            row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            row.text:SetJustifyH("LEFT")
            row.text:SetWordWrap(false)
            row.count = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            row.count:SetPoint("RIGHT", -8, 0)
            -- Level range, in its own column before the count, so a long name
            -- is what gets shortened, not the range.
            row.range = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            row.range:SetPoint("RIGHT", row.count, "LEFT", -6, 0)
            row.range:SetTextColor(0.62, 0.62, 0.62)
            -- Second line, used by search results only.
            row.sub = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
            row.sub:SetPoint("BOTTOMLEFT", 10, 4)
            row.sub:SetPoint("RIGHT", row.count, "LEFT", -4, 0)
            row.sub:SetJustifyH("LEFT")
            row.sub:SetWordWrap(false)
            row.lineL = row:CreateTexture(nil, "ARTWORK")
            row.lineL:SetHeight(1)
            row.lineR = row:CreateTexture(nil, "ARTWORK")
            row.lineR:SetHeight(1)
            row.lineL:SetColorTexture(0.6, 0.6, 0.6, 0.35)
            row.lineR:SetColorTexture(0.6, 0.6, 0.6, 0.35)
            row.selected = row:CreateTexture(nil, "BACKGROUND")
            row.selected:SetAllPoints()
            SetFade(row.selected, 1, 0.82, 0, 0.28)
            local hl = row:CreateTexture(nil, "HIGHLIGHT")
            hl:SetAllPoints()
            hl:SetColorTexture(1, 1, 1, 0.07)
            zoneRows[index] = row
        end
        row:SetHeight(height)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", list, "TOPLEFT", 0, -y)
        row:SetPoint("RIGHT", list, "RIGHT", 0, 0)
        row:Show()
        row.top = y
        y = y + height
        -- Rows are reused between the zone list and search results.
        row.zoneID, row.continent, row.resultQuest = nil, nil, nil
        row.selected:Hide()
        row.toggle:Hide()
        row.lineL:Hide()
        row.lineR:Hide()
        row.sub:Hide()
        row.icon:Hide()
        row.check:Hide()
        row.count:SetText("")
        row.range:SetText("")
        row:SetScript("OnEnter", nil)
        row:SetScript("OnLeave", nil)
        return row
    end

    -- Searching: quest results replace the zone list.
    if searchText ~= "" then
        local ids, total = ns.SearchQuests(searchText)
        local header = NextRow(22)
        header.text:SetFontObject("GameFontNormalSmall")
        header.text:ClearAllPoints()
        header.text:SetPoint("LEFT", 10, 0)
        header.text:SetPoint("RIGHT", -8, 0)
        header.text:SetTextColor(0.85, 0.85, 0.85)
        if total == 0 then
            header.text:SetText("No quests match")
        elseif total > #ids then
            header.text:SetText(string.format("First %d of %d quests", #ids, total))
        else
            header.text:SetText(total == 1 and "1 quest" or (total .. " quests"))
        end
        header:SetScript("OnClick", nil)
        for _, id in ipairs(ids) do
            local q = ns.Quests[id]
            local status = ns.GetStatus(id)
            local row = NextRow(32)
            row.resultQuest = id
            row.text:SetFontObject("GameFontHighlightSmall")
            row.text:ClearAllPoints()
            row.text:SetPoint("TOPLEFT", 10, -4)
            row.text:SetPoint("RIGHT", row.count, "LEFT", -4, 0)
            row.text:SetText(ns.GetQuestNameOrID(id))
            -- Coloured as in the graph: by status, else by difficulty.
            local tc = STATUS_STYLE[status].text or DifficultyColor(q.l or 1)
            if status == S.LEVEL and ns.GetLockReason(id) ~= "minrep" then
                tc = { 0.85, 0.85, 0.85 }
            end
            row.text:SetTextColor(tc[1], tc[2], tc[3])
            row.sub:SetText(ns.GetMapName(q.z) .. " - " .. STATUS_SHORT[status])
            row.sub:Show()
            row.count:SetText(Hex(DifficultyColor(q.l or 1)) .. (q.l or 1) .. "|r")
            row:SetScript("OnClick", function(self)
                if IsControlKeyDown() then
                    ns.ShowQuestStart(self.resultQuest)
                else
                    ns.FocusQuest(self.resultQuest)
                end
            end)
            row:SetScript("OnEnter", function(self)
                ShowQuestTooltip(self, self.resultQuest)
            end)
            row:SetScript("OnLeave", GameTooltip_Hide)
        end
        list:SetHeight(y + 4)
        return
    end

    -- Class, Professions and Attunements first (issues #8 and #16), then zones
    -- grouped by continent, with totals for each heading.
    local SPECIAL_ICONS = { Professions = "Interface\\Icons\\INV_Pick_02", Attunements = "Interface\\Icons\\INV_Misc_Key_14" }
    local groups, order = {}, {}
    for _, special in ipairs(ns.GetSpecialGroups()) do
        local g = { name = special.name, zones = {}, done = 0, total = 0, repeatables = 0,
                    icon = special.name == "Class" and ZoneIcon("class") or SPECIAL_ICONS[special.name] or SPECIAL_ICONS.Professions }
        for _, page in ipairs(special.pages) do
            local z = { id = page, name = ns.GetMapName(page) }
            local skill = tonumber(string.match(page, "^prof:(%d+)$"))
            z.greyed = skill ~= nil and not ns.HasProfession(skill) -- a profession you don't have
            z.done, z.total, z.repeatables = ns.GetZoneProgress(page)
            g.done, g.total = g.done + z.done, g.total + z.total
            g.repeatables = g.repeatables + z.repeatables
            table.insert(g.zones, z)
        end
        groups[g.name] = g
        table.insert(order, g)
    end
    for _, z in ipairs(SortedZones()) do
        local g = groups[z.continentName]
        if not g then
            g = { name = z.continentName, zones = {}, done = 0, total = 0, repeatables = 0, kind = z.instance,
                  continentID = (not z.instance and z.continent ~= 0 and z.continent ~= z.id) and z.continent or nil }
            groups[z.continentName] = g
            table.insert(order, g)
        end
        z.done, z.total, z.repeatables = ns.GetZoneProgress(z.id)
        g.done, g.total = g.done + z.done, g.total + z.total
        g.repeatables = g.repeatables + z.repeatables
        table.insert(g.zones, z)
    end

    -- A heading you haven't opened or closed yourself starts collapsed once
    -- every quest under it is done (like a finished storyline), unless it holds
    -- the page you're looking at.
    local collapsedContinents = CollapsedTable("collapsedContinents")
    for _, g in ipairs(order) do
        local collapsed = collapsedContinents[g.name]
        if collapsed == nil then
            local holdsSelected = false
            for _, z in ipairs(g.zones) do
                holdsSelected = holdsSelected or z.id == selectedZone
            end
            collapsed = g.total > 0 and g.done == g.total and not holdsSelected
        end
        local heading = NextRow(24)
        heading.zoneID = nil
        heading.selected:Hide()
        heading.toggle:Show()
        heading.toggle:SetTexture(collapsed and PLUS or MINUS)
        heading.text:SetFontObject("GameFontNormalSmall")
        heading.text:ClearAllPoints()
        heading.text:SetPoint("CENTER", 0, 0)
        heading.text:SetText(string.upper(g.name))
        heading.text:SetTextColor(0.85, 0.85, 0.85)
        heading.count:SetText("")
        heading.lineL:Show()
        heading.lineR:Show()
        heading.icon:Show()
        heading.icon:SetTexture(HeadingIcon(g))
        heading.icon:ClearAllPoints()
        heading.icon:SetPoint("RIGHT", heading.text, "LEFT", -5, 0)
        heading.check:Hide()
        heading.lineL:ClearAllPoints()
        heading.lineL:SetPoint("LEFT", heading.toggle, "RIGHT", 6, 0)
        heading.lineL:SetPoint("RIGHT", heading.icon, "LEFT", -6, 0)
        heading.lineR:ClearAllPoints()
        heading.lineR:SetPoint("LEFT", heading.text, "RIGHT", 6, 0)
        heading.lineR:SetPoint("RIGHT", heading, "RIGHT", -8, 0)
        heading.continent = g.name
        heading.collapsed = collapsed
        heading:SetScript("OnClick", function(self)
            collapsedContinents[self.continent] = not self.collapsed -- remembered either way
            RenderZoneList()
        end)
        heading:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine(g.name, 1, 0.82, 0)
            GameTooltip:AddLine(string.format("%d / %d quests done", g.done, g.total), 1, 1, 1)
            if g.repeatables > 0 then
                GameTooltip:AddLine(g.repeatables .. " repeatable quests", REPEATABLE_BLUE[1], REPEATABLE_BLUE[2], REPEATABLE_BLUE[3])
            end
            GameTooltip:Show()
        end)
        heading:SetScript("OnLeave", GameTooltip_Hide)

        if not collapsed then
            for _, z in ipairs(g.zones) do
                local row = NextRow(20)
                row.zoneID = z.id
                row.continent = nil -- rows are reused; only headings carry a continent
                row.toggle:Hide()
                row.lineL:Hide()
                row.lineR:Hide()
                row.text:SetFontObject("GameFontHighlightSmall")
                row.icon:Show()
                row.icon:SetTexture(ZoneIcon(z.id))
                row.icon:ClearAllPoints()
                row.icon:SetPoint("LEFT", 12, 0)
                row.text:ClearAllPoints()
                row.text:SetPoint("LEFT", row.icon, "RIGHT", 5, 0)
                row.text:SetPoint("RIGHT", row.range, "LEFT", -4, 0)
                row.text:SetText(z.name)
                -- Zones, dungeons and raids show the game's suggested level range.
                local low, high = ns.GetLevelRange(z.id)
                row.range:SetText(low and LevelRangeText(low, high) or "")
                local complete = z.total > 0 and z.done == z.total
                row.check:SetShown(complete)
                row.icon:SetDesaturated(z.greyed or false)
                local color = z.greyed and { 0.45, 0.45, 0.45 } -- a profession you don't have
                    or ProgressColor(z.done, z.total)
                row.text:SetTextColor(color[1], color[2], color[3])
                row.count:SetText(ProgressText(z.done, z.total, z.repeatables, complete, true))
                row.selected:SetShown(z.id == selectedZone)
                row:SetScript("OnClick", function(self)
                    SelectZone(self.zoneID)
                end)
                -- The full name (it may be shortened in the row), range and progress.
                row:SetScript("OnEnter", function(self)
                    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                    GameTooltip:AddLine(z.name, 1, 0.82, 0)
                    if low then
                        GameTooltip:AddLine("Levels " .. LevelRangeText(low, high), 1, 1, 1)
                    end
                    GameTooltip:AddLine(string.format("%d / %d quests done", z.done, z.total), 1, 1, 1)
                    if z.repeatables > 0 then
                        GameTooltip:AddLine(z.repeatables .. " repeatable quests", REPEATABLE_BLUE[1], REPEATABLE_BLUE[2], REPEATABLE_BLUE[3])
                    end
                    GameTooltip:Show()
                end)
                row:SetScript("OnLeave", GameTooltip_Hide)
            end
        end
        y = y + 4
    end
    list:SetHeight(y + 4)
end

-- ============================================================================
-- Jumping to a quest
-- ============================================================================

local function FocusedNode()
    for i = 1, used.nodes do
        local node = pools.nodes[i]
        if node.questID == ns.focusedQuest then
            return node
        end
    end
end

-- Scrolls the zone list so the selected zone's row is in view.
local function ScrollListToSelected()
    if not frame or not frame.listScroll then
        return
    end
    for _, row in ipairs(zoneRows) do
        if row:IsShown() and row.zoneID == selectedZone and row.top then
            local scroll = frame.listScroll
            if scroll.UpdateScrollChildRect then
                scroll:UpdateScrollChildRect()
            end
            local view = scroll:GetHeight()
            local current = scroll:GetVerticalScroll()
            if row.top < current or row.top + row:GetHeight() > current + view then
                scroll:SetVerticalScroll(math.max(0, math.min(row.top - view / 3, scroll:GetVerticalScrollRange())))
            end
            return
        end
    end
end

-- Scrolls the graph so the focused quest sits near the top left.
local function ScrollToFocus()
    local node = frame and FocusedNode()
    if not node or not node.px then
        return
    end
    local scroll = frame.graphScroll
    if scroll.UpdateScrollChildRect then
        scroll:UpdateScrollChildRect()
    end
    scroll:SetVerticalScroll(math.max(0, math.min(node.py - 60, scroll:GetVerticalScrollRange())))
    scroll:SetHorizontalScroll(math.max(0, math.min(node.px - 40, scroll:GetHorizontalScrollRange())))
end

-- Shows a quest in the window: switches to its zone, opens the storyline (or
-- "Other quests") it belongs to, scrolls to it and highlights it for a moment.
-- Opens a page in the main window, as picking it from the list does.
function ns.OpenZone(zoneID)
    if frame and zoneID then
        SelectZone(zoneID)
    end
end

function ns.FocusQuest(id)
    local q = id and ns.Quests[id]
    if not q or not frame then
        return
    end
    local zone = ns.HomePage(id) -- its zone, or the Class page for the Tier 0.5 chains
    -- On the Class or a profession page, stay there if the quest is on it.
    if ns.IsSpecialPage(selectedZone) then
        for _, other in ipairs(ns.GetZoneQuests(selectedZone)) do
            if other == id then
                zone = selectedZone
                break
            end
        end
    end
    local storylines, others = ns.BuildStorylines(zone)
    local key
    for _, storyline in ipairs(storylines) do
        for _, n in ipairs(storyline.nodes) do
            if n.id == id then
                key = "s" .. storyline.first
            end
        end
    end
    if not key then
        for _, other in ipairs(others) do
            if other == id then
                key = "o" .. zone
            end
        end
    end
    if not key then
        if q.rp and not ns.GetSetting("showRepeatable") and ns.IsEligible(id) then
            ns.Print(ns.GetQuestNameOrID(id) .. " is a repeatable quest; tick \"Repeatable\" to show it.")
        else
            ns.Print(ns.GetQuestNameOrID(id) .. " isn't shown for this character.")
        end
        return
    end
    if key:sub(1, 1) == "o" and not ns.GetSetting("showOthers") then
        ns.Print(ns.GetQuestNameOrID(id) .. " is a standalone quest; turn on \"Show standalone quests\" in Settings to see it.")
    end
    CollapsedTable("collapsed")[key] = false
    for _, z in ipairs(SortedZones()) do
        if z.id == zone then
            CollapsedTable("collapsedContinents")[z.continentName] = false
        end
    end
    if ns.IsSpecialPage(zone) then
        CollapsedTable("collapsedContinents")[ns.SpecialGroupName(zone)] = false
    end

    -- Remember where you were, for the Back button.
    if selectedZone then
        table.insert(history, {
            zone = selectedZone,
            v = frame.graphScroll:GetVerticalScroll(),
            h = frame.graphScroll:GetHorizontalScroll(),
        })
        if #history > HISTORY_MAX then
            table.remove(history, 1)
        end
    end
    UpdateBackButton()

    selectedZone = zone
    if LorePathDB then
        LorePathDB.lastZone = zone
    end
    ns.focusedQuest = id
    RenderZoneList()
    RenderZone()
    ScrollListToSelected()
    C_Timer.After(0, ScrollListToSelected)
    ScrollToFocus()
    C_Timer.After(0, ScrollToFocus) -- the scroll range updates a frame later in game
    C_Timer.After(2.5, function()
        if ns.focusedQuest == id then
            ns.focusedQuest = nil
            for i = 1, used.nodes do
                if pools.nodes[i].questID == id then
                    pools.nodes[i].flash:Hide()
                end
            end
        end
    end)
end

-- Returns to the zone and scroll position you were at before the last jump.
function ns.GoBack()
    local entry = table.remove(history)
    UpdateBackButton()
    if not entry or not frame then
        return
    end
    ns.focusedQuest = nil
    selectedZone = entry.zone
    if LorePathDB then
        LorePathDB.lastZone = entry.zone
    end
    RenderZoneList()
    RenderZone()
    ScrollListToSelected()
    local function Restore()
        local scroll = frame.graphScroll
        if scroll.UpdateScrollChildRect then
            scroll:UpdateScrollChildRect()
        end
        scroll:SetVerticalScroll(math.max(0, math.min(entry.v, scroll:GetVerticalScrollRange())))
        scroll:SetHorizontalScroll(math.max(0, math.min(entry.h, scroll:GetHorizontalScrollRange())))
    end
    Restore()
    C_Timer.After(0, Restore) -- the scroll range updates a frame later in game
end

-- ============================================================================
-- Frame
-- ============================================================================

local function CreateInset(parent)
    local ok, inset = pcall(CreateFrame, "Frame", nil, parent, "InsetFrameTemplate")
    if not ok then
        inset = CreateFrame("Frame", nil, parent)
        local bg = inset:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints()
        bg:SetColorTexture(0.04, 0.04, 0.04, 0.9)
        AddBorder(inset, "BORDER")
        inset:SetBorderColor(0.3, 0.3, 0.3, 1)
    end
    return inset
end

-- Shows or hides the zone list, giving the graph the whole width.
local function ApplyListVisibility(f)
    local hidden = LorePathDB and LorePathDB.listHidden
    f.listInset:SetShown(not hidden)
    f.graphInset:ClearAllPoints()
    if hidden then
        f.graphInset:SetPoint("TOPLEFT", f, "TOPLEFT", 10, -62)
    else
        f.graphInset:SetPoint("TOPLEFT", f.listInset, "TOPRIGHT", 6, 0)
    end
    f.graphInset:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -8, 32)
    local prefix = hidden and "Interface\\Buttons\\UI-SpellbookIcon-NextPage-" or "Interface\\Buttons\\UI-SpellbookIcon-PrevPage-"
    f.listToggle:SetNormalTexture(prefix .. "Up")
    f.listToggle:SetPushedTexture(prefix .. "Down")
end

-- For Settings' "Reset to defaults": show the zone list again if it was hidden.
function ns.ApplyListVisibility()
    if frame then
        ApplyListVisibility(frame)
    end
end

-- The game's frame templates give a close button that closes through
-- HideUIPanel, which the game blocks for addons in combat, so it did nothing
-- then. LorePath's windows aren't UI panels: their close buttons just hide them.
function ns.ui.CloseDirectly(frame, button)
    button = button or frame.CloseButton
    if type(button) == "table" and button.SetScript then
        button:SetScript("OnClick", function()
            frame:Hide()
        end)
    end
end

local function CreateMainFrame()
    local f
    for _, template in ipairs({ "PortraitFrameTemplate", "BasicFrameTemplateWithInset" }) do
        local ok, made = pcall(CreateFrame, "Frame", "LorePathFrame", UIParent, template)
        if ok then
            f = made
            break
        end
    end
    if not f then
        f = CreateFrame("Frame", "LorePathFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
        if f.SetBackdrop then
            f:SetBackdrop({
                bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
                edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
                tile = true, tileSize = 32, edgeSize = 32,
                insets = { left = 11, right = 12, top = 12, bottom = 11 },
            })
        end
        local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
        close:SetPoint("TOPRIGHT", -4, -4)
        f.CloseButton = close
    end
    ns.ui.CloseDirectly(f)
    f:SetSize(FRAME_W, FRAME_H)
    f:SetPoint("CENTER")
    f:SetFrameStrata("HIGH")
    f:SetToplevel(true)
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:Hide()
    f:SetScale(ns.GetSetting("scale"))
    table.insert(UISpecialFrames, "LorePathFrame")
    ns.mainFrame = f

    if f.SetTitle then
        f:SetTitle("LorePath")
    else
        local title = type(f.TitleText) == "table" and f.TitleText or f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        if title ~= f.TitleText then
            title:SetPoint("TOP", 0, -6)
        end
        title:SetText("LorePath")
    end
    if f.SetPortraitToAsset then
        pcall(f.SetPortraitToAsset, f, "Interface\\Icons\\INV_Misc_Book_09")
    end

    -- Zone list (left)
    local listInset = CreateInset(f)
    listInset:SetPoint("TOPLEFT", f, "TOPLEFT", 10, -62)
    listInset:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 10, 32)
    listInset:SetWidth(LIST_W)
    f.listInset = listInset
    -- Quest search, at the top of the zone list.
    local ok, search = pcall(CreateFrame, "EditBox", "LorePathSearchBox", listInset, "SearchBoxTemplate")
    if not ok then
        search = CreateFrame("EditBox", "LorePathSearchBox", listInset, "InputBoxTemplate")
    end
    search:SetHeight(20)
    search:SetPoint("TOPLEFT", listInset, "TOPLEFT", 12, -6)
    search:SetPoint("TOPRIGHT", listInset, "TOPRIGHT", -8, -6)
    search:SetAutoFocus(false)
    search:SetMaxLetters(60)
    if type(search.Instructions) == "table" then
        search.Instructions:SetText("Search quests")
    end
    search:SetScript("OnTextChanged", function(self, userInput)
        if type(SearchBoxTemplate_OnTextChanged) == "function" and type(self.Instructions) == "table" then
            pcall(SearchBoxTemplate_OnTextChanged, self) -- placeholder text and clear button
        end
        local text = self:GetText() or ""
        if text ~= searchText then
            searchText = text
            f.listScroll:SetVerticalScroll(0)
            RenderZoneList()
            if text == "" then
                ScrollListToSelected()
            end
        end
    end)
    search:SetScript("OnEscapePressed", function(self)
        self:SetText("")
        self:GetScript("OnTextChanged")(self, true) -- in case SetText didn't fire it
        self:ClearFocus()
    end)
    search:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
    end)
    search:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Search quests", 1, 0.82, 0)
        GameTooltip:AddLine("Type part of a quest's name, or its ID. Click a result to show it; Escape clears the search.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    search:SetScript("OnLeave", GameTooltip_Hide)
    f.searchBox = search

    local listScroll = CreateFrame("ScrollFrame", nil, listInset)
    listScroll:SetPoint("TOPLEFT", 4, -30)
    listScroll:SetPoint("BOTTOMRIGHT", -4, 4)
    local listContent = CreateFrame("Frame", nil, listScroll)
    listContent:SetSize(LIST_W - 8, 10)
    listScroll:SetScrollChild(listContent)
    MakeScrollable(listScroll, false)
    f.listScroll = listScroll
    f.listContent = listContent

    -- Storyline graph (right), on a stone background
    local graphInset = CreateInset(f)
    f.graphInset = graphInset
    local rock = graphInset:CreateTexture(nil, "BACKGROUND", nil, 1)
    rock:SetPoint("TOPLEFT", 3, -3)
    rock:SetPoint("BOTTOMRIGHT", -3, 3)
    rock:SetTexture(ROCK, "REPEAT", "REPEAT")
    rock:SetHorizTile(true)
    rock:SetVertTile(true)
    rock:SetVertexColor(0.55, 0.55, 0.55)
    local graphScroll = CreateFrame("ScrollFrame", nil, graphInset)
    graphScroll:SetPoint("TOPLEFT", 4, -4)
    graphScroll:SetPoint("BOTTOMRIGHT", -4, 4)
    local canvas = CreateFrame("Frame", nil, graphScroll)
    canvas:SetSize(10, 10)
    graphScroll:SetScrollChild(canvas)
    MakeScrollable(graphScroll, true)
    f.graphScroll = graphScroll
    f.canvas = canvas
    -- Names in the About section's lore are links to their NPC's page (issue #5),
    -- where the client lets a frame's text hold links.
    if ns.CanLink(canvas) then
        canvas:SetHyperlinksEnabled(true)
        canvas:SetScript("OnHyperlinkClick", function(_, link)
            local npcID = ns.LinkedNPC(link)
            if npcID then
                ns.ShowNPC(npcID)
            end
        end)
        canvas:SetScript("OnHyperlinkEnter", function(self, link)
            local npcID = ns.LinkedNPC(link)
            if npcID then
                ns.ShowNPCTooltip(self, npcID)
            end
        end)
        canvas:SetScript("OnHyperlinkLeave", GameTooltip_Hide)
    end

    -- Zone story: the About section's button, opening the zone's lore chapters
    -- (those you and your characters have unlocked) in the side panel.
    local zoneStory = CreateFrame("Button", nil, canvas, "UIPanelButtonTemplate")
    zoneStory:SetSize(100, 20)
    zoneStory:SetText("Zone story")
    zoneStory:SetFrameLevel((canvas:GetFrameLevel() or 0) + 5)
    zoneStory:SetScript("OnClick", function(self)
        ns.ToggleZoneStory(self.zone)
    end)
    zoneStory:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(ns.StoryLabel(self.zone), 1, 0.82, 0)
        GameTooltip:AddLine("Read " .. ns.Possessive(ns.LoreName(self.zone)) .. " story so far: the chapters you and your characters have unlocked.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    zoneStory:SetScript("OnLeave", GameTooltip_Hide)
    zoneStory:Hide()
    f.zoneStoryButton = zoneStory


    -- Header row: list toggle, zone name and progress, expand/collapse buttons
    local listToggle = CreateFrame("Button", nil, f)
    listToggle:SetSize(26, 26)
    listToggle:SetPoint("TOPLEFT", f, "TOPLEFT", 62, -30)
    listToggle:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
    listToggle:SetScript("OnClick", function()
        LorePathDB.listHidden = not LorePathDB.listHidden or nil
        ApplyListVisibility(f)
        RenderZone()
    end)
    listToggle:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(LorePathDB.listHidden and "Show the zone list" or "Hide the zone list", 1, 1, 1)
        GameTooltip:Show()
    end)
    listToggle:SetScript("OnLeave", GameTooltip_Hide)
    f.listToggle = listToggle

    local zoneIcon = f:CreateTexture(nil, "ARTWORK")
    zoneIcon:SetSize(22, 22)
    zoneIcon:SetPoint("LEFT", listToggle, "RIGHT", 6, 0)
    zoneIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    f.zoneIcon = zoneIcon
    local zoneTitle = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    zoneTitle:SetPoint("LEFT", zoneIcon, "RIGHT", 6, 0)
    zoneTitle:SetJustifyH("LEFT")
    f.zoneTitle = zoneTitle
    local zoneSummary = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    zoneSummary:SetPoint("LEFT", zoneTitle, "RIGHT", 12, -1)
    zoneSummary:SetTextColor(0.7, 0.7, 0.7)
    f.zoneSummary = zoneSummary

    local expandAll = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    expandAll:SetSize(90, 20)
    expandAll:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -33)
    expandAll:SetText("Expand all")
    expandAll:SetScript("OnClick", function() SetAllCollapsed(false) end)
    local collapseAll = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    collapseAll:SetSize(90, 20)
    collapseAll:SetPoint("RIGHT", expandAll, "LEFT", -4, 0)
    collapseAll:SetText("Collapse all")
    collapseAll:SetScript("OnClick", function() SetAllCollapsed(true) end)

    -- Quick show/hide for repeatable quests (the same setting as on the settings page).
    local repeatToggle = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
    repeatToggle:SetSize(22, 22)
    local repeatLabel = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    repeatLabel:SetPoint("RIGHT", collapseAll, "LEFT", -10, 0)
    repeatLabel:SetText("Repeatable")
    repeatLabel:SetTextColor(REPEATABLE_BLUE[1], REPEATABLE_BLUE[2], REPEATABLE_BLUE[3])
    repeatToggle:SetPoint("RIGHT", repeatLabel, "LEFT", -1, 0)
    repeatToggle:SetChecked(ns.GetSetting("showRepeatable") and true or false)
    repeatToggle:SetScript("OnClick", function(self)
        ns.SetSetting("showRepeatable", self:GetChecked() and true or false)
    end)
    repeatToggle:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:AddLine("Show repeatable quests", 1, 0.82, 0)
        GameTooltip:AddLine("Daily and repeatable quests, in blue. They never count towards progress.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    repeatToggle:SetScript("OnLeave", GameTooltip_Hide)
    f.repeatToggle = repeatToggle

    -- Back: returns to where you were before jumping to a quest.
    local back = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    back:SetSize(70, 20)
    back:SetPoint("RIGHT", repeatToggle, "LEFT", -8, 0)
    back:SetText("Back")
    back:SetScript("OnClick", function() ns.GoBack() end)
    back:SetScript("OnEnter", function(self)
        local entry = history[#history]
        if entry then
            GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
            GameTooltip:AddLine("Back to " .. ns.GetMapName(entry.zone), 1, 1, 1)
            GameTooltip:Show()
        end
    end)
    back:SetScript("OnLeave", GameTooltip_Hide)
    back:Hide()
    f.backButton = back

    -- Footer: status legend, help, settings
    local x = 16
    for _, status in ipairs(LEGEND_ORDER) do
        local swatch = CreateFrame("Frame", nil, f)
        swatch:SetSize(14, 14)
        swatch:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", x, 10)
        local style = STATUS_STYLE[status]
        local fill = swatch:CreateTexture(nil, "BACKGROUND")
        fill:SetAllPoints()
        fill:SetColorTexture(style.bg[1], style.bg[2], style.bg[3], 1)
        AddBorder(swatch, "BORDER")
        swatch:SetBorderColor(style.border[1], style.border[2], style.border[3], 1)
        -- The same corner marker the quest boxes use, so similar tints stay tellable apart.
        local markPath = STATUS_MARK[status] or STATUS_MARK[S.AVAILABLE]
        local mark = swatch:CreateTexture(nil, "OVERLAY")
        mark:SetSize(16, 16)
        mark:SetPoint("CENTER")
        mark:SetTexture(markPath)
        if status == S.LEVEL then
            mark:SetDesaturated(true)
        elseif status == S.REPEATABLE then
            mark:SetDesaturated(true)
            mark:SetVertexColor(REPEATABLE_BLUE[1], REPEATABLE_BLUE[2], REPEATABLE_BLUE[3])
        end
        local label = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        label:SetPoint("LEFT", swatch, "RIGHT", 5, 0)
        label:SetText(STATUS_SHORT[status])
        x = x + 24 + label:GetStringWidth() + 12
    end
    local settingsButton = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    settingsButton:SetSize(80, 20)
    settingsButton:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -10, 7)
    settingsButton:SetText("Settings")
    settingsButton:SetScript("OnClick", function()
        ns.OpenSettings()
    end)

    -- The finer points live in a "?" tooltip, so the footer stays readable.
    local help = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    help:SetSize(24, 20)
    help:SetPoint("RIGHT", settingsButton, "LEFT", -6, 0)
    help:SetText("?")
    help:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOPLEFT")
        GameTooltip:AddLine("Using LorePath", 1, 0.82, 0)
        GameTooltip:AddLine("Click a quest for its details; click it again to close them.", 1, 1, 1, true)
        GameTooltip:AddLine("Ctrl+click a quest to set a waypoint where it starts.", 1, 1, 1, true)
        GameTooltip:AddLine("Search quests by name or ID in the box above the zone list.", 1, 1, 1, true)
        GameTooltip:AddLine("Shift+click a quest you're on to open it in your quest log.", 1, 1, 1, true)
        GameTooltip:AddLine("Click \"Next\" or \"First finish\" in a storyline header to jump to that quest; Back returns you.", 1, 1, 1, true)
        GameTooltip:AddLine("Drag anywhere on the graph to pan, even from a quest; Shift+mouse wheel scrolls sideways.", 1, 1, 1, true)
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Level colours, as in your quest log:", 1, 0.82, 0)
        GameTooltip:AddLine(Hex(DIFFICULTY.impossible) .. "too high|r  " .. Hex(DIFFICULTY.difficult) .. "your level|r  "
            .. Hex(DIFFICULTY.standard) .. "easy|r  " .. Hex(DIFFICULTY.trivial) .. "low level|r", 1, 1, 1)
        GameTooltip:Show()
    end)
    help:SetScript("OnLeave", GameTooltip_Hide)

    ApplyListVisibility(f)
    f:SetScript("OnShow", function()
        ns.Refresh()
    end)
    return f
end

-- The zone you're standing in (or the instance you're inside), or the closest
-- parent zone that has quests.
local function CurrentZone()
    local mapID = C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    local known = {}
    for _, z in ipairs(ns.GetZones()) do
        known[z.id] = true
    end
    -- Inside a dungeon or raid, its own page (when it has quests for you).
    local instancePage = ns.CurrentInstancePage(mapID)
    if instancePage and known[instancePage] then
        return instancePage
    end
    while mapID and mapID > 0 do
        if known[mapID] then
            return mapID
        end
        local info = C_Map.GetMapInfo(mapID)
        mapID = info and info.parentMapID
    end
    return nil
end

-- ============================================================================
-- Public
-- ============================================================================

function ns.Refresh()
    if not frame or not frame:IsShown() then
        return
    end
    ns.RefreshPlayer()
    ns.RefreshCompleted()
    frame.repeatToggle:SetChecked(ns.GetSetting("showRepeatable") and true or false)
    if not selectedZone then
        selectedZone = CurrentZone() or (LorePathDB and LorePathDB.lastZone)
        if not selectedZone then
            local zones = SortedZones()
            selectedZone = zones[1] and zones[1].id
        end
    end
    RenderZoneList()
    RenderZone()
    if ns.RefreshDetail then
        ns.RefreshDetail()
    end
    if ns.RefreshPopout then
        ns.RefreshPopout()
    end
end

local refreshPending = false
function ns.QueueRefresh(delay)
    if refreshPending or not frame or not frame:IsShown() then
        return
    end
    refreshPending = true
    C_Timer.After(delay or 0.3, function()
        refreshPending = false
        if ns.Safely then
            ns.Safely("refresh", ns.Refresh)
        else
            ns.Refresh()
        end
    end)
end

function ns.Toggle(openCurrentZone)
    frame = frame or CreateMainFrame()
    if frame:IsShown() and not openCurrentZone then
        frame:Hide()
        return
    end
    ns.RefreshPlayer() -- the current-zone lookup needs to know which quests are yours
    if openCurrentZone or (not frame:IsShown() and ns.GetSetting("openOnCurrentZone")) then
        selectedZone = CurrentZone() or selectedZone
        ClearHistory()
    end
    if frame:IsShown() then
        ns.Refresh()
    else
        frame:Show()
    end
    ScrollListToSelected()
end

-- Global so Bindings.xml can call it.
function LorePath_Toggle()
    ns.Toggle(false)
end
