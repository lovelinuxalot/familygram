import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:screen_protector/screen_protector.dart';
import 'package:video_player/video_player.dart';

import '../models/models.dart';
import '../state/auth.dart';
import '../state/debug_info.dart';
import '../util/error_message.dart';
import '../util/share.dart';
import '../util/video_cache.dart';
import '../util/video_tools.dart';

// Full-screen player for a video post. Plays the cached file (see video_cache.dart).
class VideoViewerScreen extends ConsumerStatefulWidget {
  final Post post;
  const VideoViewerScreen({super.key, required this.post});

  @override
  ConsumerState<VideoViewerScreen> createState() => _VideoViewerScreenState();
}

class _VideoViewerScreenState extends ConsumerState<VideoViewerScreen> {
  VideoPlayerController? _ctrl;
  String? _error;
  bool _recording = false;
  int _fileBytes = 0; // for the admin debug-info line

  @override
  void initState() {
    super.initState();
    if (Platform.isIOS) {
      // The secure layer hides the picture but not the sound: pause while the screen is recorded.
      ScreenProtector.addListener(null, _onRecording);
      ScreenProtector.isRecording().then(_onRecording).ignore();
    }
    _load();
  }

  Future<void> _load() async {
    VideoPlayerController? ctrl;
    try {
      final file = await videoFile(ref.read(apiClientProvider), widget.post);
      ctrl = VideoPlayerController.file(file);
      await ctrl.initialize();
      final bytes = await file.length().catchError((_) => 0); // debug info only
      if (!mounted) {
        ctrl.dispose();
        return;
      }
      setState(() {
        _ctrl = ctrl;
        _fileBytes = bytes;
      });
      if (!_recording) ctrl.play();
    } catch (e) {
      ctrl?.dispose();
      if (mounted) setState(() => _error = friendlyError(e));
    }
  }

  void _onRecording(bool recording) {
    if (!mounted) return;
    setState(() => _recording = recording);
    if (recording) _ctrl?.pause();
  }

  @override
  void dispose() {
    if (Platform.isIOS) ScreenProtector.removeListener();
    _ctrl?.dispose();
    super.dispose();
  }

  void _toggle() {
    final c = _ctrl;
    if (c == null || _recording) return;
    setState(() => c.value.isPlaying ? c.pause() : c.play());
  }

  @override
  Widget build(BuildContext context) {
    final c = _ctrl;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        actions: widget.post.canDownload
            ? [
                Builder(builder: (inner) => IconButton(
                  tooltip: 'Share',
                  icon: const Icon(Icons.ios_share),
                  onPressed: () => sharePost(inner, widget.post),
                )),
              ]
            : null,
      ),
      body: SafeArea(
        child: Center(
          child: _error != null
              ? Text(_error!, style: const TextStyle(color: Colors.white), textAlign: TextAlign.center)
              : c == null
                  ? const CircularProgressIndicator(color: Colors.white)
                  : GestureDetector(
                      onTap: _toggle,
                      child: Stack(alignment: Alignment.center, children: [
                        AspectRatio(aspectRatio: c.value.aspectRatio, child: VideoPlayer(c)),
                        ValueListenableBuilder<VideoPlayerValue>(
                          valueListenable: c,
                          builder: (_, v, __) => v.isPlaying
                              ? const SizedBox.shrink()
                              : const Icon(Icons.play_circle_fill, size: 72, color: Colors.white70, semanticLabel: 'Play'),
                        ),
                        if (ref.watch(showDebugInfoProvider))
                          Positioned(
                            top: 8, left: 8, right: 8,
                            child: IgnorePointer(child: Center(child: DecoratedBox(
                              decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                child: Text(
                                  videoStats(
                                    bytes: _fileBytes,
                                    durationMs: c.value.duration.inMilliseconds,
                                    width: c.value.size.width.round(),
                                    height: c.value.size.height.round(),
                                  ),
                                  style: const TextStyle(color: Colors.white, fontSize: 12),
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            ))),
                          ),
                        if (_recording)
                          const Positioned(
                            bottom: 48,
                            child: Text('Playback pauses while the screen is recorded.',
                                style: TextStyle(color: Colors.white)),
                          ),
                        Positioned(
                          left: 0, right: 0, bottom: 0,
                          child: VideoProgressIndicator(c, allowScrubbing: true, padding: const EdgeInsets.all(12)),
                        ),
                      ]),
                    ),
        ),
      ),
    );
  }
}
