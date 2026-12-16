# Delete a family

Status: implemented, 2026-12-16. Spec review: 2 rounds. Implementation review: 1 round, minor findings only.

## Goal

An admin can delete a family (tenant) from the admin panel. Today the admin routes can create and rename a family, but not delete one.

## Decisions (owner, 2026-12-16)

| Topic | Decision |
|---|---|
| Posts in the family | Delete them, with their photos, videos, comments and likes, after a confirm dialog. |
| A member whose only family is this one | Refuse the delete, and name those members. The admin moves them to another family first. Same rule as `DELETE /admin/tenants/:id/members/:userId`. |
| Open reports on the family's posts | Allow the delete. Deleting reported content is a valid moderation action. `reports` rows stay as the record (decided by Claude, owner can override). |

## Scope

In scope: `DELETE /admin/tenants/:id`, an `api_client.dart` call, and a delete action with a confirm dialog in the Families tab of the admin panel.

Out of scope: undo or soft delete, deleting user accounts, and a family-level admin role (`tenant_members.role` stays unenforced).

## Design

### 1. Worker: `DELETE /admin/tenants/:id` (`requireAdmin`)

1. Refuse with 400 for the fixed families `default` (`DEFAULT_TENANT_ID`) and `demo` (`DEMO_TENANT_ID`).
2. Return 404 when the family does not exist.
3. Find members whose only membership is this family. If any exist, return `c.json({ error: 'family_has_sole_members', message: 'Move <names> to another family first.', members: [display names] }, 409)`. The names must be in `message`, because the app shows only `message`, and an `HTTPException` would send plain text.
4. Before the batch, find the orphan R2 keys with one query that has two bound parameters. D1 allows at most 100 bound parameters per query, so no `IN (...)` list of keys:

   ```sql
   SELECT image_key AS k FROM post_media WHERE post_id IN (SELECT id FROM posts WHERE tenant_id = ?1)
   UNION
   SELECT thumb_key FROM post_media WHERE post_id IN (SELECT id FROM posts WHERE tenant_id = ?1)
   EXCEPT
   SELECT image_key FROM post_media WHERE post_id IN (SELECT id FROM posts WHERE tenant_id IS NOT ?1)
   EXCEPT
   SELECT thumb_key FROM post_media WHERE post_id IN (SELECT id FROM posts WHERE tenant_id IS NOT ?1)
   ```

   This is safe before the delete: a key belongs to one `pending_media` id, which `createPostFromPendingMedia` consumes one time, so no new reference to an existing key can appear. For a video, `image_key` is the MP4 and `thumb_key` the cover.
5. Delete in one `DB.batch`, in this order:
   - `posts WHERE tenant_id = ?`. `post_media`, `likes` and `comments` cascade (`ON DELETE CASCADE`).
   - `allowlist WHERE tenant_id = ?` (foreign key to `tenants`).
   - `UPDATE device_tokens SET last_tenant_id = NULL WHERE last_tenant_id = ?` (foreign key to `tenants`).
   - `tenant_members WHERE tenant_id = ?` (foreign key to `tenants`).
   - `tenants WHERE id = ?`.
6. After the batch, delete the orphan keys from step 4 in `waitUntil`, with `MEDIA.delete(chunk)` in chunks of up to 1000 keys (`R2Bucket.delete` takes an array). Log a failed chunk with `console.error`, as `sweepPendingMedia` does. `DELETE /posts/:id` stays as it is.
7. Return `{ ok: true, deleted_posts: <n> }`.

`reports` rows stay. They have no foreign key, and they are the moderation record.

### 2. Worker: post count for the confirm dialog

`GET /admin/tenants` adds `post_count` to each item: `(SELECT COUNT(*) FROM posts p WHERE p.tenant_id = t.id)`.

### 3. App

