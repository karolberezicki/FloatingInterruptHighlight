--[[----------------------------------------------------------------------------

    FloatingInterruptHighlight
    FloatingInterruptHighlight.lua — Frame behavior, cast detection, glow,
                                      drag, visibility

----------------------------------------------------------------------------]]--

local addonName, addon = ...

local ACR = LibStub("AceConfigRegistry-3.0")
local Masque = LibStub("Masque", true)

local C_Spell = C_Spell

local frameStrata = {
    "BACKGROUND",
    "LOW",
    "MEDIUM",
    "HIGH",
    "DIALOG",
    "TOOLTIP",
}

local REACTION_TIME = 0.2
local ALMOST_READY_TIME = 1.5
local DRIVER_INTERVAL = 0.1
local DETECT_DEBOUNCE = 0.5

--[[------------------------------------------------------------------------]]--
--  Interrupt Spell IDs (from ActionBarInterruptHighlight/Controller.lua)
--[[------------------------------------------------------------------------]]--

-- Ordered list for detection (first known wins)
local InterruptSpellIDs = {
     47528,  -- Mind Freeze (Death Knight)
    183752,  -- Disrupt (Demon Hunter)
     78675,  -- Solar Beam (Druid)
    106839,  -- Skull Bash (Druid)
    147362,  -- Counter Shot (Hunter)
    187707,  -- Muzzle (Hunter)
      2139,  -- Counterspell (Mage)
    116705,  -- Spear Hand Strike (Monk)
     96231,  -- Rebuke (Paladin)
     15487,  -- Silence (Priest)
      1766,  -- Kick (Rogue)
     57994,  -- Wind Shear (Shaman)
      6552,  -- Pummel (Warrior)
    351338,  -- Quell (Evoker)
}

-- Warlock interrupts are the override spells of Command Demon (119898): not
-- the ability the pet casts, but the spell the player casts to order it.
-- Which override is active depends on the summoned pet, so detection resolves
-- 119898 instead of probing the spellbook for pet spells.
local COMMAND_DEMON = 119898
local CommandDemonOverrides = {
    [119910] = true, -- Spell Lock (Felhunter)
    [132409] = true, -- Spell Lock (Fel Ravager)
    [119914] = true, -- Axe Toss (Felguard)
}

--[[------------------------------------------------------------------------]]--
--  Events
--[[------------------------------------------------------------------------]]--

-- Registered with RegisterUnitEvent(event, "target", "focus") so casts from
-- nameplates, party and raid units never reach the handler at all.
local UnitCastEvents = {
    "UNIT_SPELLCAST_START",
    "UNIT_SPELLCAST_STOP",
    "UNIT_SPELLCAST_DELAYED",
    "UNIT_SPELLCAST_FAILED",
    "UNIT_SPELLCAST_INTERRUPTED",
    "UNIT_SPELLCAST_INTERRUPTIBLE",
    "UNIT_SPELLCAST_NOT_INTERRUPTIBLE",
    "UNIT_SPELLCAST_CHANNEL_START",
    "UNIT_SPELLCAST_CHANNEL_STOP",
    "UNIT_SPELLCAST_CHANNEL_UPDATE",
    "UNIT_SPELLCAST_EMPOWER_START",
    "UNIT_SPELLCAST_EMPOWER_STOP",
    "UNIT_SPELLCAST_EMPOWER_UPDATE",
}

-- Registered with plain RegisterEvent
local RuntimeEvents = {
    "PLAYER_TARGET_CHANGED",
    "PLAYER_FOCUS_CHANGED",
    "SPELL_UPDATE_COOLDOWN",
    "SPELLS_CHANGED",
    "PLAYER_SPECIALIZATION_CHANGED",
    "TRAIT_CONFIG_UPDATED",
}

