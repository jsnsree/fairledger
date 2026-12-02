/// Hybrid Logical Clock timestamp for deterministic offline event ordering.
/// Format: `<13-digit-wallMillis>-<4-digit-logical>-<nodeId>`
class HlcTimestamp implements Comparable<HlcTimestamp> {
  const HlcTimestamp({
    required this.wallMillis,
    required this.logical,
    required this.nodeId,
  });

  final int wallMillis;
  final int logical;
  final String nodeId;

  static final RegExp _digitsOnly = RegExp(r'^\d+$');

  static HlcTimestamp _buildWithCarry(
    int wallMillis,
    int logical,
    String nodeId,
  ) {
    if (logical > 9999) {
      return HlcTimestamp(
        wallMillis: wallMillis + 1,
        logical: 0,
        nodeId: nodeId,
      );
    }
    return HlcTimestamp(
      wallMillis: wallMillis,
      logical: logical,
      nodeId: nodeId,
    );
  }

  static HlcTimestamp initial(String nodeId) => HlcTimestamp(
        wallMillis: DateTime.now().toUtc().millisecondsSinceEpoch,
        logical: 0,
        nodeId: nodeId,
      );

  /// Generates the next local timestamp monotonically after [previous].
  static HlcTimestamp nextLocal(HlcTimestamp? previous, String nodeId,
      {int? nowMillis}) {
    final physical = nowMillis ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    if (previous == null) {
      return HlcTimestamp(wallMillis: physical, logical: 0, nodeId: nodeId);
    }
    if (physical > previous.wallMillis) {
      return HlcTimestamp(wallMillis: physical, logical: 0, nodeId: nodeId);
    }
    return _buildWithCarry(
      previous.wallMillis,
      previous.logical + 1,
      nodeId,
    );
  }

  /// Advances local clock upon receiving a [remote] timestamp.
  static HlcTimestamp mergeRemote(
    HlcTimestamp? local,
    HlcTimestamp remote,
    String nodeId, {
    int? nowMillis,
  }) {
    final physical = nowMillis ?? DateTime.now().toUtc().millisecondsSinceEpoch;
    final localWall = local?.wallMillis ?? 0;
    final maxWall = [physical, localWall, remote.wallMillis]
        .reduce((a, b) => a > b ? a : b);

    if (maxWall == physical && maxWall > localWall && maxWall > remote.wallMillis) {
      return HlcTimestamp(wallMillis: maxWall, logical: 0, nodeId: nodeId);
    }
    if (local != null &&
        maxWall == local.wallMillis &&
        maxWall == remote.wallMillis) {
      final maxLogical =
          local.logical > remote.logical ? local.logical : remote.logical;
      return _buildWithCarry(maxWall, maxLogical + 1, nodeId);
    }
    if (local != null && maxWall == local.wallMillis) {
      return _buildWithCarry(maxWall, local.logical + 1, nodeId);
    }
    return _buildWithCarry(maxWall, remote.logical + 1, nodeId);
  }

  factory HlcTimestamp.parse(String raw) {
    final firstDash = raw.indexOf('-');
    final secondDash = firstDash < 0 ? -1 : raw.indexOf('-', firstDash + 1);
    if (firstDash <= 0 || secondDash <= firstDash + 1) {
      throw FormatException('Invalid HLC timestamp: $raw');
    }
    final wallPart = raw.substring(0, firstDash);
    final logicalPart = raw.substring(firstDash + 1, secondDash);
    final nodeId = raw.substring(secondDash + 1);

    if (nodeId.trim().isEmpty) {
      throw FormatException('Invalid HLC timestamp (empty nodeId): $raw');
    }
    if (!_digitsOnly.hasMatch(wallPart) || !_digitsOnly.hasMatch(logicalPart)) {
      throw FormatException('Invalid HLC timestamp: $raw');
    }

    final wallMillis = int.tryParse(wallPart);
    final logical = int.tryParse(logicalPart);
    if (wallMillis == null ||
        logical == null ||
        wallMillis < 0 ||
        logical < 0) {
      throw FormatException('Invalid HLC timestamp: $raw');
    }

    return HlcTimestamp(
      wallMillis: wallMillis,
      logical: logical,
      nodeId: nodeId,
    );
  }

  @override
  int compareTo(HlcTimestamp other) {
    final wallCmp = wallMillis.compareTo(other.wallMillis);
    if (wallCmp != 0) return wallCmp;
    final logCmp = logical.compareTo(other.logical);
    if (logCmp != 0) return logCmp;
    return nodeId.compareTo(other.nodeId);
  }

  @override
  String toString() {
    RangeError.checkNotNegative(wallMillis, 'wallMillis');
    RangeError.checkNotNegative(logical, 'logical');
    if (nodeId.trim().isEmpty) {
      throw const FormatException('HLC nodeId cannot be empty');
    }
    final wallStr = wallMillis.toString().padLeft(13, '0');
    final logStr = logical.toString().padLeft(4, '0');
    return '$wallStr-$logStr-$nodeId';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HlcTimestamp &&
          wallMillis == other.wallMillis &&
          logical == other.logical &&
          nodeId == other.nodeId;

  @override
  int get hashCode => Object.hash(wallMillis, logical, nodeId);
}
