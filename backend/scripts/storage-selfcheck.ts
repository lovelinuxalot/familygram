// Self-check for summarizeStorage: node backend/scripts/storage-selfcheck.ts (Node 22.6+ runs .ts directly).
import assert from 'node:assert/strict';
import { summarizeStorage } from '../src/media.ts';

const s = summarizeStorage([
  { key: 'posts/u1/aaa.webp', size: 100 },
  { key: 'posts/u1/aaa_thumb.webp', size: 10 },
  { key: 'posts/u1/vvv.mp4', size: 1000 },
  { key: 'posts/u1/vvv_thumb.webp', size: 20 },
  { key: 'posts/u2/lone.mp4', size: 500 },
  { key: 'posts/u2/p1_0.jpg', size: 200 },
  { key: 'posts/u2/p1_0_thumb.jpg', size: 30 },
  { key: 'posts/u2/old.jpg', size: 300 },
  { key: 'posts/u2/old_thumb.jpg', size: 40 },
  { key: 'avatars/u1/1.jpg', size: 5 },
  { key: 'posts/u1/gone_thumb.webp', size: 7 }, // cover left after a failed .mp4 delete: counts as a photo
  { key: 'other/x.bin', size: 3 },
]);

assert.equal(s.totalBytes, 2215);
assert.deepEqual(s.videos, { count: 2, bytes: 1520 });
assert.deepEqual(s.photos, { count: 4, bytes: 687 });
assert.deepEqual(s.users.get('u1'), { videos: { count: 1, bytes: 1020 }, photos: { count: 2, bytes: 117 } });
assert.deepEqual(s.users.get('u2'), { videos: { count: 1, bytes: 500 }, photos: { count: 2, bytes: 570 } });
assert.equal(s.users.size, 2);
console.log('storage-selfcheck: ok');