-- event -> FIHFrameMixin method name
local EventDispatch = {
    PLAYER_TARGET_CHANGED         = "UpdateCastState",
    PLAYER_FOCUS_CHANGED          = "UpdateCastState",
    SPELL_UPDATE_COOLDOWN         = "UpdateCooldown",
    SPELLS_CHANGED                = "QueueDetectInterruptSpell",
    UNIT_PET                      = "QueueDetectInterruptSpell",
    PLAYER_SPECIALIZATION_CHANGED = "OnSpecializationChanged",
    TRAIT_CONFIG_UPDATED          = "QueueDetectInterruptSpell",
}
for _, event in ipairs(UnitCastEvents) do
    EventDispatch[event] = "OnUnitCastEvent"
end

--[[------------------------------------------------------------------------]]--
--  Timer Color Curve (from ActionBarInterruptHighlight/Overlay.lua)
--[[------------------------------------------------------------------------]]--

local timerColorCurve = C_CurveUtil.CreateColorCurve()
timerColorCurve:SetType(Enum.LuaCurveType.Linear)
timerColorCurve:AddPoint(0.0,  CreateColor(1, 0.5, 0.5, 1))
timerColorCurve:AddPoint(3.0,  CreateColor(1, 1,   0.5, 1))
timerColorCurve:AddPoint(3.01, CreateColor(1, 1,   1,   1))
timerColorCurve:AddPoint(10.0, CreateColor(1, 1,   1,   1))

-- Builds a cooldown readiness curve that evaluates the remaining interrupt
-- cooldown via C_Spell.GetSpellCooldownDuration() (secret-aware API).
-- Returns db.alpha (visible) when at most `threshold` seconds remain, 0 when
-- on cooldown. With the almost-ready preview the threshold widens to
-- ALMOST_READY_TIME so the (desaturated) icon appears while the interrupt is
-- coming back. The user's alpha is baked into the curve because secret values
-- cannot be used in arithmetic with regular numbers.
local function CreateCdReadyCurve(alpha, almostReady)
    local threshold = almostReady and ALMOST_READY_TIME or REACTION_TIME
    local curve = C_CurveUtil.CreateCurve()
    curve:AddPoint(0.0, alpha)
    curve:AddPoint(threshold, alpha)
    curve:AddPoint(threshold + 0.1, 0)
    curve:AddPoint(120, 0)
    return curve
end

-- Alpha of the desaturated icon copy by interrupt cooldown remaining: 1 while
-- the interrupt is still coming back, 0 once it is ready (REACTION_TIME).
-- The frame's own alpha (cdReadyCurve) already hides everything above
-- ALMOST_READY_TIME, so this curve only needs the "colors in" edge. Constant,
-- so it is built once — texture alpha multiplies the frame alpha, no db value
-- needs baking in.
local desatCurve = C_CurveUtil.CreateCurve()
desatCurve:AddPoint(0.0, 0)
desatCurve:AddPoint(REACTION_TIME, 0)
desatCurve:AddPoint(REACTION_TIME + 0.1, 1)
desatCurve:AddPoint(120, 1)

--[[------------------------------------------------------------------------]]--
--  FIHGlowMixin — Glow overlay behavior
--  (Adapted from ActionBarInterruptHighlight/Overlay.lua)
--[[------------------------------------------------------------------------]]--

FIHGlowMixin = {}

function FIHGlowMixin:OnHide()
    self:StopAnim()
    self:StopTimer()
    self.elapsed = 0
end

-- Throttled driver. The OnUpdate script is installed permanently in XML; the
-- engine only runs it while the overlay is visible (the documented
-- Frame:SetOnUpdateMode default, RunWhenVisible), and the overlay is shown
-- exactly while a cast is being displayed — so visibility is the
-- install/remove mechanism and idle costs nothing. Alpha-0 frames still tick,
-- which is what lets the icon reveal the moment the interrupt cooldown
-- expires mid-cast.
function FIHGlowMixin:OnUpdate(elapsed)
    self.elapsed = (self.elapsed or 0) + elapsed
    if self.elapsed < DRIVER_INTERVAL then return end
    self.elapsed = 0

    if self.duration then
        self:UpdateTimerText()
    elseif self.timerActive then
        self:StopTimer()
    end

    self:GetParent():OnDriverTick()
