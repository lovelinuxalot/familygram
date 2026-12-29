import 'package:flutter/services.dart';

import 'log.dart';

// Dart side of the native video plugin (VideoTools.swift / VideoTools.kt).
// See docs/design/2026-12-16-video-posts.md §4.

class VideoProbe {
  final int durationMs;
  final int width;
  final int height;
  final bool hasAudio;
  const VideoProbe(this.durationMs, this.width, this.height, this.hasAudio);
}

class CompressedVideo {
  final String path;
  final int width;
  final int height;
  final int durationMs;
  const CompressedVideo(this.path, this.width, this.height, this.durationMs);
}

// Debug-info line, e.g. "1080×1920 · 20.0 s · 10.4 MB · 4.2 Mbit/s". The bitrate includes audio and container.
String videoStats({required int bytes, required int durationMs, required int width, required int height}) {
  final rate = durationMs > 0 ? (bytes * 8 / (durationMs * 1000)).toStringAsFixed(1) : '?';
  return '$width×$height · ${(durationMs / 1000).toStringAsFixed(1)} s · '
      '${(bytes / 1e6).toStringAsFixed(1)} MB · $rate Mbit/s';
}

// User-facing failure from the native side; friendlyError shows the message.
class VideoToolsException implements Exception {
  final String message;
  const VideoToolsException(this.message);
  @override
  String toString() => message;
}

class VideoTools {
  static const _channel = MethodChannel('familygram/video');
  static const _progress = EventChannel('familygram/video/progress');

  // Compression progress, 0.0 to 1.0.
  static Stream<double> get progress =>
      _progress.receiveBroadcastStream().map((e) => (e as num).toDouble());

  static Future<VideoProbe> probe(String path) async {
    final m = await _call<Map>('probe', {'path': path});
    return VideoProbe(
      (m['durationMs'] as num).toInt(),
      (m['width'] as num).toInt(),
      (m['height'] as num).toInt(),
      m['hasAudio'] == true,
    );
  }

  static Future<List<Uint8List>> frames(String path, List<int> timesMs, {int maxHeight = 160}) async {
    final list = await _call<List>('frames', {'path': path, 'timesMs': timesMs, 'maxHeight': maxHeight});
    return list.cast<Uint8List>();
  }

  static Future<CompressedVideo> compress(String path, {required int startMs, required int durationMs}) async {
    final m = await _call<Map>('compress', {'path': path, 'startMs': startMs, 'durationMs': durationMs});
    if (m['codec'] != 'hevc') {
      flog('video: unexpected codec ${m['codec']}');
      throw const VideoToolsException('This phone cannot prepare videos.');
    }
    return CompressedVideo(
      m['path'] as String,
      (m['width'] as num).toInt(),
      (m['height'] as num).toInt(),
      (m['durationMs'] as num).toInt(),
    );
  }

  // Stops a running compress (the user left the screen). Its pending call fails with "stopped".
  static Future<void> cancel() => _channel.invokeMethod<void>('cancel');

  static Future<T> _call<T>(String method, Map<String, Object> args) async {
    try {
      return (await _channel.invokeMethod<T>(method, args)) as T;
    } on PlatformException catch (e) {
      flog('video: $method failed ${e.code}: ${e.message}');
      switch (e.code) {
        case 'unsupported':
          throw const VideoToolsException('This phone cannot prepare videos.');
        case 'stopped':
          throw const VideoToolsException('Video preparation stopped. Try again.');
        case 'busy':
          throw const VideoToolsException('Another video is still being prepared. Try again in a moment.');
        default:
          throw const VideoToolsException('Could not prepare the video. Try again.');
      }
    }
  }
}