- `AdminTenant` gets `postCount`. `api_client.dart` gets `adminDeleteTenant(id)`.
- Families tab: a delete `IconButton` next to the rename button. It does not show for `default` and `demo`.
- Confirm dialog: "Delete <name>? This deletes its <n> posts with their photos and videos, comments and likes, and its open invites. Members stay in their other families. This cannot be undone." Buttons: Cancel, Delete (red).
- On 409, show the server message, which names the members.
- `AdminTenant.postCount` parses as `j['post_count'] as int? ?? 0`, because `POST /admin/tenants` does not return it.
- After every successful delete: if the deleted family is the admin's active family (`ref.read(activeTenantProvider)`), first call `activeTenantProvider.notifier.clear()`. Then always `await refreshMe()`, so the family switcher and the upload chips drop the family, like the other membership changes in the admin panel do. Then reload the list.

### 4. Open apps that still show the deleted family

`requireUser` (`backend/src/auth.ts:171-178`) returns 403 "not a member of this family" when `X-Tenant-Id` names a family the user is not in. Hono sends this as plain text, so the app gets no error code. A running app keeps the old family in `ApiClient._activeTenantId`, so every request fails, also `/me` and `refreshMe`, until the app restarts. A cold start recovers: `/me` runs before a family is set, and `initFromMe` falls back to the first family. The same problem exists today when an admin removes a member from a family.

- Worker: `requireUser` returns the 403 as JSON `{ error: 'not_a_member', message: 'not a member of this family' }`. Keep 403: falling back to another family on the server would show and post into a family the app does not show as selected.
- App: `ApiClient` gets `Future<void> Function()? onTenantRevoked`. The check goes in the interceptor's `onResponse` (Dio passes a 403 there, because `validateStatus` accepts all codes below 500): `response.statusCode == 403 && response.data is Map && response.data['error'] == 'not_a_member'`. Act only when `response.requestOptions.headers['X-Tenant-Id'] == _activeTenantId`, so a late 403 from an older family does nothing and parallel 403s call the callback one time. Then set `_activeTenantId = null` and call `onTenantRevoked`. That one request still fails.
- `AuthController` sets `onTenantRevoked` to: `activeTenantProvider.notifier.clear()`, then `refreshMe()`. The interceptor calls it with `unawaited(...)` and does not wait for it before `h.next(response)`. Clearing the provider also covers an offline `/me`: the feed rebuilds for no family, and the next `/me` picks the first family.
- Upload screen: at submit, remove ids from `_selectedTenants` that are not in `me.tenants`. Otherwise a retry keeps sending the deleted family and fails with 400. If that leaves no chosen family, show a message and do not post, so the post never goes to another family without a word.

## Known limits

- A post that a member creates while the family is deleted can stay with no family (no route shows or deletes it). `posts.tenant_id` has no foreign key. This needs two actions in the same second, so it is accepted.
- `DELETE /me` uses one `MEDIA.delete` call for each key. It is not changed here.
- The sole-member check runs before the batch. If a second admin removes the same member from their other family at the same moment, that member can end with no family. This needs two admins in the same second, so it is accepted.

## Test plan

1. `make tc`.
2. Local Worker: delete `default` and `demo`: 400. Delete an unknown id: 404. Delete a family with a member who has no other family: 409 with the name. Delete as a non-admin: 403.
3. Local Worker: a family with more than 25 media rows (so the old pattern would pass 100 parameters), a photo post, a video post, comments, likes, an open invite, and one post shared with both families. Delete it. The family, its posts, comments, likes, invite and memberships are gone. The R2 files of its own posts are gone. The shared post's R2 files stay, and the post still shows in the other family.
4. Local Worker: call `/feed` with `X-Tenant-Id` of the deleted family: 403 with `error: not_a_member`.
5. iPhone: open the test family, then delete it from the admin panel. The confirm dialog shows the post count. The family disappears, the admin panel stays usable, and the app shows the main family.
6. iPhone: stay in the main family and delete the test family. The family switcher and the upload chips no longer show it.
7. Two phones: phone B has the test family open. Phone A (admin) deletes it. On phone B, pull to refresh: one error at most, then the app shows the main family without a restart.