end

function FIHGlowMixin:UpdateTimerText()
    local color = self.duration:EvaluateRemainingDuration(timerColorCurve)
    self.Timer:SetFormattedText("%0.1f", self.duration:GetRemainingDuration())
    self.Timer:SetTextColor(color:GetRGB())
end

function FIHGlowMixin:StopAnim()
    if self.ProcLoop:IsPlaying() then
        self.ProcLoop:Stop()
    end
end

function FIHGlowMixin:StartAnim()
    -- The IsPlaying guard matters: Play() on a playing loop restarts it from
    -- frame 0
    if self.glowEnabled and not self.ProcLoop:IsPlaying() then
        self.ProcLoop:Play()
    end
end

function FIHGlowMixin:SetGlowEnabled(enabled)
    self.glowEnabled = enabled
    -- A stopped-but-shown FlipBook renders its first atlas cell, so the
    -- texture must hide with the option while the overlay stays shown for the
    -- timer and driver
    self.ProcLoopFlipbook:SetShown(enabled)
    if not enabled then
        self:StopAnim()
    elseif self:IsShown() then
        self:StartAnim()
    end
end

function FIHGlowMixin:StartTimer(duration)
    -- Always refresh: UNIT_SPELLCAST_DELAYED delivers fresh duration objects
    self.duration = duration
    self:UpdateTimerText()
    if not self.timerActive then
        self.timerActive = true
        self.Timer:Show()
    end
end

function FIHGlowMixin:StopTimer()
    self.duration = nil
    self.timerActive = nil
    self.Timer:Hide()
end

function FIHGlowMixin:SetTimerEnabled(enabled)
    self.timerEnabled = enabled
    -- Stop immediately so hiding takes effect mid-cast, not on the next cast
    if not enabled then
        self:StopTimer()
    end
end

-- Because notInterruptible is a secret, we can no longer show/hide
-- as a result of it, best we can do is SetAlphaFromBoolean. So
-- the animation and timer are always "playing" if there's a spell
-- cast going on, and we only make them visible with alpha if the
-- cast is interruptible. The overlay is shown for every displayed cast;
-- the glow (showGlow) and timer (hideCastTimer) toggle independently.

function FIHGlowMixin:Update(shown, notInterruptible, duration)
    if shown then
        self:StartAnim()
        if self.timerEnabled and duration then
            self:StartTimer(duration)
        else
            self:StopTimer()
        end
        self:SetAlphaFromBoolean(notInterruptible, 0, 1)
        self:Show()
    else
        self:Hide()
    end
end

--[[------------------------------------------------------------------------]]--
--  FIHFrameMixin — Main frame behavior
--[[------------------------------------------------------------------------]]--

local function HideLikelyMasqueRegions(frame)
    if not Masque then return end
    for _, region in ipairs({ frame:GetRegions() }) do
        if not frame.__baselineRegions[region] then
            region:Hide()
        end
    end
end

FIHFrameMixin = {}

function FIHFrameMixin:OnLoad()
    self.interruptSpellID = nil

    self:RegisterEvent("PLAYER_LOGIN")
    self:RegisterForDrag("LeftButton")

    -- Belt-and-braces for the XML desaturated="true" attribute
    self.IconDesat:SetDesaturated(true)

    if Masque then
        self:SetBackdrop({ edgeSize = 0 })

        local set = {}
        for _, r in ipairs({ self:GetRegions() }) do
            set[r] = true
        end
        self.__baselineRegions = set

        self.MSQGroup = Masque:Group(C_AddOns.GetAddOnMetadata(addonName, "Title"))
        Masque:AddType("FIH", { "Icon", "Cooldown" })
        self.MSQGroup:AddButton(self, {
            Icon = self.Icon,
            Cooldown = self.Cooldown,
        }, "FIH")

        self.MSQGroup:RegisterCallback(function(_, Option, Value)
            if Option == "Disabled" and Value == true then
                HideLikelyMasqueRegions(self)
            end
            self:ApplyOptions()
        end)
    end
