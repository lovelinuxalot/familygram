// Decimal units (10^3 steps), the same as ffprobe and Cloudflare: "999 B", "250.0 MB", "9.9 GB".
String formatBytes(int bytes) {
  if (bytes < 1000) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var v = bytes / 1000;
  var i = 0;
  // Step up when the rounded value reaches 1000, so 999,999 B shows "1.0 MB", not "1000.0 KB".
  while (double.parse(v.toStringAsFixed(1)) >= 1000 && i < units.length - 1) {
    v /= 1000;
    i++;
  }
  return '${v.toStringAsFixed(1)} ${units[i]}';
}
