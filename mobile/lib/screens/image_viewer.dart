import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/models.dart';
import '../state/debug_info.dart';
import '../util/bytes.dart';
import '../util/share.dart';
import '../widgets/feed_image.dart';

// Full-screen image viewer with pinch-to-zoom and swipe-between when the
// post has multiple photos. Each page uses the same signed URL the caller
// already had (so cache hits) — see MediaImage.cacheKey.
//
// Pass `post` (the originating post) to enable a share IconButton in the
// app bar that downloads whichever image is currently visible. Without it
// (e.g. external/single-image callers), the share button is hidden.
class ImageViewerScreen extends ConsumerStatefulWidget {
  final List<String> urls;
  final List<String?> cacheKeys;
  final int initialIndex;
  final Post? post;
  const ImageViewerScreen({
    super.key,
    required this.urls,
    required this.cacheKeys,
    this.initialIndex = 0,
    this.post,
  }) : assert(urls.length == cacheKeys.length, 'urls and cacheKeys must align');

  factory ImageViewerScreen.single({Key? key, required String url, String? cacheKey}) =>
      ImageViewerScreen(key: key, urls: [url], cacheKeys: [cacheKey]);

  @override
  ConsumerState<ImageViewerScreen> createState() => _ImageViewerScreenState();
}

class _ImageViewerScreenState extends ConsumerState<ImageViewerScreen> {
  late final PageController _ctrl = PageController(initialPage: widget.initialIndex);
  late int _current = widget.initialIndex;
  // Admin debug info: file size per page. See docs/design/2026-12-29-admin-debug-info.md §8.
  final _sizes = <int, int>{};
  final _reading = <int>{};

  Future<void> _readSize(int i) async {
    if (_sizes.containsKey(i) || !_reading.add(i)) return;
    try {
      final key = widget.cacheKeys[i] ?? widget.urls[i];
      final cache = DefaultCacheManager();
      // No expiry check: a new download of an old entry can fail on an expired signed URL.
      final file = (await cache.getFileFromCache(key))?.file ?? await cache.getSingleFile(widget.urls[i], key: key);
      final bytes = await file.length();
      if (mounted) setState(() => _sizes[i] = bytes);
    } catch (_) {
      // Debug data only: keep "…".
    } finally {
      _reading.remove(i);
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final multi = widget.urls.length > 1;
    final post = widget.post;
    final showDebug = post != null && ref.watch(showDebugInfoProvider);
    if (showDebug && !_sizes.containsKey(_current)) _readSize(_current);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
        title: multi ? Text('${_current + 1} of ${widget.urls.length}') : null,
        actions: post != null && post.canDownload
            ? [
                Builder(builder: (innerContext) => IconButton(
                  tooltip: 'Share',
                  icon: const Icon(Icons.ios_share),
                  onPressed: () => sharePost(innerContext, post, idx: _current),
                )),
              ]
            : null,
      ),
      body: SafeArea(
        child: Stack(children: [
          PageView.builder(
            controller: _ctrl,
            itemCount: widget.urls.length,
            onPageChanged: (i) => setState(() => _current = i),
            itemBuilder: (_, i) {
              return InteractiveViewer(
                minScale: 1.0,
                maxScale: 4.0,
                child: Center(
                  child: MediaImage(
                    url: widget.urls[i],
                    cacheKey: widget.cacheKeys[i],
                    fit: BoxFit.contain,
                  ),
                ),
              );
            },
          ),
          if (showDebug) Positioned(top: 8, left: 8, right: 8, child: IgnorePointer(child: Center(child: _debugLine(post)))),
        ]),
      ),
    );
  }

  Widget _debugLine(Post post) {
    final m = _current < post.media.length ? post.media[_current] : null;
    final size = _sizes[_current];
    return DecoratedBox(
      decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Text(
          '${m?.width ?? '?'}×${m?.height ?? '?'} · ${size == null ? '…' : formatBytes(size)}',
          style: const TextStyle(color: Colors.white, fontSize: 12),
          textAlign: TextAlign.center,
        ),
      ),
    );
  }
}
