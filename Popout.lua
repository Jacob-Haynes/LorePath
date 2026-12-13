-- The pop-out (issue #110): one quest chain, a whole attunement, or every quest
-- for a dungeon or raid, as a small list in a frame of its own that you keep on
-- screen while you play. Opened from Pop out in a storyline's header, or in a
-- dungeon's About header. It's kept per character, with where you put it, and
-- follows your quests as they change.

local _, ns = ...

local S = ns.STATUS

local WIDTH = 260
local ROW_H = 16
local TOP_H = 40      -- title and next-step lines
local MAX_LIST_H = 320
local PAD = 8

local frame
local rows = {}

-- Kept per character (LorePathCharDB): popout = { page = ..., first = ... },
-- the chain that's popped out, where `first` is its storyline's first quest
-- (nil for a whole attunement or instance page); popoutPlace = { point = { ... }, locked = bool },
-- where you put the frame, kept for the next chain too.
local function Saved()
    LorePathCharDB = LorePathCharDB or {}
    return LorePathCharDB
end

local function Spec()
    return Saved().popout
end

local function Place()
    local saved = Saved()
    saved.popoutPlace = saved.popoutPlace or {}
    return saved.popoutPlace
end

function ns.IsPoppedOut(page, first)
    local spec = Spec()
    return spec ~= nil and spec.page == page and spec.first == first and frame ~= nil and frame:IsShown()
end

-- ============================================================================
-- What it lists
-- ============================================================================

local function FindStoryline(page, first)
    local storylines = ns.BuildStorylines(page)
    for _, storyline in ipairs(storylines) do
        if storyline.first == first then
            return storyline
        end
    end
    -- Its first quest may now be a later one (a breadcrumb was hidden):
    -- find the storyline it's still part of.
    for _, storyline in ipairs(storylines) do
        for _, n in ipairs(storyline.nodes) do
            if n.id == first then
                return storyline
            end
        end
    end
    return nil
end

-- The pop-out's contents for a spec, or nil when it's no longer shown for this
-- character. { title, rows = { { zone = mapID } | { quest = ID } | { req = ... } },
-- step = { kind, id, detail }, complete }. A row naming a zone comes before
-- each run of quests in it.
function ns.PopoutModel(spec)
    if not spec or not spec.page then
        return nil
    end
    local steps, title
    if ns.GetAttunement(spec.page) then
        steps = ns.AttunementSteps(spec.page)
        title = ns.GetMapName(spec.page) .. " attunement"
    elseif not spec.first and ns.GetInstanceKind(spec.page) then
        -- A whole dungeon: its attunement first, when it has one (its quests
        -- and its key), then its quests and the ones elsewhere that lead to them.
        steps = {}
        local listed = {}
        for _, att in ipairs(ns.Attunements or {}) do
            if att.instance == spec.page then
                for _, step in ipairs(ns.AttunementSteps("att:" .. att.id)) do
                    if not (step.quest and listed[step.quest]) then
                        listed[step.quest or step] = true
                        table.insert(steps, step)
                    end
                end
            end
        end
        for _, id in ipairs(ns.InstanceQuests(spec.page)) do
            if not listed[id] then
                table.insert(steps, { quest = id })
            end
        end
        title = ns.GetMapName(spec.page) .. " quests"
    else
        local storyline = FindStoryline(spec.page, spec.first)
        if not storyline then
            return nil
        end
        steps = {}
        for _, id in ipairs((ns.StoryQuests(storyline, true))) do
            table.insert(steps, { quest = id })
        end
        title = ns.GetQuestNameOrID(ns.StorylineTitleQuest(storyline))
    end
    if #steps == 0 then
        return nil
    end
    local model, zone, nodes, reqsDone = { title = title, rows = {} }, nil, {}, true
    for _, step in ipairs(steps) do
        if step.quest then
            local z = ns.Quests[step.quest].z
            if z ~= zone then
                zone = z
                table.insert(model.rows, { zone = z })
            end
            table.insert(model.rows, { quest = step.quest })
            table.insert(nodes, { id = step.quest })
        else
            table.insert(model.rows, { req = step })
            reqsDone = reqsDone and step.done
            zone = nil -- quests after it get their zone's name again
        end
    end
    local kind, id, detail = ns.GetNextStep({ nodes = nodes })
    model.step = { kind = kind, id = id, detail = detail }
    model.complete = kind == "complete" and reqsDone
    -- Every quest done, but not the key (or a level or reputation): that's next.
    if kind == "complete" and not reqsDone then
        for _, row in ipairs(model.rows) do
            if row.req and not row.req.done then
                model.step = { kind = "req", req = row.req }
                break
            end
        end
    end
    for _, row in ipairs(model.rows) do
        row.next = row.quest ~= nil and row.quest == model.step.id
            and (kind == "available" or kind == "active")
    end
    return model
end

local function StepText(model)
    local step = model.step
    if model.complete then
        return "|cff6bd35fComplete|r"
    elseif step.kind == "req" then
        return "|cffffd100Still needed:|r " .. ns.ui.RequirementText(step.req)
    end
    return ns.ui.NextStepText(step.kind, step.id, step.detail)
end

-- ============================================================================
-- Opening a quest from it
-- ============================================================================

-- Click: LorePath opens on the quest, on the attunement's page for an
-- attunement, with its details.
local function ShowQuest(id)
    if not (ns.mainFrame and ns.mainFrame:IsShown()) then
        ns.Toggle(false)
    end
    local spec = Spec()
    if spec and ns.IsSpecialPage(spec.page) then
        ns.OpenZone(spec.page)
    end
    ns.FocusQuest(id)
    ns.ShowDetail(id)
end

local function QuestHints(id)
    local hints = { "Click to show it in LorePath." }
    if ns.Quests[id].m then
        table.insert(hints, "Ctrl+click to set a waypoint where it starts.")
    end
    if ns.IsOnQuest(id) then
        table.insert(hints, "Shift+click to open it in your quest log.")
    end
    return hints
end

local function RowEnter(self)
    if self.quest then
        ns.ui.ShowQuestTooltip(self, self.quest, nil, QuestHints(self.quest))
    end
end

local function RowClick(self)
    local id = self.quest
    if not id then
        return
    end
    if IsControlKeyDown() then
        ns.ShowQuestStart(id)
    elseif IsShiftKeyDown() and ns.IsOnQuest(id) then
        ns.OpenInQuestLog(id)
    else
        ShowQuest(id)
    end
end

-- ============================================================================
-- The frame
-- ============================================================================

local function SavePosition()
    local point, _, relativePoint, x, y = frame:GetPoint()
    if point then
        Place().point = { point, relativePoint, x, y }
    end
end

local function UpdateLock()
    local locked = Place().locked
    frame.lock.icon:SetDesaturated(not locked)
    frame.lock.icon:SetAlpha(locked and 1 or 0.5)
end

local function AcquireRow(i)
    local row = rows[i]
    if not row then
        row = CreateFrame("Button", nil, frame.content)
        row:SetHeight(ROW_H)
        row.next = row:CreateTexture(nil, "BACKGROUND")
        row.next:SetAllPoints()
        row.next:SetColorTexture(1, 0.82, 0, 0.18)
        row.icon = row:CreateTexture(nil, "ARTWORK")
        row.icon:SetSize(12, 12)
        row.icon:SetPoint("LEFT", 2, 0)
        row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.text:SetPoint("LEFT", row.icon, "RIGHT", 4, 0)
        row.text:SetPoint("RIGHT", -2, 0)
        row.text:SetJustifyH("LEFT")
        row.text:SetWordWrap(false)
        local hl = row:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints()
        hl:SetColorTexture(1, 1, 1, 0.08)
        row:SetScript("OnEnter", RowEnter)
        row:SetScript("OnLeave", GameTooltip_Hide)
        row:SetScript("OnClick", RowClick)
        rows[i] = row
    end
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 0, -(i - 1) * ROW_H)
    row:SetPoint("RIGHT", frame.content, "RIGHT", 0, 0)
    row:Show()
    return row
