import 'package:flutter_test/flutter_test.dart';
import 'package:recettas/utils/build_info.dart';

void main() {
  test('build time is shown in GMT-3 whatever the device zone', () {
    expect(BuildInfo.formatGmt3(DateTime.utc(2026, 12, 7, 19, 5)), '07/12/2026 16:05');
    // Crossing midnight backwards.
    expect(BuildInfo.formatGmt3(DateTime.utc(2027, 1, 1, 1, 30)), '31/12/2026 22:30');
    // A local DateTime is converted to UTC first.
    final local = DateTime.utc(2026, 12, 7, 19, 5).toLocal();
    expect(BuildInfo.formatGmt3(local), '07/12/2026 16:05');
  });
}