end

function FIHFrameMixin:OnAddonLoaded()
    self.db = addon.db.profile
end

function FIHFrameMixin:Initialize()
    self:UnregisterEvent("PLAYER_LOGIN")

    if self.db.enabled then
        self:Start()
    else
        self:Stop()
    end
end

function FIHFrameMixin:RegisterRuntimeEvents()
    for _, event in ipairs(RuntimeEvents) do
        self:RegisterEvent(event)
    end
    for _, event in ipairs(UnitCastEvents) do
        self:RegisterUnitEvent(event, "target", "focus")
    end
    self:RegisterUnitEvent("UNIT_PET", "player")
end

-- Per-event unregistration on purpose: UnregisterAllEvents would also kill
-- PLAYER_LOGIN if Stop ever ran before login
function FIHFrameMixin:UnregisterRuntimeEvents()
    for _, event in ipairs(RuntimeEvents) do
        self:UnregisterEvent(event)
    end
    for _, event in ipairs(UnitCastEvents) do
        self:UnregisterEvent(event)
    end
    self:UnregisterEvent("UNIT_PET")
end

--[[------------------------------------------------------------------------]]--
--  Interrupt Spell Detection
--[[------------------------------------------------------------------------]]--

function FIHFrameMixin:DetectInterruptSpell()
    local found

    -- Warlock: resolve Command Demon to the active pet's interrupt. The
    -- override table is the acceptance guard — with no pet out (or one
    -- without an interrupt) GetOverrideSpell returns something else and
    -- detection correctly reports no interrupt.
    if C_SpellBook.IsSpellKnown(COMMAND_DEMON) then
        local override = C_Spell.GetOverrideSpell(COMMAND_DEMON)
        if CommandDemonOverrides[override] then
            found = override
        end
    end

    if not found then
        for _, spellID in ipairs(InterruptSpellIDs) do
            if C_SpellBook.IsSpellInSpellBook(spellID) then
                found = C_Spell.GetOverrideSpell(spellID)
                break
            end
        end
    end

    -- Only touch state on an actual change so debounced rescans don't flicker
    if found ~= self.interruptSpellID then
        self.interruptSpellID = found
        if found then
            local texture = C_Spell.GetSpellTexture(found)
            if texture then
                self.Icon:SetTexture(texture)
                self.IconDesat:SetTexture(texture)
            end
        end
    end

    self:UpdateVisibility()
end

-- Coalesces bursts of talent/spec/pet events into one rescan; the spellbook
-- is not settled the moment those events fire
function FIHFrameMixin:QueueDetectInterruptSpell()
    if self.detectTimer then return end
    self.detectTimer = C_Timer.NewTimer(DETECT_DEBOUNCE, function()
        self.detectTimer = nil
        self:DetectInterruptSpell()
        self:UpdateCastState()
        self:UpdateCooldown()
    end)
end

function FIHFrameMixin:OnSpecializationChanged(unit)
    if unit == "player" then
        self:QueueDetectInterruptSpell()
    end
end

--[[------------------------------------------------------------------------]]--
--  Cast State Detection
--[[------------------------------------------------------------------------]]--

-- Resolves which unit's casts to track. When a focus target exists (and the
-- user hasn't opted out), the focus is tracked exclusively — target casts
-- are ignored until the focus is cleared.
function FIHFrameMixin:GetTrackedUnit()
    if not self.db.ignoreFocus and UnitExists("focus") then
        return "focus"
    end
    return "target"
end