end

-- A quest's line: a mark for where you are with it, and its name in the
-- colour the window gives its tile.
local QUEST_MARK = {
    [S.DONE] = ns.ui.READY,
    [S.ACTIVE] = "Interface\\GossipFrame\\ActiveQuestIcon",
    [S.AVAILABLE] = "Interface\\GossipFrame\\AvailableQuestIcon",
    [S.REPEATABLE] = "Interface\\GossipFrame\\AvailableQuestIcon",
    [S.LEVEL] = "Interface\\GossipFrame\\AvailableQuestIcon",
    [S.BLOCKED] = "Interface\\LFGFrame\\UI-LFG-ICON-LOCK",
    [S.MISSED] = ns.ui.NOT_READY,
}

local function StyleQuestRow(row, id, isNext)
    local status = ns.GetStatus(id)
    local style = ns.ui.STATUS_STYLE[status]
    row.quest = id
    row:EnableMouse(true)
    row.next:SetShown(isNext)
    row.icon:Show()
    row.icon:SetTexture(QUEST_MARK[status])
    row.icon:SetDesaturated(status == S.LEVEL or status == S.BLOCKED or status == S.MISSED)
    local c = style.text or ns.ui.DifficultyColor(ns.Quests[id].l or 1)
    if status == S.DONE then
        c = style.border
    elseif status == S.LEVEL then
        c = { 0.6, 0.6, 0.6 }
    end
    row.text:SetPoint("LEFT", row.icon, "RIGHT", 4, 0)
    row.text:SetFontObject("GameFontHighlightSmall")
    row.text:SetText(ns.GetQuestNameOrID(id))
    row.text:SetTextColor(c[1], c[2], c[3])
