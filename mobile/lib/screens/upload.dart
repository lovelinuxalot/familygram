import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:image_picker/image_picker.dart';

import '../api/api_client.dart';
import '../models/models.dart';
import '../state/auth.dart';
import '../state/debug_info.dart';
import '../state/feed.dart';
import '../state/tenant.dart';
import '../util/bytes.dart';
import '../util/error_message.dart';
import '../util/log.dart';
import '../util/time.dart';
import '../util/video_tools.dart';
import '../widgets/mention_field.dart';
import '../widgets/post_carousel.dart';
import 'video_trim.dart';

// Two-tier WebP encoding via native platform codecs (flutter_image_compress).
//   • full (2000 px / q82) — used when sharing or downloading the post.
//   • thumb (1200 px / q80) — shown on the feed and in the comments sheet.
// WebP at these qualities matches JPEG q88 visually but is ~35% smaller.
// Native codecs are also ~5x faster than the pure-Dart `image` package the
// previous implementation used.
const _kFullMaxEdge = 2000;
const _kThumbMaxEdge = 1200;
const _kFullQuality = 82;
const _kThumbQuality = 80;

// Fallback cap if /config hasn't loaded yet. Worker has the authoritative
// number; this is just so the picker behaves sensibly when offline at boot.
const _kFallbackMaxMedia = 5;

// The plugin has no portrait 4:5 preset; ratio5x4 is landscape.
class _Ratio4x5 implements CropAspectRatioPresetData {
  const _Ratio4x5();
  @override
  (int, int)? get data => (4, 5);
  @override
  String get name => '4:5';
}

const _kCropPresets = <CropAspectRatioPresetData>[
  CropAspectRatioPreset.original,
  CropAspectRatioPreset.square,
  _Ratio4x5(),
  CropAspectRatioPreset.ratio16x9,
];

class UploadScreen extends ConsumerStatefulWidget {
  const UploadScreen({super.key});
  @override
  ConsumerState<UploadScreen> createState() => _UploadScreenState();
}

class _UploadScreenState extends ConsumerState<UploadScreen> {
  final List<_PickedItem> _items = [];
  bool _processing = false;
  bool _uploading = false;
  int? _uploadingIndex; // which photo is currently uploading, for progress
  String? _error;
  final _caption = TextEditingController();
  final _picker = ImagePicker();
  final _previewCtrl = PageController();
  // Video post: one compressed video, or null for a photo post.
  _PickedVideo? _video;
  XFile? _retrySource; // picked video whose preparation failed; "Try again" reuses it
  String? _videoStage;
  double? _videoProgress;
  // Audience for multi-family users: which tenants the post goes to.
  // Pre-selected to the active family in initState; single-family users
  // never see the chips and this stays a one-element set.
  final Set<String> _selectedTenants = {};

  int get _maxMedia => ApiClient.lastConfig?.maxPostMedia ?? _kFallbackMaxMedia;
  int get _remaining => (_maxMedia - _items.length).clamp(0, _maxMedia);

  List<TenantMembership> get _tenants => ref.read(authProvider).me?.tenants ?? const [];

  // Drop families the user left since the screen opened (for example a deleted family).
  List<String>? _audience() {
    final ids = _tenants.map((t) => t.id).toSet();
    _selectedTenants.retainWhere(ids.contains);
    return _selectedTenants.isEmpty ? null : _selectedTenants.toList();
  }

  @override
  void initState() {
    super.initState();
    final active = ref.read(activeTenantProvider);
    if (active != null) _selectedTenants.add(active);
  }

  @override
  void dispose() {
    if (_processing && _videoStage != null) VideoTools.cancel().ignore();
    _video?.deleteFiles();
    if (_retrySource != null) File(_retrySource!.path).delete().ignore();
    _previewCtrl.dispose();
    _caption.dispose();
    super.dispose();
  }

  Future<void> _pickFromCamera() async {
    if (_remaining <= 0) return;
    setState(() { _error = null; });
    try {
      final x = await _picker.pickImage(
        source: ImageSource.camera,
        maxWidth: 4096,
        maxHeight: 4096,
        imageQuality: 95,
      );
      if (x == null) return;
      await _ingest([x]);
    } catch (e) {
      setState(() { _processing = false; _error = friendlyError(e); });
    }
  }

