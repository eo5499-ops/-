# V1.16.0 weapon cloud save

Apply `supabase/weapons-v116.sql` to the existing game project before publishing the updated `index.html`. Requires the existing V1.7 player/run schema and V1.9.1 tester isolation tables. No existing player, run, cosmetic, points or XP data is deleted or recalculated.

## Release order

1. With project-owner database access, inspect the existing player/run/tester tables against the migration prerequisites.
2. Run the SQL migration and confirm the final `V1.16.0 weapon cloud save ready` result.
3. Publish the frontend only after the authenticated `rex_forge` RPC is available.
4. On the device that contains the old weapon record, sign in once. If the cloud inventory is still unused, the bounded, account-specific legacy record is imported once. The old local file remains as a backup.
5. Sign in on another device and check the weapon, enhancement level and materials. Further updates use the cloud record, never overwrite it from an old local copy.

## Behavior

- Signed-in players: inventory and materials are held in private, RLS-enabled tables; the authenticated RPC authorizes using `auth.uid()`.
- Upgrade rolls, spending and result persistence occur in one transaction. Request UUIDs make retries return the original result, with the latest inventory.
- Revision checks reject stale changes from another device. Equipment is refreshed before each game, and cannot be changed while a server run is active.
- Actual material drops are credited only against an owned, settled, noncancelled server run, once per run. Requested quantities are bounded by the settled score. This inherits the game's existing client-reported-score trust model; it is not server-simulated anti-cheat.
- Legacy import necessarily accepts the prior browser-authoritative record. It is bounded to the previous numeric limits, accepted only once before cloud progression, and recorded in the request audit table. This does not prove historical local progress was unmodified.
- Guest/test accounts retain their previous local/isolated behavior. Guest saves are not silently assigned to an online account.
- If cloud synchronization fails, online weapon changes and starting a new online run are blocked until recovery. A successful score settlement is cached while materials retry, so it need not be submitted again.

## Validation

Run `npm install` in `tests/`, then `npm run test:forge`. The test uses isolated embedded PostgreSQL fixtures, not production credentials or data. It covers migration replay, account access, bounded one-time import, revision conflicts, all ten probabilities, failed attempts, request replay without reroll or double charge, settled-run rewards, tester exclusion and role permissions.

Additional local integration tests exercised the actual frontend JavaScript against PostgreSQL using two simulated devices, including a response lost after commit, page reload/retry, weapon snapshots and stale legacy saves. Production execution and real-device synchronization still require project access and release verification.