end

local function Render(model)
    frame.title:SetText(model.title)
    frame.step:SetText(StepText(model))
    for i, data in ipairs(model.rows) do
        local row = AcquireRow(i)
        row.quest = nil
        row.next:Hide()
        if data.quest then
            StyleQuestRow(row, data.quest, data.next)
        elseif data.zone then
            -- Where the next quests are: not clickable, set in from nothing.
            row:EnableMouse(false)
            row.icon:Hide()
            row.text:SetPoint("LEFT", row, "LEFT", 2, 0)
            row.text:SetFontObject("GameFontNormalSmall")
            row.text:SetText(ns.GetMapName(data.zone))
            row.text:SetTextColor(0.85, 0.68, 0.25)
        else
            row:EnableMouse(false)
            row.icon:Show()
            row.icon:SetDesaturated(false)
            row.icon:SetTexture(data.req.done and ns.ui.READY or ns.ui.NOT_READY)
            row.text:SetPoint("LEFT", row.icon, "RIGHT", 4, 0)
            row.text:SetFontObject(data.req.done and "GameFontHighlightSmall" or "GameFontDisableSmall")
            row.text:SetText(ns.ui.RequirementText(data.req))
            row.text:SetTextColor(1, 1, 1)
        end
    end
    for i = #model.rows + 1, #rows do
        rows[i]:Hide()
    end
    local listH = #model.rows * ROW_H
    frame.content:SetSize(WIDTH - PAD * 2, listH)
    frame.scroll:SetHeight(math.min(listH, MAX_LIST_H))
    frame:SetHeight(TOP_H + math.min(listH, MAX_LIST_H) + PAD * 2)
    if frame.scroll.UpdateScrollChildRect then
        frame.scroll:UpdateScrollChildRect()
    end
end

