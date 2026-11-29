## 1.4.0

**New**
- **Out-of-range warning**: the icon turns red while the enemy is out of range of your interrupt (can be turned off in settings).
- **Important casts**: casts the game marks as important (for example, lethal if not interrupted) get a red glow. A new **Important Casts Only** option ignores every other cast (off by default).
- **Focus fallback**: if your focus target dies, the addon goes back to watching your current target.

**Improved**
- The glow now appears only once your interrupt is actually ready. During the greyed-out "almost ready" preview the icon no longer glows.
- The cast timer is easier to read: tenths of a second in the last 10 seconds, whole seconds before that. Very long casts no longer show oversized numbers.
- The global cooldown no longer affects the icon, so it won't grey out or flicker while you cast other spells.
- Better performance: the cast timer is now updated by the game itself, and cooldown updates for unrelated spells are skipped.
- Updated for patch 12.1.5.
