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