local function CreatePopout()
    local f = CreateFrame("Frame", "LorePathPopout", UIParent)
    f:SetSize(WIDTH, 200)
    f:SetFrameStrata("MEDIUM")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self)
        if not Place().locked then
            self:StartMoving()
        end
    end)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        SavePosition()
    end)
    f.bg = f:CreateTexture(nil, "BACKGROUND")
    f.bg:SetAllPoints()
    f.bg:SetColorTexture(0.05, 0.05, 0.05, 0.75)
    ns.ui.AddBorder(f, "BORDER")
    f:SetBorderColor(0.85, 0.68, 0.25, 0.6)

    f.close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    f.close:SetSize(20, 20)
    f.close:SetPoint("TOPRIGHT", 0, 0)
    f.close:SetScript("OnClick", function()
        ns.ClosePopout()
    end)

    -- Lock it in place, so dragging over it doesn't move it.
    f.lock = CreateFrame("Button", nil, f)
    f.lock:SetSize(14, 14)
    f.lock:SetPoint("RIGHT", f.close, "LEFT", -2, 0)
    f.lock.icon = f.lock:CreateTexture(nil, "ARTWORK")
    f.lock.icon:SetAllPoints()
    f.lock.icon:SetTexture("Interface\\LFGFrame\\UI-LFG-ICON-LOCK")
    f.lock:SetScript("OnClick", function(self)
        Place().locked = not Place().locked
        UpdateLock()
        if self:IsMouseOver() then
            self:GetScript("OnEnter")(self)
        end
    end)
    f.lock:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        local locked = Place().locked
        GameTooltip:AddLine(locked and "Unlock" or "Lock", 1, 0.82, 0)
        GameTooltip:AddLine(locked and "Let it be dragged again." or "Keep it where it is.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    f.lock:SetScript("OnLeave", GameTooltip_Hide)

    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    f.title:SetPoint("TOPLEFT", PAD, -PAD)
    f.title:SetPoint("RIGHT", f.lock, "LEFT", -4, 0)
    f.title:SetJustifyH("LEFT")
    f.title:SetWordWrap(false)
    f.step = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.step:SetPoint("TOPLEFT", f.title, "BOTTOMLEFT", 0, -4)
    f.step:SetPoint("RIGHT", f, "RIGHT", -PAD, 0)
    f.step:SetJustifyH("LEFT")
    f.step:SetWordWrap(false)

    f.scroll = CreateFrame("ScrollFrame", nil, f)
    f.scroll:SetPoint("TOPLEFT", PAD, -(PAD + TOP_H))
    f.scroll:SetPoint("RIGHT", f, "RIGHT", -PAD, 0)
    f.content = CreateFrame("Frame", nil, f.scroll)
    f.content:SetSize(WIDTH - PAD * 2, 1)
    f.scroll:SetScrollChild(f.content)
    ns.ui.MakeScrollable(f.scroll, false)
    f:Hide()
    return f
end

local function Position()
    frame:ClearAllPoints()
    local point = Place().point
    if point then
        frame:SetPoint(point[1], UIParent, point[2], point[3], point[4])
    else
        frame:SetPoint("RIGHT", UIParent, "RIGHT", -80, 60)
    end
end

-- ============================================================================
-- Public
-- ============================================================================

-- Redraws it from your quests now; closes it if its chain is no longer shown
-- for this character.
function ns.RefreshPopout()
    if not frame or not frame:IsShown() then
        return
    end
    ns.RefreshPlayer()
    ns.RefreshCompleted()
    local model = ns.PopoutModel(Spec())
    if not model then
        ns.ClosePopout()
        return
    end
    Render(model)
end

-- Shows the pop-out for a storyline (page and its first quest), or for an
-- attunement or instance page as a whole (page, no first quest), replacing any
-- other, where you last put it.
function ns.OpenPopout(page, first)
    Saved().popout = { page = page, first = first }
    frame = frame or CreatePopout()
    Position()
    UpdateLock()
    frame:Show()
    ns.RefreshPopout()
end

function ns.ClosePopout()
    if frame then
        frame:Hide()
    end
    Saved().popout = nil
end

function ns.TogglePopout(page, first)
    if ns.IsPoppedOut(page, first) then
        ns.ClosePopout()
    else
        ns.OpenPopout(page, first)
    end
end

-- At login: brings back this character's pop-out, if it had one open.
function ns.RestorePopout()
    local spec = Spec()
    if spec and spec.page then
        ns.OpenPopout(spec.page, spec.first)
    end
end

local pending = false
function ns.QueuePopoutRefresh(delay)
    if pending or not frame or not frame:IsShown() then
        return
    end
    pending = true
    C_Timer.After(delay or 0.3, function()
        pending = false
        ns.Safely("pop-out", ns.RefreshPopout)
    end)
end
