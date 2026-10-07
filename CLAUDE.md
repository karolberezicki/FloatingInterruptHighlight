# FloatingInterruptHighlight — Developer Reference

World of Warcraft addon (Interface 120100, 120105). Floating icon that shows the player's interrupt spell and highlights when the tracked unit (focus target if set, otherwise the main target) casts an interruptible spell.

## File Structure

```
FloatingInterruptHighlight/
├── FloatingInterruptHighlight.toc      # Addon metadata, load order
├── Core.lua                            # AceAddon init, options panel, slash commands
├── FloatingInterruptHighlight.xml      # Frame templates (FIHFrame + GlowOverlay + IconDesat)
├── FloatingInterruptHighlight.lua      # Frame behavior (two mixins, event handling)
└── Libs/
    ├── LibStub/
    ├── CallbackHandler-1.0/
    ├── AceAddon-3.0/
    ├── AceDB-3.0/
    ├── AceDBOptions-3.0/
    ├── AceConfig-3.0/                  # Includes Registry, Dialog, Cmd
    ├── AceConsole-3.0/
    ├── AceEvent-3.0/
    ├── AceGUI-3.0/
    └── Ace3.xml                        # Library loader
```

## Architecture

### Load Order

1. `LibStub` + `Ace3.xml` — library bootstrap
2. `Core.lua` — creates AceAddon, registers DB defaults, builds options panel
3. `FloatingInterruptHighlight.xml` — creates the `FIHFrame` global frame, applies mixins
4. `FloatingInterruptHighlight.lua` — loaded via the XML `<Script>` tag; defines the two mixins as file locals and publishes them as `addon.Mixins` before XML instantiation resolves them and triggers `OnLoad`

### Two Mixins

Neither mixin is a global: the XML applies them with the 12.1 `<Mixins><Mixin key="Mixins.Frame" source="local"/></Mixins>` element, which resolves the key in the private addon table. They are nested under `addon.Mixins` because that table is also the AceAddon object (`Core.lua` passes it to `NewAddon`, which returns the same table).

**`FIHGlowMixin`** — Applied to the `GlowOverlay` child frame. Manages the proc-style glow animation (FlipBook), the color-coded cast timer, and the addon's **throttled driver**: a permanent XML-installed `OnUpdate` with a 0.1s accumulator (`DRIVER_INTERVAL`). The engine only runs `OnUpdate` while the frame is visible (the documented `Frame:SetOnUpdateMode` default, `RunWhenVisible`), and the overlay is shown exactly while a cast is being displayed — so visibility itself is the driver's install/remove mechanism and idle costs nothing. Each tick only calls the parent's `OnDriverTick()`.

The cast timer is a `DurationTextBinding` (12.0.7) built in `OnLoad`: the engine updates `Timer`'s text and color from the cast's duration object with no Lua per tick. It takes `timerFormatter` (a `NumericRuleFormatter`: tenths below 10s, whole seconds from 10s, `*` from 100s, both steps rounding down so the countdown never jumps back up at a breakpoint), `SetTextColorCurve(timerColorCurve, RemainingDuration)` (red → yellow → white), `SetUpdateInterval(DRIVER_INTERVAL)` (the default is undocumented) and `SetExpiredText("")` (a late stop event leaves no "0.0"). `StartTimer` runs `SetDuration` → `SetEnabled(true)` → `UpdateFontString()` → `Show()`, so the previous cast's text never flashes at reveal; `UNIT_SPELLCAST_DELAYED` simply re-sets the fresh duration object. `StopTimer` disables the binding. The binding replaced a Lua `SetFormattedText` timer once ActionBarInterruptHighlight showed the formatter fixes overflowing numbers on long boss channels.

`Update(shown, notInterruptible, duration, isImportant)` is the single entry point: `shown` means "a cast is being displayed" (always `true` from a detected cast — NOT gated on `showGlow`). The glow (`SetGlowEnabled`, from `db.showGlow`) and the timer (`SetTimerEnabled`, from `db.hideCastTimer`) toggle **independently**; `SetGlowEnabled` also hides the `ProcLoopFlipbook` texture because a stopped-but-shown FlipBook renders its first atlas cell. `StartAnim` guards with `IsPlaying()` — calling `Play()` on a playing loop restarts it from frame 0. `SetImportantMode(highlight, only)` (from `ApplyOptions`) controls the important-cast glow tint and the "important only" overlay gate; `SetGlowAlpha(alpha)` sets the flipbook texture's readiness alpha (the timer stays visible) and caches it in `self.glowAlpha` (initialized to 1 in `OnLoad`; may be a secret, so it is never `or`-defaulted), because `Update`'s vertex-color tint overwrites the texture's alpha and must re-apply it (see "Vertex Color Carries Alpha").

