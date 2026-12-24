# V1.17.0 — weapon enhancement +50

Apply `weapons-v117.sql` after the V1.16 cloud-save migration, then publish the matching frontend. This migration replaces only the forge dispatch function. Existing enhancement levels, inventory, materials, request receipts and run rewards are unchanged.

- Maximum enhancement: +50.
- Target-level chance: `round(100 - (target - 1) * 90 / 49)` percent; +1 100%, +10 83%, +20 65%, +30 47%, +40 28%, +50 10%.
- Failure consumes the listed materials and preserves the current level. Costs retain the existing formula.
- Weapon effects from +0 through +10 are unchanged. Beyond +10, fang/horn damage increases by 0.1 each level; the core/horn cooldown reduction increases by 0.25 percentage points per level. At +50, fang adds 10 damage, horn adds 11 dash damage with a 30% cooldown reduction, and the core reduces roar cooldown by 35%.
- Online upgrades still roll on the server, with revision checks and idempotent receipts. Existing pending requests retain their already recorded results, even if they used the old probability table.
- Reload older clients before continuing above +10, so the UI can display the new levels.

The PostgreSQL tests in `tests/forge-server.cjs` now apply both migrations and cover all fifty rates, +50 max, preserved existing records, success/failure and retry semantics. Local frontend tests cover all fifty probability boundaries, unchanged earlier effects, max-level UI and multi-device +50 round trips. Production +49/+50 and replay checks were run in a rolled-back transaction.