  Future<void> _pickFromLibrary() async {
    if (_remaining <= 0) return;
    setState(() { _error = null; });
    try {
      final picked = await _picker.pickMultiImage(
        maxWidth: 4096,
        maxHeight: 4096,
        imageQuality: 95,
        limit: _remaining,
      );
      if (picked.isEmpty) return;
      // pickMultiImage may return more than `limit` on some platforms — clamp.
      final trimmed = picked.take(_remaining).toList();
      await _ingest(trimmed);
    } catch (e) {
      setState(() { _processing = false; _error = friendlyError(e); });
    }
  }

  Future<void> _ingest(List<XFile> picked) async {
    setState(() { _processing = true; });
    try {
      final processed = <_PickedItem>[];
      for (final x in picked) {
        final raw = await x.readAsBytes();
        final p = await _processImage(raw);
        processed.add(_PickedItem(source: x, full: p.full, thumb: p.thumb, width: p.width, height: p.height, pickedBytes: raw.length));
      }
      if (!mounted) return;
      setState(() {
        _items.addAll(processed);
        _processing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() { _processing = false; _error = friendlyError(e); });
    }
  }

  // Library only: the app does not record videos.
  Future<void> _pickVideo() async {
    setState(() { _error = null; });
    try {
      final x = await _picker.pickVideo(source: ImageSource.gallery);
      if (x == null) return;
      await _prepareVideo(x);
    } catch (e) {
      if (mounted) setState(() { _processing = false; _error = friendlyError(e); });
    }
  }

  // Trim (when over 30 s), compress to H.265 and make the cover. See docs/design/2026-12-16-video-posts.md.
  Future<void> _prepareVideo(XFile x) async {
    setState(() { _processing = true; _error = null; _retrySource = null; _videoStage = 'Preparing video…'; _videoProgress = null; });
    StreamSubscription<double>? sub;
    CompressedVideo? out;
    try {
      final probe = await VideoTools.probe(x.path);
      var start = 0;
      var length = probe.durationMs;
      if (probe.durationMs > kMaxVideoMs + 500) {
        if (!mounted) {
          File(x.path).delete().ignore();
          return;
        }
        final trim = await Navigator.of(context).push<VideoTrimResult>(
          MaterialPageRoute(builder: (_) => VideoTrimScreen(path: x.path, durationMs: probe.durationMs)),
        );
        if (trim == null) {
          File(x.path).delete().ignore();
          if (mounted) setState(() { _processing = false; _videoStage = null; });
          return;
        }
        start = trim.startMs;
        length = trim.durationMs;
      }
      length = math.min(length, kMaxVideoMs);
      sub = VideoTools.progress.listen((p) {
        if (mounted) setState(() => _videoProgress = p);
      });
      out = await VideoTools.compress(x.path, startMs: start, durationMs: length);
      final frame = (await VideoTools.frames(out.path, [0], maxHeight: 1920)).first;
      final cover = await FlutterImageCompress.compressWithList(
        frame,
        minWidth: _kThumbMaxEdge,
        minHeight: _kThumbMaxEdge,
        quality: _kThumbQuality,
        format: CompressFormat.webp,
        keepExif: false,
      );
      final sourceBytes = await File(x.path).length().catchError((_) => 0); // debug info only
      final outBytes = await File(out.path).length();
      flog('video: ${out.width}x${out.height} ${out.durationMs}ms '
          '${(outBytes / 1024 / 1024).toStringAsFixed(2)}MB cover=${(cover.length / 1024).round()}KB');
      if (!mounted) {
        File(out.path).delete().ignore();
        File(x.path).delete().ignore();
        return;
      }
      final done = out;
      out = null;
      setState(() {
        _video = _PickedVideo(source: x, out: done, cover: cover, probe: probe, sourceBytes: sourceBytes, outBytes: outBytes);
        _processing = false;
        _videoStage = null;
      });
    } catch (e) {
      if (out != null) File(out.path).delete().ignore();
      // The user left (dispose cancelled the job): nothing can retry, so drop the source copy.
      if (!mounted) {
        File(x.path).delete().ignore();
        return;
      }
      // Keep the picked file so "Try again" does not need a new pick.
      if (mounted) setState(() { _processing = false; _videoStage = null; _retrySource = x; _error = friendlyError(e); });
    } finally {
      await sub?.cancel();
    }
  }

  void _startOver() {
    setState(() {
      _items.clear();
      _video?.deleteFiles();
      _video = null;
      if (_retrySource != null) File(_retrySource!.path).delete().ignore();
      _retrySource = null;
      _error = null;
    });
  }

  void _removeAt(int index) {
    setState(() { _items.removeAt(index); });
  }

  // Crop always starts from the original picked file. See docs/design/2026-12-16-upload-crop.md.
  Future<void> _cropAt(int i) async {
    if (_processing || _uploading) return;
    final old = _items[i];
    setState(() { _processing = true; _error = null; });
    try {
      final cropped = await ImageCropper().cropImage(
        sourcePath: old.source.path,
        compressQuality: 100,
        uiSettings: [
          AndroidUiSettings(
            toolbarTitle: 'Crop',
            initAspectRatio: CropAspectRatioPreset.original,
            lockAspectRatio: false,
            aspectRatioPresets: _kCropPresets,
          ),
          IOSUiSettings(title: 'Crop', aspectRatioPresets: _kCropPresets),
        ],
      );
      if (cropped == null) {
        if (mounted) setState(() { _processing = false; });
        return;
      }
      final Uint8List bytes;
      try {
        bytes = await cropped.readAsBytes();
      } finally {
        File(cropped.path).delete().ignore();
      }
      final p = await _processImage(bytes);
      if (!mounted) return;
      final j = _items.indexOf(old);
      if (j < 0) {
        setState(() { _processing = false; });
        return;
      }
      setState(() {
        // New item has no mediaId, so a retry uploads the cropped version.
        _items[j] = _PickedItem(source: old.source, full: p.full, thumb: p.thumb, width: p.width, height: p.height, pickedBytes: old.pickedBytes);
        _processing = false;
      });
      if (_previewCtrl.hasClients) _previewCtrl.jumpToPage(j);
    } catch (e) {
      if (!mounted) return;
      setState(() { _processing = false; _error = friendlyError(e); });
    }
  }

  String get _submitLabel {
    final v = _video;
    if (v != null) {
      if (_uploading) {
        final p = _videoProgress;
        return p != null && p < 1 ? 'Uploading video ${(p * 100).round()}%…' : 'Finishing…';
      }
      return v.mediaId != null ? 'Retry' : 'Share';
    }
    if (_uploading) {
      return _uploadingIndex != null
          ? 'Uploading ${_uploadingIndex! + 1} of ${_items.length}…'
          : 'Finishing…';
    }
    final uploaded = _items.where((it) => it.mediaId != null).length;
    // Partial progress left over from a failed attempt → offer to resume.
    return (uploaded > 0 && uploaded < _items.length) ? 'Retry' : 'Share';
  }

  // Three resumable steps: video, cover, post. Retry runs only the steps that did not complete.
  Future<void> _submitVideo(_PickedVideo v) async {
    setState(() { _uploading = true; _error = null; _videoProgress = null; });
    final api = ref.read(apiClientProvider);
    try {
      final out = v.out;
      v.mediaId ??= await api.uploadVideo(
        File(out.path),
        width: out.width,
        height: out.height,
        durationMs: out.durationMs,
        onProgress: (sent, total) {
          if (mounted && total > 0) setState(() => _videoProgress = sent / total);
        },
      );
      if (!v.coverDone) {
        await api.uploadVideoCover(v.mediaId!, v.cover);
        v.coverDone = true;
      }
      final post = await api.createPost(
        mediaIds: [v.mediaId!],
        caption: _caption.text.trim(),
        tenantIds: _audience(),
      );
      v.deleteFiles();
      _video = null;
      _onPosted(post);
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() { _uploading = false; _videoProgress = null; });
    }
  }

