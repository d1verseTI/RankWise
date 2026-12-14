# RankWise

A World of Warcraft addon for the **Forever** client (Interface 16001). It shows which rank of each damage and healing spell is the wise pick, using your current spell power, healing bonus and crit. It's for mana users: priests, mages, warlocks, druids, shamans and paladins.

Formerly **SpellEfficiency**. The rogue/energy part, the action bar glow and the next-spell icon were removed, so the addon is now only about spell ranks.

## Features

- **Rank table** (`/rw`): Damage and Healing tabs with one row per spell. Click a spell to see all its ranks with average amount per cast, cast time, amount per second, mana cost and amount per mana. Scroll with the mouse wheel.
- **Picks for every spell**:
  - **Max**: the top rank, the most per cast.
  - **Most efficient**: the rank with the most damage or healing per mana.
  - **Balanced**: the most efficient rank that still does at least 75% of the top rank's amount (adjustable).
  - **Obsolete**: another rank of the same spell does more for the same or less mana.
  - **Smaller, cheaper**: a lower rank that's still useful, for example a small heal.
- **Overall picks**: the spell and rank with the most damage or healing per mana, and per second.
- **Spell tooltips**: on the spellbook and action bars, a tooltip shows that rank's numbers and how it compares with the max and most efficient ranks. Obsolete ranks say which rank to use instead. Single-target heals show how much missing health the rank is the cheapest cover for, so you don't spend mana on overhealing.

## How the numbers work

Base amounts come from the spell tooltips. The addon adds your bonus using classic spell-power coefficients: cast time / 3.5, duration / 15 for heals and damage over time, a split for spells that do both, and 1/3 for area spells. Crits count at 150%.

By default it uses the classic low-level penalty: spells learned before level 20 get less bonus. `/rw tbc` also applies the TBC rule, where a rank loses bonus once you're more than 5 levels past the next rank.

Talents the tooltip doesn't show, hit chance, resistances and overhealing are ignored. Treat it as a guide, not a simulator.

## Commands

| Command | Does |
|---|---|
| `/rw` | Toggle the rank table |
| `/rw damage` / `/rw heal` | Open the table on the Damage or Healing tab |
| `/rw tips` | Toggle the tooltip advice |
| `/rw balanced <30-95>` | % of the top rank's amount the balanced pick must reach (default 75) |
| `/rw tbc` | Toggle the TBC lower-rank penalty |
| `/rw reset` | Restore defaults |

## Install

Copy the `RankWise` folder into `World of Warcraft\_forever_\Interface\AddOns\` and restart the game or `/reload`. If you had SpellEfficiency, delete its folder.

## License

MIT. See [LICENSE](LICENSE).

## Contact

- Bugs and feature requests: open an issue on this repository.
- Anything else, including work enquiries: [d1verseti.gg@gmail.com](mailto:d1verseti.gg@gmail.com)