**`FIHFrameMixin`** — Applied to the main `FIHFrame`. Handles interrupt spell detection, cast state tracking, cooldown management, visibility logic, range tint, dragging, debug preview, and option application.

### Lifecycle

```
OnLoad → RegisterEvent("PLAYER_LOGIN") + Masque setup
  ↓
PLAYER_LOGIN → Initialize() → Start() if db.enabled, else Stop()
  ↓
Start()  = RegisterRuntimeEvents → ApplyOptions → DetectInterruptSpell
Stop()   = UnregisterRuntimeEvents + cancel detect timer + clear cached state + hide
Reload() = Stop → rebind db → Start() only if the new profile is enabled
```

`Start()`'s internal order is load-bearing: `ApplyOptions()` runs before `DetectInterruptSpell()` so the readiness curve and overlay state exist before the first possible `ShowForCast` (login or `/reload` during a hostile cast). `Stop()` unregisters every runtime event (per-event `UnregisterEvent`, never `UnregisterAllEvents`, which would kill `PLAYER_LOGIN` in pre-login edge cases) — a disabled addon does zero event work and cannot be resurrected by cast events (`ShowForCast` also has a defensive `db.enabled` guard).

`Core.lua:OnInitialize()` creates the AceDB (per-character profiles by default) and calls `FIHFrame:OnAddonLoaded()` to hand the profile reference to the frame before any events fire. A one-time migration moves existing characters off the shared "Default" profile to per-character profiles, copying settings from "Default" if present.

## Key Patterns

### Blizzard Secrets

Three pieces of combat data are protected as "secrets" (since 12.0):

1. **`notInterruptible`** — returned by `UnitCastingInfo`/`UnitChannelInfo` but cannot be used in show/hide branching. Handled with `SetAlphaFromBoolean(notInterruptible, 0, alpha)` which sets alpha to 0 (invisible) for uninterruptible casts and `alpha` (visible) for interruptible casts without conditional logic. `ReadCast` uses `type(name) ~= "nil"` (not truthiness) for the cast-name checks and normalizes a nil `notInterruptible` to `false` — both defensive patterns against future secretization. The secret is **cached** on the frame (`self.castNotInterruptible`) so driver ticks can re-apply it between events — secrets legally survive storage in Lua variables across frames (pattern proven by NameplateInterrupt). Every cast event, including the `INTERRUPTIBLE`/`NOT_INTERRUPTIBLE` mid-cast flips, refreshes the cache; `HideForCast`/`Stop` clear it.

2. **Cast spell ID → importance** — the cast's spell ID is secret, so `C_Spell.IsSpellImportant(spellID)` ("lethal if not interrupted"; the flag behind Blizzard's own "highlight important casts") returns a secret boolean. It is only queried when an important-cast option is on, cached as `self.castImportant`, and consumed through secret-aware setters: `ProcLoopFlipbook:SetVertexColorFromBoolean` for the red glow, `C_CurveUtil.EvaluateColorValueFromBoolean` for the "important only" alpha gate.

3. **Interrupt cooldown** — `C_Spell.GetSpellCooldown()`'s times are secret while cooldowns are restricted (only its `isActive`/`isEnabled`/`isOnGCD` flags are `NeverSecret`, and `isOnGCD` is documented as trustworthy only inside `SPELL_UPDATE_COOLDOWN`), but `C_Spell.GetSpellCooldownDuration(spell, ignoreGCD)` returns a duration object with the real cooldown. FIH always passes `ignoreGCD = true` (`IGNORE_GCD`): with the GCD included, an on-GCD interrupt reads as "1.5s from ready" during every GCD. The duration object's methods (`:GetRemainingDuration()`, `:EvaluateRemainingDuration(curve)`, …) return secret values that can be passed to secret-aware APIs like `SetAlpha`, `SetAlphaFromBoolean`, and `Cooldown:SetCooldownFromDurationObject`.
   - `CreateCdReadyCurve(alpha, almostReady)` builds a curve that evaluates to `alpha` when the cooldown has ≤ threshold remaining and 0 above it. The threshold is `REACTION_TIME` (0.2s), widened to `ALMOST_READY_TIME` (1.5s) when the almost-ready preview is on. The user's `db.alpha` is baked into the curve because secret values cannot be used in arithmetic with regular numbers. Rebuilt in `ApplyOptions()`.
   - `desatCurve` (constant, file scope) drives the `IconDesat` texture: alpha 1 while the interrupt has > 0.3s remaining, 0 at ≤ 0.2s. Combined with the widened readiness curve, the icon appears **desaturated** while the interrupt is 1.5–0.3s from ready and **colors in** at ≤ 0.2s. Texture alpha multiplies frame alpha, so no db value is baked in.
   - `readyCurve` (constant) is `desatCurve`'s complement and drives the glow texture's alpha, so the glow starts exactly when the icon colors in — the desaturated almost-ready window shows no glow.
   - `RefreshCastAlpha()` re-queries `GetSpellCooldownDuration` on **every** call (a cached duration object goes stale the moment the interrupt is used), evaluates the curves into frame, desaturation and glow alphas, chains the optional "important only" gate through `EvaluateColorValueFromBoolean` (applied only when `castImportant` is a boolean — a nil would error), and finally combines with `SetAlphaFromBoolean(castNotInterruptible, 0, alpha)`.
   - `OnDriverTick()` (0.1s) calls `RefreshCastAlpha()` in locked mode so the reveal never depends on an event firing, and refreshes the range tint in both modes.
   - `UpdateCooldown()` passes the duration object directly to `Cooldown:SetCooldownFromDurationObject(cdDuration)` to drive the cooldown swipe display. It is `IsShown()`-guarded, so `ShowForCast` re-runs it on the hidden → shown transition (the swipe would otherwise be stale at reveal).

