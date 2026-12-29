// Media URLs returned from the Worker are HMAC-signed and short-lived
// (~1 hour). We cache by post/user id in cached_network_image so a refresh
// of the URL doesn't trigger a re-download.

class Author {
  final String id;
  final String username;
  final String displayName;
  final String? avatarUrl;
  Author({required this.id, required this.username, required this.displayName, this.avatarUrl});
  factory Author.fromJson(Map<String, dynamic> j) => Author(
        id: j['id'] as String,
        username: j['username'] as String,
        displayName: j['display_name'] as String,
        avatarUrl: j['avatar_url'] as String?,
      );
}

// One photo or video in a post. A post can hold multiple photos, indexed
// 0..N-1, or exactly one video. For a video, imageUrl and thumbUrl are the cover.
class PostMedia {
  final int idx;
  final String kind; // 'image' or 'video'
  final String imageUrl;
  final String thumbUrl;
  final String? videoUrl;
  final int? durationMs;
  final int? width;
  final int? height;
  const PostMedia({
    required this.idx,
    this.kind = 'image',
    required this.imageUrl,
    required this.thumbUrl,
    this.videoUrl,
    this.durationMs,
    this.width,
    this.height,
  });
  bool get isVideo => kind == 'video' && videoUrl != null;
  factory PostMedia.fromJson(Map<String, dynamic> j) => PostMedia(
        idx: j['idx'] as int,
        kind: j['kind'] as String? ?? 'image',
        imageUrl: j['image_url'] as String,
        thumbUrl: j['thumb_url'] as String,
        videoUrl: j['video_url'] as String?,
        durationMs: j['duration_ms'] as int?,
        width: j['width'] as int?,
        height: j['height'] as int?,
      );
}

class Post {
  final String id;
  final String userId;
  final String? tenantId;
  final List<PostMedia> media;
  final String? caption;
  final int createdAt;
  final Author author;
  final int likeCount;
  final int commentCount;
  final bool liked;
  // Server-computed for this viewer in this post's family. False hides the
  // save/share action — see tenant_members.can_download (migration 0010).
  final bool canDownload;

  Post({
    required this.id,
    required this.userId,
    this.tenantId,
    required this.media,
    required this.caption,
    required this.createdAt,
    required this.author,
    required this.likeCount,
    required this.commentCount,
    required this.liked,
    this.canDownload = false,
  });

  // Convenience: first photo's URLs / dimensions. Anything that needs the
  // whole carousel should iterate `media` directly.
  PostMedia get firstMedia => media.first;
  bool get isVideo => media.isNotEmpty && media.first.isVideo;
  String get imageUrl => media.first.imageUrl;
  String get thumbUrl => media.first.thumbUrl;
  int? get width => media.first.width;
  int? get height => media.first.height;

  Post copyWith({int? likeCount, int? commentCount, bool? liked, List<PostMedia>? media}) => Post(
        id: id, userId: userId, tenantId: tenantId,
        media: media ?? this.media,
        caption: caption, createdAt: createdAt,
        author: author,
        likeCount: likeCount ?? this.likeCount,
        commentCount: commentCount ?? this.commentCount,
        liked: liked ?? this.liked,
        canDownload: canDownload,
      );

  factory Post.fromJson(Map<String, dynamic> j) => Post(
        id: j['id'] as String,
        userId: j['user_id'] as String,
        tenantId: j['tenant_id'] as String?,
        media: ((j['media'] as List?) ?? const [])
            .map((m) => PostMedia.fromJson(m as Map<String, dynamic>))
            .toList(),
        caption: j['caption'] as String?,
        createdAt: j['created_at'] as int,
        author: Author.fromJson(j['author'] as Map<String, dynamic>),
        likeCount: j['like_count'] as int? ?? 0,
        commentCount: j['comment_count'] as int? ?? 0,
        liked: j['liked'] as bool? ?? false,
        canDownload: j['can_download'] as bool? ?? false,
      );
}

