import 'dart:io';

import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import '../api/api_client.dart';
import '../models/models.dart';

// Own cache: the default one holds 200 objects for all images, so feed
// scrolling would evict a played video. 20 videos ≈ 460 MB at most (30 s at 6 Mbit/s).
final _videoCache = CacheManager(Config(
  'familygramVideo',
  maxNrOfCacheObjects: 20,
  stalePeriod: const Duration(days: 90),
));

// The cached MP4 for a video post, downloaded on a miss. Used by the player and share.
Future<File> videoFile(ApiClient api, Post post) async {
  final url = post.firstMedia.videoUrl!;
  // Key = R2 key (URL path, no signature), so sibling posts share one file.
  final key = Uri.parse(url).path;
  // Any age is fine: the R2 object never changes. getSingleFile would re-download after max-age.
  final cached = await _videoCache.getFileFromCache(key);
  if (cached != null) return cached.file;
  // Signed URLs expire after 1 h and the feed does not refresh on resume.
  final fresh = await api.getPost(post.id);
  final info = await _videoCache.downloadFile(fresh.firstMedia.videoUrl ?? url, key: key);
  return info.file;
}