function FIHFrameMixin:UpdateCastState()
    if self.debugMode then
        self:ApplyDebugDisplay()
        return
    end

    if not self.interruptSpellID then
        self.GlowOverlay:Update(false)
        return
    end

    local unit = self:GetTrackedUnit()

    if not UnitCanAttack("player", unit) then
        self:HideForCast()
        self.GlowOverlay:Update(false)
        return
    end

    local name, notInterruptible, _

    name, _, _, _, _, _, _, notInterruptible = UnitCastingInfo(unit)
    if type(name) ~= "nil" then
        if type(notInterruptible) == "nil" then notInterruptible = false end
        local duration = UnitCastingDuration(unit)
        if duration then
            self:ShowForCast(notInterruptible)
            self.GlowOverlay:Update(true, notInterruptible, duration)
        else
            self:HideForCast()
            self.GlowOverlay:Update(false)
        end
        return
    end

    name, _, _, _, _, _, notInterruptible = UnitChannelInfo(unit)
    if type(name) ~= "nil" then
        if type(notInterruptible) == "nil" then notInterruptible = false end
        -- Empowered casts report through UnitChannelInfo but carry their own
        -- duration object; fall back to the regular channel duration
        local duration = UnitEmpoweredChannelDuration and UnitEmpoweredChannelDuration(unit, true)
            or UnitChannelDuration(unit)
        if duration then
            self:ShowForCast(notInterruptible)
            self.GlowOverlay:Update(true, notInterruptible, duration)
        else
            self:HideForCast()
            self.GlowOverlay:Update(false)
        end
        return
    end

    self:HideForCast()
    self.GlowOverlay:Update(false)
end

function FIHFrameMixin:OnUnitCastEvent(unit)
    -- RegisterUnitEvent already narrows delivery to target/focus; this filter
    -- keeps focus tracking exclusive
    if unit == self:GetTrackedUnit() then
        self:UpdateCastState()
    end
end

--[[------------------------------------------------------------------------]]--
--  Cooldown
--[[------------------------------------------------------------------------]]--

function FIHFrameMixin:UpdateCooldown()
    if not self.interruptSpellID or not self:IsShown() then return end

    if self.db.cooldown.showSwipe then
        local cdDuration = C_Spell.GetSpellCooldownDuration(self.interruptSpellID)
        if cdDuration then
            self.Cooldown.currentCooldownType = COOLDOWN_TYPE_NORMAL
            self.Cooldown:SetCooldownFromDurationObject(cdDuration)
            return
        end
    end

    self.Cooldown:Clear()
end

--[[------------------------------------------------------------------------]]--
--  Visibility
--
--  Unlocked: always visible (so user can position the frame)
--  Locked:   only visible when the tracked unit (focus if set, else target)
--            is casting an interruptible spell and the interrupt is ready
--            (or almost ready — shown desaturated). Both conditions are
--            secrets, applied purely through alpha: SetAlphaFromBoolean for
--            notInterruptible, curve evaluation for cooldown readiness.
--[[------------------------------------------------------------------------]]--

function FIHFrameMixin:ShowForCast(notInterruptible)
    if not self.db.enabled then return end
    if not self.db.locked then return end

    -- Cache the secret for driver ticks; every cast event — including the
    -- INTERRUPTIBLE/NOT_INTERRUPTIBLE flips — refreshes it
    self.castNotInterruptible = notInterruptible

    if not self:IsShown() then
        self:SetShown(true)
        -- The swipe freezes while hidden (UpdateCooldown is IsShown-guarded),
        -- so refresh it on the hidden -> shown transition
        self:UpdateCooldown()
    end

    self:RefreshCastAlpha()
end