  void _onPosted(Post post) {
    // Only prepend when the post is in the feed the user is looking at.
    final active = ref.read(activeTenantProvider);
    if (_selectedTenants.isEmpty || active == null || _selectedTenants.contains(active)) {
      ref.read(feedProvider.notifier).prepend(post);
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(_selectedTenants.length > 1 ? 'Shared with both families.' : 'Shared with the family.'),
        duration: const Duration(seconds: 2),
      ),
    );
    context.go('/');
  }

  Future<void> _submit() async {
    // A chosen family was deleted while the screen was open: do not post somewhere else without a word.
    if (_selectedTenants.isNotEmpty && _audience() == null) {
      setState(() => _error = 'The family you chose was deleted. Choose a family and tap Share again.');
      return;
    }
    final v = _video;
    if (v != null) return _submitVideo(v);
    if (_items.isEmpty) return;
    setState(() { _uploading = true; _error = null; });
    final api = ref.read(apiClientProvider);
    try {
      // Payload-size telemetry (debug-toggle gated): an upload timeout usually
      // means the payload is bigger than expected. Log per-image + total bytes
      // so we can tell bloat from a slow uplink.
      var total = 0;
      for (var i = 0; i < _items.length; i++) {
        final it = _items[i];
        total += it.full.length + it.thumb.length;
        flog('upload: image $i full=${(it.full.length / 1024).round()}KB '
            'thumb=${(it.thumb.length / 1024).round()}KB');
      }
      flog('upload: ${_items.length} photos, total=${(total / 1024 / 1024).toStringAsFixed(2)}MB');

      // Upload photos one at a time (small requests survive a flaky uplink).
      // Skip any already uploaded on a prior attempt so a retry resumes.
      for (var i = 0; i < _items.length; i++) {
        final it = _items[i];
        if (it.mediaId != null) continue;
        setState(() => _uploadingIndex = i);
        final id = await api.uploadMedia(UploadMedia(
          imageBytes: it.full,
          imageMime: 'image/webp',
          thumbBytes: it.thumb,
          width: it.width,
          height: it.height,
        ));
        if (!mounted) return;
        setState(() => it.mediaId = id);
      }

      // All photos are up — assemble the post in one small JSON request.
      setState(() => _uploadingIndex = null);
      final post = await api.createPost(
        mediaIds: [for (final it in _items) it.mediaId!],
        caption: _caption.text.trim(),
        tenantIds: _audience(),
      );
      _onPosted(post);
    } catch (e) {
      setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() { _uploading = false; _uploadingIndex = null; });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('New post')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_items.isEmpty && _video == null && !_processing) ...[
                  if (_retrySource != null) ...[
                    if (_error != null)
                      Padding(padding: const EdgeInsets.only(top: 16), child: Text(_error!, style: const TextStyle(color: Colors.red))),
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      icon: const Icon(Icons.refresh),
                      label: const Text('Try again'),
                      onPressed: () => _prepareVideo(_retrySource!),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton(onPressed: _startOver, child: const Text('Start over')),
                  ] else
                    _pickerButtons(),
                ],
                if (_video != null) _videoPreview(),
                if (_video != null && ref.watch(showDebugInfoProvider)) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Source: ${videoStats(bytes: _video!.sourceBytes, durationMs: _video!.probe.durationMs, width: _video!.probe.width, height: _video!.probe.height)}\n'
                    'Output: ${videoStats(bytes: _video!.outBytes, durationMs: _video!.out.durationMs, width: _video!.out.width, height: _video!.out.height)}',
                    style: TextStyle(color: Colors.grey.shade600, fontSize: 12),
                  ),
                ],
                if (_items.isNotEmpty) ...[
                  _carouselPreview(),
                  if (ref.watch(showDebugInfoProvider)) ...[
                    const SizedBox(height: 8),
                    AnimatedBuilder(
                      animation: _previewCtrl,
                      builder: (_, __) {
                        // Same clamp as the n/N counter: after a remove, page can point past the last photo.
                        final i = (_previewCtrl.hasClients && _previewCtrl.page != null ? _previewCtrl.page!.round() : 0)
                            .clamp(0, _items.length - 1);
                        final it = _items[i];
                        return Text(
                          'Photo ${i + 1}: picked ${formatBytes(it.pickedBytes)} · upload ${it.width}×${it.height} '
                          '${formatBytes(it.full.length)} · feed ${formatBytes(it.thumb.length)}',
                          style: TextStyle(color: Colors.grey.shade600, fontSize: 12),
                        );
                      },
                    ),
                  ],
                  const SizedBox(height: 8),
                  Text(
                    '${_items.length} of $_maxMedia photo${_maxMedia == 1 ? "" : "s"}',
                    style: TextStyle(color: Colors.grey.shade600, fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  if (_remaining > 0)
                    Row(children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.add_a_photo, size: 18),
                          label: const Text('Add more'),
                          onPressed: _processing || _uploading ? null : _pickFromLibrary,
                        ),
                      ),
                    ]),
                ],
                if (_items.isNotEmpty || _video != null) ...[
                  const SizedBox(height: 12),
                  MentionTextField(
                    controller: _caption,
                    decoration: const InputDecoration(labelText: 'Caption (optional)', border: OutlineInputBorder()),
                    minLines: 1,
                    maxLines: 3,
                  ),
                  const SizedBox(height: 12),
                  if (_tenants.length > 1) ...[
                    Text('Share with', style: TextStyle(color: Colors.grey.shade600, fontSize: 12)),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final t in _tenants)
                          FilterChip(
                            label: Text(t.name),
                            selected: _selectedTenants.contains(t.id),
                            onSelected: _uploading
                                ? null
                                : (on) => setState(() {
                                      if (on) {
                                        _selectedTenants.add(t.id);
                                      } else if (_selectedTenants.length > 1) {
                                        // Keep at least one audience selected.
                                        _selectedTenants.remove(t.id);
                                      }
                                    }),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (_error != null)
                    Padding(padding: const EdgeInsets.only(bottom: 12), child: Text(_error!, style: const TextStyle(color: Colors.red))),
                  FilledButton.icon(
                    icon: _uploading
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.send),
                    label: Text(_submitLabel),
                    onPressed: _uploading || _processing ? null : _submit,
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    onPressed: _uploading || _processing ? null : _startOver,
                    child: const Text('Start over'),
                  ),
                ],
                if (_processing)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: _videoStage == null
                        ? const Center(child: CircularProgressIndicator())
                        : Column(children: [
                            LinearProgressIndicator(value: _videoProgress),
                            const SizedBox(height: 8),
                            Text(_videoStage!),
                          ]),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _pickerButtons() {
    return Column(children: [
      const SizedBox(height: 16),
      FilledButton.icon(
        icon: const Icon(Icons.camera_alt),
        label: const Text('Take photo'),
        onPressed: _pickFromCamera,
      ),
      const SizedBox(height: 12),
      OutlinedButton.icon(
        icon: const Icon(Icons.photo_library),
        label: Text(_maxMedia > 1 ? 'Choose up to $_maxMedia from library' : 'Choose from library'),
        onPressed: _pickFromLibrary,
      ),
      const SizedBox(height: 24),
      OutlinedButton.icon(
        icon: const Icon(Icons.video_library),
        label: const Text('Choose video'),
        onPressed: _pickVideo,
      ),
      const SizedBox(height: 8),
      Text('Videos: up to 30 seconds, one video per post.',
          style: TextStyle(color: Colors.grey.shade600, fontSize: 12), textAlign: TextAlign.center),
    ]);
  }

  Widget _videoPreview() {
    final v = _video!;
    final ar = paneAspectRatio([v.out.height > 0 ? v.out.width / v.out.height : 1.0]);
    return AspectRatio(
      aspectRatio: ar,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Stack(fit: StackFit.expand, children: [
          ColoredBox(color: Colors.black, child: Image.memory(v.cover, fit: BoxFit.contain)),
          const Center(child: Icon(Icons.play_circle_fill, size: 56, color: Colors.white70)),
          Positioned(
            right: 8, bottom: 8,
            child: DecoratedBox(
              decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(12)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Text(formatClipDuration(v.out.durationMs), style: const TextStyle(color: Colors.white, fontSize: 12)),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _carouselPreview() {
    // Tallest photo sets the pane ratio (see paneAspectRatio); others are letter-boxed.
    final ar = paneAspectRatio(_items.map((it) => it.height > 0 ? it.width / it.height : 1.0));
    final ctrl = _previewCtrl;
    return Column(children: [
      AspectRatio(
        aspectRatio: ar,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Stack(children: [
            PageView.builder(
              controller: ctrl,
              itemCount: _items.length,
              itemBuilder: (_, i) {
                final it = _items[i];
                return Container(
                  color: Colors.black,
                  child: Center(child: Image.memory(it.full, fit: BoxFit.contain)),
                );
              },
            ),
            if (_items.length > 1)
              Positioned(
                top: 8, right: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: AnimatedBuilder(
                    animation: ctrl,
                    builder: (_, __) {
                      // Clamp: after a remove, ctrl.page can point past the last photo until the next scroll.
                      final page = (ctrl.hasClients && ctrl.page != null ? ctrl.page!.round() : 0).clamp(0, _items.length - 1);
                      return Text('${page + 1}/${_items.length}', style: const TextStyle(color: Colors.white, fontSize: 12));
                    },
                  ),
                ),
              ),
          ]),
        ),
      ),
      const SizedBox(height: 8),
      // Strip of small thumbnails with delete affordances.
      SizedBox(
        height: 64,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: _items.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (_, i) {
            final it = _items[i];
            return Stack(clipBehavior: Clip.none, children: [
              Semantics(
                button: true,
                label: 'Crop photo ${i + 1}',
                enabled: !(_uploading || _processing),
                child: GestureDetector(
                  onTap: _uploading || _processing ? null : () => _cropAt(i),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: Image.memory(it.thumb, width: 64, height: 64, fit: BoxFit.cover),
                  ),
                ),
              ),
              const Positioned(
                left: 4, bottom: 4,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                    child: Padding(padding: EdgeInsets.all(3), child: Icon(Icons.crop, color: Colors.white, size: 12)),
                  ),
                ),
              ),
              Positioned(
                top: -6, right: -6,
                child: InkWell(
                  onTap: _uploading || _processing ? null : () => _removeAt(i),
                  child: Container(
                    decoration: const BoxDecoration(color: Colors.black87, shape: BoxShape.circle),
                    padding: const EdgeInsets.all(2),
                    child: const Icon(Icons.close, color: Colors.white, size: 14),
                  ),
                ),
              ),
            ]);
          },
        ),
      ),
    ]);
  }

}

