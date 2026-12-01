/// Whether the native V2Ray service is running right now, and how the last
/// session ended if it isn't.
///
/// Unlike [V2RayStatus] (pushed every second while connected), this is asked
/// for, so the app can learn the real state after it was closed or
/// backgrounded and missed the stop update.
class V2RayServiceState {
  /// True while the tunnel / proxy service is up.
  final bool isRunning;

  /// Why the last session stopped, e.g. [V2RayServiceState.trafficLimitReached].
  /// Empty for a normal stop, an unknown reason, or while [isRunning].
  final String stopReason;

  /// Upload / download totals when the last session stopped (bytes).
  final int upload;
  final int download;

  /// When the last session stopped, or null if unknown.
  final DateTime? stoppedAt;

  /// Same value as [V2RayStatus.trafficLimitReached].
  static const String trafficLimitReached = 'TRAFFIC_LIMIT_REACHED';

  bool get isTrafficLimitReached => stopReason == trafficLimitReached;

  const V2RayServiceState({
    required this.isRunning,
    this.stopReason = '',
    this.upload = 0,
    this.download = 0,
    this.stoppedAt,
  });

  factory V2RayServiceState.fromMap(Map<dynamic, dynamic> map) {
    final stoppedAtMs = (map['stoppedAt'] as num?)?.toInt() ?? 0;
    return V2RayServiceState(
      isRunning: map['running'] == true,
      stopReason: (map['stopReason'] as String?) ?? '',
      upload: (map['upload'] as num?)?.toInt() ?? 0,
      download: (map['download'] as num?)?.toInt() ?? 0,
      stoppedAt: stoppedAtMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(stoppedAtMs)
          : null,
    );
  }

  @override
  String toString() =>
      'V2RayServiceState(isRunning: $isRunning, stopReason: $stopReason, '
      'upload: $upload, download: $download, stoppedAt: $stoppedAt)';
}
