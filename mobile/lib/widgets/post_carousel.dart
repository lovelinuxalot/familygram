import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../models/models.dart';
import '../util/time.dart';
import 'feed_image.dart';

// Tallest photo sets the pane ratio (clamped 3:4..1.91:1), so mixed portrait/landscape posts all fit.
// Shared with the upload preview so it matches the feed.
double paneAspectRatio(Iterable<double> ratios) =>
    ratios.isEmpty ? 1.0 : ratios.reduce((a, b) => a < b ? a : b).clamp(0.75, 1.91);

// Renders a post's photo(s). When there's just one, it behaves identically
// to the previous single-image tile. When there's more than one, it shows a
// horizontal PageView with a dots indicator below; tapping any page opens
// the image viewer at that index with all photos swipeable.
//
// `useThumb` chooses between the thumb (feed) and full (post_detail) tier.
class PostCarousel extends StatefulWidget {
  final Post post;
  final bool useThumb;
  final bool heroForFirst;
  const PostCarousel({super.key, required this.post, this.useThumb = true, this.heroForFirst = false});

  @override
  State<PostCarousel> createState() => _PostCarouselState();
}

class _PostCarouselState extends State<PostCarousel> {
  final _ctrl = PageController();
  int _page = 0;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final post = widget.post;
    final media = post.media;
    if (media.isEmpty) return const SizedBox.shrink();

    final ar = paneAspectRatio(media.map(
        (m) => (m.width != null && m.height != null && m.height! > 0) ? m.width! / m.height! : 1.0));

    if (post.isVideo) return _videoTile(context, post, ar);

    final fullUrls = media.map((m) => m.imageUrl).toList(growable: false);
    final fullKeys = media.map<String?>((m) => 'full:${post.id}:${m.idx}').toList(growable: false);

    Widget page(int i) {
      final m = media[i];
      final url = widget.useThumb ? m.thumbUrl : m.imageUrl;
      final cacheKey = widget.useThumb ? 'thumb:${post.id}:${m.idx}' : 'full:${post.id}:${m.idx}';
      // contain, not cover: show the whole photo centred, letter-boxed like the upload preview.
      final img = ColoredBox(color: Colors.black, child: MediaImage(url: url, cacheKey: cacheKey, fit: BoxFit.contain));
      final wrapped = (widget.heroForFirst && i == 0)
          ? Hero(tag: 'image-${post.id}', child: img)
          : img;
      return GestureDetector(
        onTap: () => context.push('/view', extra: {
          'urls': fullUrls,
          'cacheKeys': fullKeys,
          'initialIndex': i,
          'post': post,
        }),
        child: wrapped,
      );
    }

    if (media.length == 1) {
      return AspectRatio(aspectRatio: ar, child: page(0));
    }

    return Column(
      children: [
        AspectRatio(
          aspectRatio: ar,
          child: Stack(children: [
            PageView.builder(
              controller: _ctrl,
              itemCount: media.length,
              onPageChanged: (i) => setState(() => _page = i),
              itemBuilder: (_, i) => page(i),
            ),
            Positioned(
              top: 8, right: 8,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '${_page + 1}/${media.length}',
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
            ),
          ]),
        ),
        const SizedBox(height: 6),
        _Dots(count: media.length, current: _page),
      ],
    );
  }
}

// Cover with a play icon; a tap opens the full-screen player.
Widget _videoTile(BuildContext context, Post post, double ar) {
  final m = post.firstMedia;
  return AspectRatio(
    aspectRatio: ar,
    child: Semantics(
      button: true,
      label: 'Play video',
      child: GestureDetector(
        onTap: () => context.push('/video', extra: post),
        child: Stack(fit: StackFit.expand, children: [
          ColoredBox(
            color: Colors.black,
            child: MediaImage(url: m.thumbUrl, cacheKey: 'thumb:${post.id}:0', fit: BoxFit.contain),
          ),
          const Center(child: Icon(Icons.play_circle_fill, size: 64, color: Colors.white70)),
          if (m.durationMs != null)
            Positioned(
              right: 8, bottom: 8,
              child: DecoratedBox(
                decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(12)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Text(formatClipDuration(m.durationMs!), style: const TextStyle(color: Colors.white, fontSize: 12)),
                ),
              ),
            ),
        ]),
      ),
    ),
  );
}

class _Dots extends StatelessWidget {
  final int count;
  final int current;
  const _Dots({required this.count, required this.current});

  @override
  Widget build(BuildContext context) {
    final active = Theme.of(context).colorScheme.primary;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: List.generate(count, (i) {
        final isActive = i == current;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          margin: const EdgeInsets.symmetric(horizontal: 3),
          width: isActive ? 8 : 6,
          height: isActive ? 8 : 6,
          decoration: BoxDecoration(
            color: isActive ? active : Colors.grey.shade400,
            shape: BoxShape.circle,
          ),
        );
      }),
    );
  }
}
