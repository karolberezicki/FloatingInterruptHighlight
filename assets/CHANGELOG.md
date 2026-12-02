# Changelog

Newest first. Entries for 1.4.0 and 1.5.0 are their release notes. Earlier entries are reconstructed from the repository's commit history. Dates are release commit dates.

## 1.5.0 (2026-12-02)

- Updated for WoW 12.1.7.
- Fixed Lua errors in the settings window on WoW 12.1 when its checkboxes were displayed, unless another addon had already loaded newer Ace3 libraries.
- Updated libraries: Ace3 r1403. This also fixes slider values sometimes showing blank in the settings window.

## 1.4.0 (2026-10-07)

- Updated for WoW 12.1.5.
- Added an out-of-range warning: the icon turns red while the enemy is out of range of your interrupt. Turn it off with **Out-of-Range Tint**.
- Added **Highlight Important Casts**: casts the game marks as important (for example, lethal if not interrupted) get a red glow. The new **Important Casts Only** option ignores every other cast (off by default).
- If your focus target dies, the addon goes back to watching your current target.
- The glow now appears only once your interrupt is actually ready. During the greyed-out almost-ready preview, the icon no longer glows.
- The cast timer is easier to read: tenths of a second in the last 10 seconds, whole seconds before that. Very long casts no longer show oversized numbers.
- The global cooldown no longer affects the icon, so it won't grey out or flicker while you cast other spells.
- Better performance: the game itself now updates the cast timer, and cooldown updates for unrelated spells are skipped.

## 1.3.0 (2026-08-26)

- Updated for WoW 12.1.0.
- Added **Almost-Ready Preview** (on by default): the icon shows greyed out during the last 1.5 seconds of your interrupt's cooldown and colors in when it's ready.
- The icon now appears the moment your interrupt comes off cooldown during a cast, without waiting for the enemy's next cast event.
- Warlocks: the interrupt now follows your active demon through Command Demon (Spell Lock or Axe Toss). No icon shows while your current demon has no interrupt.
- Empowered casts, such as an enemy Evoker's, are now tracked.
- Turning off **Enable Glow** no longer hides the cast timer. Use **Hide Cast Timer** for that.
- Added `/fih debug`, a preview mode that shows the icon and glow without an enemy cast.
- Interrupt detection after talent, specialization and pet changes is more reliable.
- Fixed disabling the addon not sticking while the icon was locked, and switching to a disabled profile turning the addon back on.
- Fixed a Lua error when logging in or reloading while an enemy was casting.
- Fixed the cooldown swipe being out of date when the icon appeared.
- Better performance: the addon now only listens to casts from your target and focus.

## 1.2.0 (2026-08-25)

- Added **Hide Cast Timer**: removes the cast countdown from the icon while keeping the glow.

## 1.1.0 (2026-07-30)

- TOC update for WoW 12.0.7 and 12.1.0.
- Added focus target tracking: if you have a focus target, the addon watches your focus instead of your current target, so you can kick one enemy while attacking another. Turn on **Ignore Focus Target** to always track your current target.

## 1.0.6 (2026-03-18)

- TOC update for WoW 12.0.5.
- Added **Enable Glow**, to turn the glow animation off.
- The icon no longer appears for casts from friendly units.
- The cooldown swipe now uses the game's cooldown duration API.

## 1.0.5 (2026-03-11)

- Settings are now saved per character by default, so switching characters no longer overwrites them. Characters on the shared "Default" profile move to their own profile automatically and keep their settings.

## 1.0.4 (2026-02-16)

- The icon now uses your interrupt's actual cooldown from the game instead of a fixed estimate, so talents and other cooldown reductions are taken into account.
- When a talent or effect replaces your interrupt with another version, the icon now shows the version you actually cast.

## 1.0.3 (2026-02-10)

- Added the Command Demon and Grimoire of Sacrifice versions of the Warlock interrupts (Spell Lock and Axe Toss).
- Fixed the Evoker Quell cooldown: 20 seconds, not 40.
- Using a pet interrupt now starts its cooldown on the icon.
- The icon now appears 0.2 seconds before your interrupt comes off cooldown, to allow for reaction time.
- If your interrupt comes off cooldown during a cast, the icon now appears mid-cast.

## 1.0.2 (2026-02-09)

- TOC update for WoW 12.0.1.
- Removed unused library files, making the download smaller.

## 1.0.1 (2026-02-09)

- Fixed Lua errors from combat values the game now hides from addons. The locked icon now shows when your interrupt is ready, instead of when it would be ready before the cast ends, and the cooldown swipe comes from the addon's own tracking.

## 1.0.0 (2026-02-08)

- First release, for WoW 12.0.0: a movable icon showing your class's interrupt that glows when your target casts an interruptible spell, with a color-coded cast timer, cooldown swipe, Masque support and profiles. While locked, the icon stays hidden unless your interrupt will be ready before the cast ends. Pet interrupts (Spell Lock, Axe Toss) are supported. Settings open with `/fih`, from the Addon Compartment or from the AddOns settings.