Non-secret values the code branches on: `numEmpowerStages` (`UnitChannelInfo`'s 10th return, `NeverSecret`), the `SPELL_UPDATE_COOLDOWN` payload, `C_Spell.IsSpellInRange`/`SpellHasRange`, and `UnitIsDead`. The range tint still goes through `SetVertexColorFromBoolean` and the payload filter checks `issecretvalue` first, so neither breaks if Blizzard ever secretizes them.

### Vertex Color Carries Alpha

On a texture, the vertex color's alpha **is** the texture's alpha. Blizzard's region docs show it: `GetVertexColor`'s fourth return shares `Enum.SecretAspect.Alpha` with `GetAlpha`, and both `SetVertexColor` and `SetVertexColorFromBoolean` write that aspect. So any vertex-color call with an RGBA color (or a 3-argument `SetVertexColor`) also resets the alpha. Never vertex-color a texture whose alpha the code drives, or re-apply the alpha right after:
- `IconDesat` (desaturation alpha from `RefreshCastAlpha`) is never tinted; the range tint goes on `Icon` only. Tinting it pinned the desaturated copy at alpha 1 over the colored icon, so the icon stayed greyed out.
- `ProcLoopFlipbook` (readiness alpha) is tinted for important casts, and `Update` re-applies the cached `glowAlpha` right after the tint.
- Frame alphas (`FIHFrame`, `GlowOverlay`) are unaffected; frames have no vertex color.

### Interrupt Spell Detection

`InterruptSpellIDs` is a flat ordered list of player-castable class interrupt IDs, probed with `C_SpellBook.IsSpellInSpellBook()` (first known wins) and resolved through `C_Spell.GetOverrideSpell()`. **Warlocks are special-cased first**: their interrupts are the override spells of Command Demon (119898) — the spell the *player* casts to order the pet — so detection resolves `GetOverrideSpell(119898)` and accepts it only if it lands in `CommandDemonOverrides` (Spell Lock 119910/132409, Axe Toss 119914). With no pet out (or a pet without an interrupt), the acceptance guard correctly reports no interrupt. The rescan is non-flickering: state and textures are only touched when the detected spell actually changed. Alongside `interruptSpellID` (the override) detection stores `interruptBaseSpellID` (the probed ID, or 119898 for warlocks — the case where override ≠ base, which `SPELL_UPDATE_COOLDOWN` may report) and `interruptHasRange` (`C_Spell.SpellHasRange`).

Re-detection is **debounced**: `SPELLS_CHANGED`, `UNIT_PET` (player), `PLAYER_SPECIALIZATION_CHANGED` (player), and `TRAIT_CONFIG_UPDATED` all route to `QueueDetectInterruptSpell()`, which coalesces bursts into one `C_Timer.NewTimer(0.5)` run (the spellbook is not settled the moment talent events fire; `NewTimer` so `Stop()` can cancel it). The timer callback re-runs detection plus `UpdateCastState`/`UpdateCooldown`.

### Visibility Model

- **Unlocked** — frame is always visible with mouse enabled for dragging
- **Locked** — frame is hidden by default, shown when the tracked unit is casting. Alpha is controlled by secrets: `notInterruptible` (0 if uninterruptible), cooldown readiness via `cdReadyCurve`, and — with "Important Casts Only" — the cast's importance. With the almost-ready preview (default on) the frame is visible desaturated, without glow, for the last 1.5s of the interrupt cooldown, coloring in and glowing when ready; with it off, the frame is invisible until ≤ 0.2s remains.

`ShowForCast`/`HideForCast` are no-ops when unlocked (so dragging isn't disrupted by cast events). `UpdateVisibility` falls through to `UpdateCastState()` in unlocked mode too, so mid-cast option changes refresh the glow/timer overlay in both modes. The overlay applies the "important only" gate itself, so unlocked mode also highlights only important casts.

**Range tint** — `RefreshRangeTint(unit)` tints `Icon` (never `IconDesat`, see "Vertex Color Carries Alpha") with the Blizzard Cooldown Manager's out-of-range color while `C_Spell.IsSpellInRange(interrupt, unit)` is false (nil counts as in range; spells without range are never tinted). It runs on cast show and every driver tick in both lock modes, and resets to white when a cast is cleared, in debug mode, and in `ApplyOptions`.

### Cast State Detection

`GetTrackedUnit()` resolves which unit to watch: `"focus"` when a living focus exists (`UnitExists("focus") and not UnitIsDead("focus")`) and `db.ignoreFocus` is off, otherwise `"target"`. Focus tracking is exclusive — while a living focus exists, main-target casts are ignored entirely (the "Ignore Focus Target" option disables this and always tracks the target). Resolution is on-demand (no cached tracked unit), so focus changes, focus deaths and profile switches need no invalidation.

`ReadCast(unit)` (file local) returns the unit's hostile cast as `duration, notInterruptible, spellID`, or nothing: it filters friendly units with `UnitCanAttack("player", unit)`, then checks `UnitCastingInfo` then `UnitChannelInfo`. Durations come from `UnitCastingDuration` and, for channels, `UnitEmpoweredChannelDuration(unit, true)` only when `numEmpowerStages > 0` (the branch Blizzard's own cast bar uses) with a `UnitChannelDuration` fallback — empowered casts report through `UnitChannelInfo` but carry their own duration object (and fire the `UNIT_SPELLCAST_EMPOWER_*` events, which are registered). Nil-guarded against race conditions where the cast ends between the info and duration calls.

`UpdateCastState()` has one show path and one hide path. On a cast it records `castUnit`, then calls `ShowForCast()` — visibility is determined by alpha (via secrets), not by show/hide branching — plus `GlowOverlay:Update(true, …)` and `RefreshRangeTint(unit)`. Every other exit (no cast, no detected interrupt) goes through `ClearCast()`, which clears `castUnit`, hides, and resets the tint; debug mode clears `castUnit` and applies the preview.

`OnUnitCastEvent` re-evaluates for the tracked unit (focus exclusivity) **or** the unit whose cast is on display: a focus that just died is no longer tracked, but its STOP must still clear the icon. Target casts take over on the next event; a target cast already in flight when the focus dies is picked up on its next event.

### Debug Preview

`/fih debug` toggles a session-only mode that force-shows the frame and glow through the real display pipeline (`SetAlphaFromBoolean(false, 0, db.alpha)` — plain booleans are legal in secret-aware setters; no cast timer since there is no duration object; full glow alpha, no range or important tint). Secret-driven alpha cannot be reproduced on demand otherwise. `UpdateCastState`/`UpdateVisibility` re-apply the preview while it's active (so option sliders live-preview), `OnDriverTick` does nothing, and `Stop()` (disable, profile switch) clears the flag.

### Masque Integration

Optional. On `OnLoad`, if Masque is present:
- Snapshots existing regions into `__baselineRegions` (the XML-created `IconDesat` is inside the snapshot, so Masque-disable cleanup never hides it)
- Creates a Masque group with custom type `"FIH"` providing `Icon` + `Cooldown`
- Registers a callback to re-apply options and hide rogue Masque regions on disable
- When Masque is active, native border rendering is bypassed and `IconDesat` copies the skinned `Icon`'s texcoords after `ReSkin()`; when disabled, border falls back to `BackdropTemplate`

### Options Panel (Core.lua)

Built with AceConfig-3.0. Sections: General (enabled, locked, cooldown swipe, glow toggle, hide cast timer, ignore focus target, almost-ready preview, out-of-range tint, highlight important casts, important casts only), Display (icon/border), Cooldown, Position (strata/anchor/parent), Profiles. The border section shows a Masque override warning and hides color/thickness when Masque is active via `IsMasqueActive()`. The enabled toggle calls `Start()`/`Stop()`; every other setter (and `/fih lock`/`unlock`) funnels through `ApplyOptions()`. (ActionBarInterruptHighlight tried Blizzard's native Settings API and reverted it for tainting action bars — stay on AceConfig.)

## Events

All runtime events are registered in `Start()` and unregistered in `Stop()`. `OnEvent` dispatches through the `EventDispatch` table (event → method name); `PLAYER_LOGIN` is the only special case.

| Category | Events | Registration | Handler |
|----------|--------|--------------|---------|
| Cast tracking | `UNIT_SPELLCAST_START/STOP/DELAYED/FAILED/INTERRUPTED/INTERRUPTIBLE/NOT_INTERRUPTIBLE`, `UNIT_SPELLCAST_CHANNEL_START/STOP/UPDATE`, `UNIT_SPELLCAST_EMPOWER_START/STOP/UPDATE` | `RegisterUnitEvent(e, "target", "focus")` | `OnUnitCastEvent` → `UpdateCastState()` (only for the tracked unit or the displayed cast's unit) |
| Cast tracking | `PLAYER_TARGET_CHANGED`, `PLAYER_FOCUS_CHANGED` | `RegisterEvent` | `UpdateCastState()` |
| Spell detection | `SPELLS_CHANGED`, `TRAIT_CONFIG_UPDATED` | `RegisterEvent` | `QueueDetectInterruptSpell()` (0.5s coalesced debounce) |
| Spell detection | `UNIT_PET` | `RegisterUnitEvent(e, "player")` | `QueueDetectInterruptSpell()` |
| Spell detection | `PLAYER_SPECIALIZATION_CHANGED` | `RegisterEvent` | `OnSpecializationChanged` (filters `unit == "player"`) |
| Cooldown swipe | `SPELL_UPDATE_COOLDOWN` | `RegisterEvent` | `OnSpellUpdateCooldown` → `UpdateCooldown()` only when the payload names the interrupt (override or base ID) or is nil ("all cooldowns") — mirrors Blizzard's CooldownViewer `NeedsCooldownUpdate`, so per-spell events for other spells (including GCD starts) are dropped. Readiness alpha is driven by the 0.1s driver, not this event |

`RegisterUnitEvent` means casts from nameplates, party, and raid units never reach Lua at all.

## Saved Variables

`FloatingInterruptHighlightDB` — AceDB-3.0 format. Profile defaults:

```lua
{
    enabled = true,
    locked = false,
    iconSize = 48,
    alpha = 1,
    showGlow = true,
    hideCastTimer = false,
    ignoreFocus = false,
    showAlmostReady = true,
    rangeTint = true,
    highlightImportant = true,
    importantOnly = false,
    cooldown = { showSwipe = true, edge = true, bling = true, HideNumbers = false },
    border = { thickness = 2, color = { r = 0, g = 0, b = 0 } },
    position = { strata = 3, parent = "UIParent", point = "CENTER", relativePoint = "CENTER", X = 0, Y = 0 },
}
```

## Slash Commands

- `/fih` — open settings
- `/fih lock` / `/fih unlock` — toggle/set lock state
- `/fih toggle` — enable/disable
- `/fih reload` — restart the addon
- `/fih debug` — toggle the visual test mode (forces icon + glow visible; session-only)

## Known Limitations

- **Single interrupt** — Only tracks one interrupt per character (first known from the ordered list). Classes with two interrupts (e.g. Druid with both Skull Bash and Solar Beam) will only track one.
- **Pet interrupt staleness** — Warlock detection re-runs on `UNIT_PET`, which fires on summon/dismiss; a pet dying mid-fight may not fire it, leaving the Command Demon resolution stale until the next detection trigger.
- **Pet interrupt range** — The range tint checks the player's Command Demon override; if the client reports no range for it, warlocks simply get no tint.
- **No range tint while almost ready** — During the desaturated almost-ready window the untinted `IconDesat` copy covers the icon, so the red out-of-range tint only shows once the interrupt is ready.
- **Dead focus handover** — No health/death events are registered: when the focus dies, target casts take over on the next target or focus event, so a target cast already in progress at that moment is shown from its next event on.
- **Important casts depend on Blizzard's flag** — "Important Casts Only" shows nothing for casts `C_Spell.IsSpellImportant` doesn't mark.
- **Hide Cooldown Numbers while locked** — Meaningful only within the almost-ready window: with `showAlmostReady` on, the frame is visible (desaturated) for the last 1.5s of the interrupt cooldown, which is when the swipe and countdown numbers render in locked mode. With the preview off, the frame's alpha is 0 for the entire cooldown and the option has no visible effect there. The number visible on the icon during a cast is `GlowOverlay.Timer` (the cast countdown), controlled separately by `hideCastTimer`.