class _PickedVideo {
  final XFile source;
  final CompressedVideo out;
  final Uint8List cover;
  // For the admin debug-info lines.
  final VideoProbe probe;
  final int sourceBytes;
  final int outBytes;
  // Resume state for Retry.
  String? mediaId;
  bool coverDone = false;
  _PickedVideo({required this.source, required this.out, required this.cover, required this.probe, required this.sourceBytes, required this.outBytes});

  // The picker's copy of the source can be hundreds of MB.
  void deleteFiles() {
    File(out.path).delete().ignore();
    File(source.path).delete().ignore();
  }
}

class _PickedItem {
  final XFile source;
  final Uint8List full;
  final Uint8List thumb;
  final int width;
  final int height;
  final int pickedBytes; // for the admin debug-info line
  // Set once this photo has uploaded to /media. Kept across a failed submit so
  // a retry only re-sends the photos that didn't make it.
  String? mediaId;
  _PickedItem({required this.source, required this.full, required this.thumb, required this.width, required this.height, required this.pickedBytes});
}

Future<_Processed> _processImage(Uint8List bytes) async {
  final full = await FlutterImageCompress.compressWithList(
    bytes,
    minWidth: _kFullMaxEdge,
    minHeight: _kFullMaxEdge,
    quality: _kFullQuality,
    format: CompressFormat.webp,
    keepExif: false,
  );
  if (full.isEmpty) throw Exception('Could not compress full image');

  final thumb = await FlutterImageCompress.compressWithList(
    full,
    minWidth: _kThumbMaxEdge,
    minHeight: _kThumbMaxEdge,
    quality: _kThumbQuality,
    format: CompressFormat.webp,
    keepExif: false,
  );
  if (thumb.isEmpty) throw Exception('Could not compress thumb image');

  final dims = await _imageDimensions(full);
  return _Processed(full: full, thumb: thumb, width: dims.$1, height: dims.$2);
}

Future<(int, int)> _imageDimensions(Uint8List bytes) async {
  final completer = Completer<ui.Image>();
  ui.decodeImageFromList(bytes, completer.complete);
  final img = await completer.future;
  final wh = (img.width, img.height);
  img.dispose();
  return wh;
}

class _Processed {
  final Uint8List full;
  final Uint8List thumb;
  final int width;
  final int height;
  _Processed({required this.full, required this.thumb, required this.width, required this.height});
}