class Comment {
  final String id;
  final String userId;
  final String body;
  final int createdAt;
  final String username;
  final String displayName;
  final String? avatarUrl;
  Comment({
    required this.id,
    required this.userId,
    required this.body,
    required this.createdAt,
    required this.username,
    required this.displayName,
    required this.avatarUrl,
  });
  factory Comment.fromJson(Map<String, dynamic> j) => Comment(
        id: j['id'] as String,
        userId: j['user_id'] as String,
        body: j['body'] as String,
        createdAt: j['created_at'] as int,
        username: j['username'] as String? ?? '',
        displayName: j['display_name'] as String? ?? '',
        avatarUrl: j['avatar_url'] as String?,
      );
}

// Public-facing user info (everything we'd show on a profile screen for any
// user, including ourselves). The full /me uses Me; this is for everyone else.
class UserProfile {
  final String id;
  final String username;
  final String displayName;
  final String? avatarUrl;
  final int? createdAt;
  // Only populated by the admin member list, where the row is a tenant
  // membership rather than a bare user. Elsewhere it stays false.
  final bool canDownload;
  UserProfile({required this.id, required this.username, required this.displayName, this.avatarUrl, this.createdAt, this.canDownload = false});
  factory UserProfile.fromJson(Map<String, dynamic> j) => UserProfile(
        id: j['id'] as String,
        username: j['username'] as String,
        displayName: j['display_name'] as String,
        avatarUrl: j['avatar_url'] as String?,
        createdAt: j['created_at'] as int?,
        canDownload: (j['can_download'] as int? ?? 0) == 1,
      );
}

// Minimal post shape for grids — just the first photo's thumbnail plus a
// count so the tile can show a multi-photo badge.
class PostThumb {
  final String id;
  final bool isVideo;
  final String imageUrl;
  final String thumbUrl;
  final int? width;
  final int? height;
  final int mediaCount;
  final int createdAt;
  PostThumb({
    required this.id,
    this.isVideo = false,
    required this.imageUrl,
    required this.thumbUrl,
    required this.width,
    required this.height,
    required this.mediaCount,
    required this.createdAt,
  });
  factory PostThumb.fromJson(Map<String, dynamic> j) => PostThumb(
        id: j['id'] as String,
        isVideo: j['kind'] == 'video',
        imageUrl: j['image_url'] as String,
        thumbUrl: j['thumb_url'] as String,
        width: j['width'] as int?,
        height: j['height'] as int?,
        mediaCount: j['media_count'] as int? ?? 1,
        createdAt: j['created_at'] as int,
      );
}

// One family the current user belongs to (from /me `tenants`).
class TenantMembership {
  final String id;
  final String name;
  final String role; // 'admin' | 'member'
  TenantMembership({required this.id, required this.name, required this.role});
  factory TenantMembership.fromJson(Map<String, dynamic> j) => TenantMembership(
        id: j['id'] as String,
        name: j['name'] as String,
        role: j['role'] as String? ?? 'member',
      );
}

class Me {
  final String id;
  final String email;
  final String username;
  final String displayName;
  final String? avatarUrl;
  final bool isAdmin;
  final List<TenantMembership> tenants;
  Me({required this.id, required this.email, required this.username, required this.displayName, this.avatarUrl, this.isAdmin = false, this.tenants = const []});
  factory Me.fromJson(Map<String, dynamic> j) => Me(
        id: j['id'] as String,
        email: j['email'] as String,
        username: j['username'] as String,
        displayName: j['display_name'] as String,
        avatarUrl: j['avatar_url'] as String?,
        isAdmin: (j['is_admin'] as int? ?? 0) == 1,
        tenants: ((j['tenants'] as List?) ?? const [])
            .map((t) => TenantMembership.fromJson(t as Map<String, dynamic>))
            .toList(),
      );
}

// Admin storage tab (from /admin/storage). See docs/design/2026-12-29-admin-storage.md.
class StorageCount {
  final int count;
  final int bytes;
  const StorageCount(this.count, this.bytes);
  factory StorageCount.fromJson(Map<String, dynamic> j) => StorageCount(j['count'] as int, j['bytes'] as int);
}

