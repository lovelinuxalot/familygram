-- Familygram migration 0011: video posts.
--
-- A video is one media row with kind = 'video': image_key holds the MP4,
-- thumb_key holds the cover image, width/height are the display size after
-- the rotation flag. See docs/design/2026-12-16-video-posts.md.

ALTER TABLE post_media ADD COLUMN kind TEXT NOT NULL DEFAULT 'image' CHECK (kind IN ('image', 'video'));
ALTER TABLE post_media ADD COLUMN duration_ms INTEGER;

ALTER TABLE pending_media ADD COLUMN kind TEXT NOT NULL DEFAULT 'image' CHECK (kind IN ('image', 'video'));
ALTER TABLE pending_media ADD COLUMN duration_ms INTEGER;
