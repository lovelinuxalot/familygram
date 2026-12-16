import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../util/error_message.dart';
import '../util/time.dart';
import '../util/video_tools.dart';

const kMaxVideoMs = 20000;

class VideoTrimResult {
  final int startMs;
  final int durationMs;
  const VideoTrimResult(this.startMs, this.durationMs);
}

// Pick a part of 20 s or less from a longer video. Returns a VideoTrimResult,
// or null when the user goes back. See docs/design/2026-12-16-video-posts.md §7.
class VideoTrimScreen extends StatefulWidget {
  final String path;
  final int durationMs;
  const VideoTrimScreen({super.key, required this.path, required this.durationMs});

  @override
  State<VideoTrimScreen> createState() => _VideoTrimScreenState();
}

class _VideoTrimScreenState extends State<VideoTrimScreen> {
  static const _frameCount = 10;
  late final VideoPlayerController _ctrl = VideoPlayerController.file(File(widget.path));
  List<Uint8List> _frames = const [];
  double _startMs = 0;
  String? _error;

  int get _windowMs => widget.durationMs < kMaxVideoMs ? widget.durationMs : kMaxVideoMs;

  @override
  void initState() {
    super.initState();
    _ctrl.initialize().then((_) {
      if (!mounted) return;
      setState(() {});
      _ctrl.addListener(_loopWindow);
      _ctrl.play();
    }).catchError((Object e) {
      if (mounted) setState(() => _error = friendlyError(e));
    });
    final step = widget.durationMs / _frameCount;
    VideoTools.frames(widget.path, [for (var i = 0; i < _frameCount; i++) (step * (i + 0.5)).round()], maxHeight: 120)
        .then((f) {
      if (mounted) setState(() => _frames = f);
    }).catchError((Object e) {
      if (mounted) setState(() => _error = friendlyError(e));
    });
  }

  // Loop the preview inside the selected window. Only the end check: a drag end seeks to the start.
  void _loopWindow() {
    final pos = _ctrl.value.position.inMilliseconds;
    if (pos >= _startMs + _windowMs) {
      _ctrl.seekTo(Duration(milliseconds: _startMs.round()));
    }
  }

  @override
  void dispose() {
    _ctrl.removeListener(_loopWindow);
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final endMs = _startMs + _windowMs;
    return Scaffold(
      appBar: AppBar(title: const Text('Choose 20 seconds')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            Expanded(
              child: Center(
                child: _error != null
                    ? Text(_error!, style: const TextStyle(color: Colors.red))
                    : _ctrl.value.isInitialized
                        ? AspectRatio(aspectRatio: _ctrl.value.aspectRatio, child: VideoPlayer(_ctrl))
                        : const CircularProgressIndicator(),
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(height: 64, child: LayoutBuilder(builder: (_, box) => _strip(box.maxWidth))),
            const SizedBox(height: 8),
            Text('${formatClipDuration(_startMs.round())}–${formatClipDuration(endMs.round())}'),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () => Navigator.of(context).pop(VideoTrimResult(_startMs.round(), _windowMs)),
                child: const Text('Use this part'),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  // Frame strip with a draggable window of 20 s.
  Widget _strip(double width) {
    final total = widget.durationMs.toDouble();
    final windowWidth = width * _windowMs / total;
    final left = width * _startMs / total;
    return Semantics(
      label: 'Selected part, drag to move',
      child: GestureDetector(
        onHorizontalDragUpdate: (d) => setState(() {
          _startMs = (_startMs + d.delta.dx / width * total).clamp(0, total - _windowMs).toDouble();
        }),
        onHorizontalDragEnd: (_) => _ctrl.seekTo(Duration(milliseconds: _startMs.round())),
        child: Stack(children: [
          Row(children: [
            for (final f in _frames) Expanded(child: Image.memory(f, height: 64, fit: BoxFit.cover)),
            if (_frames.isEmpty) Expanded(child: Container(color: Colors.grey.shade300)),
          ]),
          Positioned(
            left: left,
            width: windowWidth,
            top: 0,
            bottom: 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: Theme.of(context).colorScheme.primary, width: 3),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