function FIHFrameMixin:RefreshCastAlpha()
    if not self.interruptSpellID then return end

    -- Always re-query: a cached duration object goes stale the moment the
    -- interrupt is used
    local cdDuration = C_Spell.GetSpellCooldownDuration(self.interruptSpellID)
    if cdDuration then
        local cdAlpha = cdDuration:EvaluateRemainingDuration(self.cdReadyCurve)
        self:SetAlphaFromBoolean(self.castNotInterruptible, 0, cdAlpha)
        if self.db.showAlmostReady then
            self.IconDesat:SetAlpha(cdDuration:EvaluateRemainingDuration(desatCurve))
        end
    else
        self:SetAlphaFromBoolean(self.castNotInterruptible, 0, self.db.alpha)
        self.IconDesat:SetAlpha(0)
    end
end

-- Called at DRIVER_INTERVAL by the glow overlay's OnUpdate while a cast is
-- displayed. Re-evaluates cooldown readiness so the icon reveals the moment
-- the interrupt comes back, without depending on any event firing.
function FIHFrameMixin:OnDriverTick()
    if self.db.locked and not self.debugMode then
        self:RefreshCastAlpha()
    end
end

function FIHFrameMixin:HideForCast()
    if not self.db.locked then return end
    self.castNotInterruptible = nil
    self.IconDesat:SetAlpha(0)
    self:SetShown(false)
end

function FIHFrameMixin:UpdateVisibility()
    if self.debugMode then
        self:ApplyDebugDisplay()
        return
    end

    local db = self.db

    if not db.enabled or not self.interruptSpellID then
        self:SetShown(false)
        return
    end

    if not db.locked then
        self:SetAlpha(db.alpha)
        self:SetShown(true)
    end

    -- Locked: visibility is driven by UpdateCastState. Unlocked: fall through
    -- so mid-cast option changes still refresh the glow/timer overlay
    -- (ShowForCast/HideForCast are no-ops while unlocked).
    self:UpdateCastState()
end

--[[------------------------------------------------------------------------]]--
--  Debug preview (/fih debug)
--
--  Secret-driven alpha cannot be reproduced on demand, so this forces the
--  frame and glow visible through the same code paths (plain booleans are
--  legal in the secret-aware setters). Session-only, never persisted.
--[[------------------------------------------------------------------------]]--

function FIHFrameMixin:ApplyDebugDisplay()
    self:SetShown(true)
    self:SetAlphaFromBoolean(false, 0, self.db.alpha)
    self.IconDesat:SetAlpha(0)
    self.GlowOverlay:Update(true, false, nil) -- no duration: timer stays off
end

function FIHFrameMixin:ToggleDebugMode()
    self.debugMode = not self.debugMode
    if self.debugMode then
        self:ApplyDebugDisplay()
    else
        self:UpdateVisibility()
    end
    return self.debugMode
end

--[[------------------------------------------------------------------------]]--
--  Dragging (from CombatAssistIcon.lua:675-698)
--[[------------------------------------------------------------------------]]--

function FIHFrameMixin:OnDragStart()
    if self.db.locked then return end
    self:StartMoving()
end

function FIHFrameMixin:OnDragStop()
    self:StopMovingOrSizing()

    local point, _, relativePoint, xOfs, yOfs = self:GetPoint()
    local position = self.db.position
    local strata = position.strata

    self.db.position = {
        strata = strata,
        point = point,
        parent = "UIParent",
        relativePoint = relativePoint,
        X = math.floor(xOfs + 0.5),
        Y = math.floor(yOfs + 0.5),
    }

    ACR:NotifyChange(addonName)
end

--[[------------------------------------------------------------------------]]--
--  Lock / Unlock
--[[------------------------------------------------------------------------]]--

function FIHFrameMixin:Lock(locked)
    self:EnableMouse(not locked)
end

--[[------------------------------------------------------------------------]]--
--  Apply Options
--[[------------------------------------------------------------------------]]--

