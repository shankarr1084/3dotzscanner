const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// "21 Nov 2026". Kept local to avoid an intl dependency for one format.
String formatDate(DateTime d) => '${d.day} ${_months[d.month - 1]} ${d.year}';

String pagesLabel(int n) => n == 1 ? '1 page' : '$n pages';

/// "820 KB", "3.4 MB" (decimal units, as the OS file browsers show).
String formatBytes(int bytes) {
  if (bytes < 1000) return '$bytes B';
  if (bytes < 1000 * 1000) return '${(bytes / 1000).round()} KB';
  final mb = bytes / (1000 * 1000);
  return '${mb < 10 ? mb.toStringAsFixed(1) : mb.round()} MB';
}