class AdminStorageUser {
  final String id;
  final String? displayName; // null: a deleted account with files left in R2
  final StorageCount videos;
  final StorageCount photos;
  AdminStorageUser({required this.id, this.displayName, required this.videos, required this.photos});
  factory AdminStorageUser.fromJson(Map<String, dynamic> j) => AdminStorageUser(
        id: j['id'] as String,
        displayName: j['display_name'] as String?,
        videos: StorageCount.fromJson(j['videos'] as Map<String, dynamic>),
        photos: StorageCount.fromJson(j['photos'] as Map<String, dynamic>),
      );
}

class AdminStorage {
  final int totalBytes;
  final int freeTierBytes;
  final int overBytes;
  final double monthlyCostUsd;
  final StorageCount videos;
  final StorageCount photos;
  final List<AdminStorageUser> users;
  AdminStorage({required this.totalBytes, required this.freeTierBytes, required this.overBytes, required this.monthlyCostUsd,
      required this.videos, required this.photos, required this.users});
  factory AdminStorage.fromJson(Map<String, dynamic> j) => AdminStorage(
        totalBytes: j['total_bytes'] as int,
        freeTierBytes: j['free_tier_bytes'] as int,
        overBytes: j['over_bytes'] as int,
        // JSON 0 decodes as int, so read num.
        monthlyCostUsd: (j['monthly_cost_usd'] as num).toDouble(),
        videos: StorageCount.fromJson(j['videos'] as Map<String, dynamic>),
        photos: StorageCount.fromJson(j['photos'] as Map<String, dynamic>),
        users: (j['users'] as List).map((u) => AdminStorageUser.fromJson(u as Map<String, dynamic>)).toList(),
      );
}

// Admin-panel view of a family (from /admin/tenants).
class AdminTenant {
  final String id;
  final String name;
  final int createdAt;
  final int memberCount;
  final int postCount;
  AdminTenant({required this.id, required this.name, required this.createdAt, required this.memberCount, this.postCount = 0});
  factory AdminTenant.fromJson(Map<String, dynamic> j) => AdminTenant(
        id: j['id'] as String,
        name: j['name'] as String,
        createdAt: j['created_at'] as int,
        memberCount: j['member_count'] as int? ?? 0,
        postCount: j['post_count'] as int? ?? 0,
      );
}

class AllowlistEntry {
  final String email;
  final String tenantId;
  final String? tenantName;
  final int addedAt;
  final int? usedAt;
  final String? usedBy;
  final String? userUsername;
  final String? userDisplayName;
  AllowlistEntry({required this.email, required this.tenantId, this.tenantName, required this.addedAt, this.usedAt, this.usedBy, this.userUsername, this.userDisplayName});
  bool get redeemed => usedBy != null;
  factory AllowlistEntry.fromJson(Map<String, dynamic> j) => AllowlistEntry(
        email: j['email'] as String,
        tenantId: j['tenant_id'] as String? ?? 'default',
        tenantName: j['tenant_name'] as String?,
        addedAt: j['added_at'] as int,
        usedAt: j['used_at'] as int?,
        usedBy: j['used_by'] as String?,
        userUsername: j['user_username'] as String?,
        userDisplayName: j['user_display_name'] as String?,
      );
}

class AdminUser {
  final String id;
  final String email;
  final String username;
  final String displayName;
  final String? avatarUrl;
  final bool isAdmin;
  final int createdAt;
  final String? tenantNames; // comma-joined family names, for the admin list
  AdminUser({required this.id, required this.email, required this.username, required this.displayName, this.avatarUrl, required this.isAdmin, required this.createdAt, this.tenantNames});
  factory AdminUser.fromJson(Map<String, dynamic> j) => AdminUser(
        id: j['id'] as String,
        email: j['email'] as String,
        username: j['username'] as String,
        displayName: j['display_name'] as String,
        avatarUrl: j['avatar_url'] as String?,
        isAdmin: (j['is_admin'] as int? ?? 0) == 1,
        createdAt: j['created_at'] as int,
        tenantNames: j['tenant_names'] as String?,
      );
}