function FIHFrameMixin:ApplyOptions()
    local db = self.db
    local size = db.iconSize

    self.cdReadyCurve = CreateCdReadyCurve(db.alpha, db.showAlmostReady)
    self:Lock(db.locked)
    self:SetSize(size, size)
    self:SetAlpha(db.alpha)
    self.IconDesat:SetAlpha(0)

    -- Glow overlay
    self.GlowOverlay.ProcLoopFlipbook:SetSize(size * 1.4, size * 1.4)
    self.GlowOverlay:SetGlowEnabled(db.showGlow)
    self.GlowOverlay:SetTimerEnabled(not db.hideCastTimer)

    -- Position
    local parent = _G[db.position.parent] or UIParent
    self:SetParent(parent)
    self:ClearAllPoints()
    self:SetScale(UIParent:GetEffectiveScale() / parent:GetEffectiveScale())
    self:SetPoint(db.position.point, parent, db.position.relativePoint, db.position.X, db.position.Y)

    self:SetFrameStrata(frameStrata[db.position.strata])
    self:Raise()

    -- Cooldown frame
    self.Cooldown:SetDrawEdge(db.cooldown.edge)
    self.Cooldown:SetDrawBling(db.cooldown.bling)
    self.Cooldown:SetHideCountdownNumbers(db.cooldown.HideNumbers)
    self.Cooldown:SetEdgeTexture("Interface\\Cooldown\\UI-HUD-ActionBar-SecondaryCooldown")
    self.Cooldown:SetSwipeColor(0, 0, 0)

    -- Border / Masque
    if (not Masque) or (self.MSQGroup and self.MSQGroup.db.Disabled) then
        local border = db.border
        self.Icon:SetPoint("TOPLEFT", border.thickness, -border.thickness)
        self.Icon:SetPoint("BOTTOMRIGHT", -border.thickness, border.thickness)
        self.Icon:SetTexCoord(0.06, 0.94, 0.06, 0.94)
        self.IconDesat:SetTexCoord(0.06, 0.94, 0.06, 0.94)

        self.Cooldown:ClearAllPoints()
        self.Cooldown:SetPoint("TOPLEFT", border.thickness, -border.thickness)
        self.Cooldown:SetPoint("BOTTOMRIGHT", -border.thickness, border.thickness)

        self:SetBackdrop({
            edgeFile = "Interface\\Buttons\\WHITE8x8",
            edgeSize = border.thickness,
        })
        self:SetBackdropBorderColor(border.color.r, border.color.g, border.color.b, 1)
    else
        self:ClearBackdrop()
        self.Icon:ClearAllPoints()
        self.Icon:SetAllPoints()
        self.MSQGroup:ReSkin()
        -- Keep the desaturated copy aligned with skins that alter texcoords
        self.IconDesat:SetTexCoord(self.Icon:GetTexCoord())
    end

    self:UpdateVisibility()
    self:UpdateCooldown()
end

--[[------------------------------------------------------------------------]]--
--  Start / Stop / Reload
--[[------------------------------------------------------------------------]]--

function FIHFrameMixin:Start()
    self:RegisterRuntimeEvents()
    -- ApplyOptions before DetectInterruptSpell: the readiness curve and
    -- overlay state must exist before the first possible ShowForCast (login
    -- or /reload during a hostile cast)
    self:ApplyOptions()
    self:DetectInterruptSpell()
end

function FIHFrameMixin:Stop()
    self:UnregisterRuntimeEvents()
    if self.detectTimer then
        self.detectTimer:Cancel()
        self.detectTimer = nil
    end
    self.castNotInterruptible = nil
    self.debugMode = nil
    self:SetShown(false)
end

function FIHFrameMixin:Reload()
    self:Stop()
    self.db = addon.db.profile
    if self.db.enabled then
        self:Start()
    end
end

--[[------------------------------------------------------------------------]]--
--  Event Handler
--[[------------------------------------------------------------------------]]--

function FIHFrameMixin:OnEvent(event, ...)
    if event == "PLAYER_LOGIN" then
        self:Initialize()
        return
    end

    local method = EventDispatch[event]
    if method then
        self[method](self, ...)
    end
end
