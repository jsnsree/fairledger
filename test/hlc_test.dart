import 'package:fairledger/domain/hlc.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('HlcTimestamp', () {
    test('increments logical counter when physical clock has not advanced', () {
      final t1 = HlcTimestamp.nextLocal(null, 'nodeA', nowMillis: 5000);
      final t2 = HlcTimestamp.nextLocal(t1, 'nodeA', nowMillis: 5000);
      expect(t2.wallMillis, 5000);
      expect(t2.logical, 1);
      expect(t2.compareTo(t1) > 0, isTrue);
    });

    test('mergeRemote advances past remote future clock', () {
      const local = HlcTimestamp(wallMillis: 1000, logical: 2, nodeId: 'nodeA');
      const remote = HlcTimestamp(wallMillis: 9000, logical: 4, nodeId: 'nodeB');
      final merged = HlcTimestamp.mergeRemote(
        local,
        remote,
        'nodeA',
        nowMillis: 2000,
      );
      expect(merged.wallMillis, 9000);
      expect(merged.logical, 5);
      expect(merged.compareTo(remote) > 0, isTrue);
    });

    test('round-trips string serialization', () {
      const orig = HlcTimestamp(
        wallMillis: 1733097600000,
        logical: 7,
        nodeId: 'user@example.com',
      );
      final parsed = HlcTimestamp.parse(orig.toString());
      expect(parsed, orig);
    });
  });
}
