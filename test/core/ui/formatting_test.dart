import 'package:flutter_test/flutter_test.dart';
import 'package:scanner/core/ui/formatting.dart';

void main() {
  test('formatBytes', () {
    expect(formatBytes(512), '512 B');
    expect(formatBytes(820400), '820 KB');
    expect(formatBytes(3400000), '3.4 MB');
    expect(formatBytes(48600000), '49 MB');
  });
}
