# Admin storage tab

Status: implemented, 2026-12-29. Spec review: 1 round, minor findings only. Implementation review: 1 round, minor findings only. Simulator and post-deploy checks open.

## Goal

An admin can see in the app how much R2 storage the family uses, what it costs, and who uses it.

## Decisions (owner, 2026-12-29)

| Topic | Decision |
|---|---|
| Top of the tab | A bar of the used space against the 10 GB free tier. Above 10 GB, show the monthly cost. |
| Kinds | One row for videos and one row for photos, each with count and total size. |
| Users | Each user with the count and size of their videos and photos. No size for each file. |
| Warning | At 80% of the free tier, tell the admin to plan the move to Backblaze B2 (proposed by Claude, accepted by the owner). |
| Avatars | No row. The bar includes them (decided by Claude, owner can override). |
| Which users | Only users with content in R2, demo users included, because their files use real storage (decided by Claude, owner can override). |
| Cost label | "storage cost". Class A and Class B operations are not included (decided by Claude, owner can override). |

## Prices (Cloudflare R2 pricing page, read 2026-12-29)

- Standard storage: $0.0185 per GB-month. The free tier is 10 GB-month.
- Cloudflare bills the average of the daily peak over 30 days, and rounds up to the next GB-month.
- The page does not define 1 GB. The code uses 10^9 bytes, so the warning comes a little early.

The tab shows "about" for the cost, because it uses the size now and not the 30-day average.

Known limit: the free tier covers the whole Cloudflare account. The Worker sees only `familygram-media`. If the account has other buckets, the bar shows too much free space.

## Scope

In scope: `GET /admin/storage`, a pure summary function, `ApiClient.adminStorage`, models, and a "Storage" tab in the admin panel.

Out of scope: D1 size, the move to B2, history or charts, and a size for each file.

## Design

### 1. Summary function (`backend/src/media.ts`)

`summarizeStorage(objects: { key: string; size: number }[])` is a pure function. It returns:

```ts
{
  totalBytes: number;
  videos: { count: number; bytes: number };
  photos: { count: number; bytes: number };
  users: Map<string, { videos: { count: number; bytes: number }; photos: { count: number; bytes: number } }>;
}
```

Rules:

1. `totalBytes` is the sum of all objects.
2. A key `posts/<user_id>/<file>` is a post file. Other keys (`avatars/...` and any other) count only in `totalBytes`.
3. The item name of a post file is `<file>` without the extension and without a `_thumb` suffix. All files with the same `<user_id>` and item name are one item. Examples: `abc.webp` and `abc_thumb.webp` are one photo. `abc.mp4` and `abc_thumb.webp` are one video. Old keys `<post_id>_<idx>.jpg` follow the same rule.
4. An item with a `.mp4` file is a video. Other items are photos. The size of an item is the sum of its files, so a video includes its cover.
5. A staged upload that has no post yet still counts. `sweepPendingMedia` deletes it only at the next upload of the same user after 24 h, so it can stay forever.
6. A count is the number of R2 items, not the number of posts in the feed. A failed delete can leave a lone file, for example a video cover without its `.mp4`. That file counts as one photo.

### 2. Worker route `GET /admin/storage` (`requireAdmin`)

1. List the bucket with `c.env.MEDIA.list({ cursor, limit: 1000 })` until `truncated` is false. Collect `{ key, size }`.
2. Call `summarizeStorage`.
3. Read `SELECT id, display_name FROM users`.
4. Compute the cost on the Worker, so a price change needs only a Worker deploy:
   - `FREE_TIER_BYTES = 10e9` and `PRICE_PER_GB_MONTH = 0.0185`, with a comment that names the pricing page and the date.
   - `over_bytes = max(0, total - FREE_TIER_BYTES)`.
   - `monthly_cost_usd = ceil(over_bytes / 1e9) * PRICE_PER_GB_MONTH`.
5. Return:

```json
{
  "total_bytes": 250000000,
  "free_tier_bytes": 10000000000,
  "over_bytes": 0,
  "monthly_cost_usd": 0,
  "videos": { "count": 20, "bytes": 150000000 },
  "photos": { "count": 300, "bytes": 100000000 },
  "users": [
    { "id": "…", "display_name": "…", "videos": { "count": 12, "bytes": 90000000 }, "photos": { "count": 180, "bytes": 60000000 } }
  ]
}
```

`users` holds only user ids that have post files. It is sorted by total bytes, largest first. A user id with no `users` row (a deleted account whose R2 cleanup failed) has `display_name: null`.

Load: a bucket with fewer than 1,000 objects needs one list call. At 10,000 objects it is 10 calls. This is fine for an admin screen that opens a few times a month.

### 3. Mobile

1. Models (`mobile/lib/models/models.dart`): `StorageCount { count, bytes }`, `AdminStorageUser { id, displayName?, videos, photos }`, and `AdminStorage { totalBytes, freeTierBytes, overBytes, monthlyCostUsd, videos, photos, users }`. Parse `monthly_cost_usd` with `(j['monthly_cost_usd'] as num).toDouble()`, because JSON `0` is an `int` in Dart. Parse the byte and count fields with `as int`.
2. `ApiClient.adminStorage()` calls `GET /admin/storage`.
3. `formatBytes(int bytes)` in a new `mobile/lib/util/bytes.dart`: below 1000 it gives `<n> B`. Above, it gives `KB`, `MB` or `GB` with 10^3 steps and one decimal (for example `250.0 MB`, `9.9 GB`).
4. Admin panel (`mobile/lib/screens/admin_panel.dart`): a fourth tab "Storage", `_StorageTab`. Change `TabController(length: 4)` and add the fourth entry to the `tabs` list and the `TabBarView` children. Use the same load pattern as `_FamiliesTab`. The error state is also inside the `RefreshIndicator` (a scrollable `ListView` with the error text), so the admin can pull to retry. Content, top to bottom:
   - A `LinearProgressIndicator` with `value = min(total / freeTier, 1)`.
   - The text `<used> of <formatBytes(freeTier)> free tier`.
   - Above the free tier, in `colorScheme.error`: `<over> over the free tier · about $<cost> per month storage cost`. The cost has two decimals.
   - At 80% of the free tier and above, in `Colors.orange.shade800`: `Over 80% of the free tier. Plan the move to Backblaze B2.`
   - `ListTile` "Videos" with `<count> · <size>`, and `ListTile` "Photos" with `<count> · <size>`.
   - The heading "Users". Then one `ListTile` for each user: the title is the display name (or "Deleted user"), and the subtitle is `Videos <count> · <size>   Photos <count> · <size>`.

## Test

1. `node backend/scripts/storage-selfcheck.ts` imports `../src/media.ts` and runs `summarizeStorage` on example keys: a photo with a thumb, a video with a cover, a lone `.mp4`, an old `<post_id>_<idx>.jpg` with its thumb, an oldest `<post_id>.jpg` with `<post_id>_thumb.jpg`, an avatar, and two users. It checks the counts, the sizes, `totalBytes`, and that the avatar is only in `totalBytes`. It exits with a non-zero code when a check fails.
2. `make tc` passes.
3. Local Worker, as an admin: `GET /admin/storage` returns the shape above. As a member who is not an admin, it returns 403.
4. After the owner deploys the Worker (Claude does not deploy): `total_bytes` from the route is within 5% of the `bucket_size` that `wrangler r2 bucket info familygram-media` gives.
5. Simulator, as an admin: the Storage tab shows the bar, the two rows and the users. Pull to refresh works.

## Rollout

Deploy the Worker, then ship the app. An old app does not call the new route. A new app with an old Worker shows the load error in the Storage tab only.
