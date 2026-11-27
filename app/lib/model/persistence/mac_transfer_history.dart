class MacTransferHistoryEntry {
  final String id;
  final String name;
  final String kind;
  final DateTime completedAt;
  final bool sent;
  final String? path;
  final String? bookmark;

  const MacTransferHistoryEntry({
    required this.id,
    required this.name,
    required this.kind,
    required this.completedAt,
    required this.sent,
    this.path,
    this.bookmark,
  });

  factory MacTransferHistoryEntry.fromJson(Map<String, dynamic> json) => MacTransferHistoryEntry(
    id: json['id'] as String,
    name: json['name'] as String,
    kind: json['kind'] as String,
    completedAt: DateTime.fromMillisecondsSinceEpoch(
      json['completedAt'] as int,
    ),
    sent: json['sent'] as bool,
    path: json['path'] as String?,
    bookmark: json['bookmark'] as String?,
  );

  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'kind': kind,
    'completedAt': completedAt.millisecondsSinceEpoch,
    'sent': sent,
    'path': ?path,
    'bookmark': ?bookmark,
  };
}

List<MacTransferHistoryEntry> mergeMacTransferHistory(
  Iterable<Iterable<MacTransferHistoryEntry>> histories, {
  int? limit,
}) {
  final entries = <(bool, String), MacTransferHistoryEntry>{};
  for (final entry in histories.expand((history) => history)) {
    entries.putIfAbsent((entry.sent, entry.id), () => entry);
  }
  final ordered = entries.values.toList()..sort((left, right) => right.completedAt.compareTo(left.completedAt));
  return limit == null ? ordered : ordered.take(limit).toList();
}

String macHistoryTime(
  DateTime timestamp,
  DateTime now, {
  required bool chinese,
}) {
  final minutes = now.difference(timestamp).inMinutes;
  if (minutes < 1) return chinese ? '刚刚' : 'Just now';
  if (minutes < 60) return chinese ? '$minutes 分钟前' : '$minutes min ago';
  if (minutes < 120) return chinese ? '1 小时前' : '1 hour ago';

  final local = timestamp.toLocal();
  final today = now.toLocal();
  // Count calendar dates independently of daylight saving time.
  final days = DateTime.utc(
    today.year,
    today.month,
    today.day,
  ).difference(DateTime.utc(local.year, local.month, local.day)).inDays;
  switch (days) {
    case 0:
      final hours = minutes ~/ 60;
      return chinese ? '$hours 小时前' : '$hours hours ago';
    case 1:
      return chinese ? '昨天' : 'Yesterday';
    case 2:
      return chinese ? '前天' : 'Two days ago';
    default:
      return '${local.year}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';
  }
}
