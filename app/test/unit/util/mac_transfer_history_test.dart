import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/model/persistence/mac_transfer_history.dart';

void main() {
  final now = DateTime(2026, 11, 26, 0, 45);

  test('recent transfers keep elapsed labels across midnight', () {
    expect(
      macHistoryTime(
        now.subtract(const Duration(seconds: 59)),
        now,
        chinese: true,
      ),
      '刚刚',
    );
    expect(
      macHistoryTime(
        now.subtract(const Duration(minutes: 59)),
        now,
        chinese: true,
      ),
      '59 分钟前',
    );
    expect(
      macHistoryTime(
        now.subtract(const Duration(minutes: 119)),
        now,
        chinese: true,
      ),
      '1 小时前',
    );
  });

  test('older transfers use the local calendar', () {
    expect(
      macHistoryTime(
        now.subtract(const Duration(hours: 2)),
        now,
        chinese: true,
      ),
      '昨天',
    );
    expect(
      macHistoryTime(DateTime(2026, 11, 24, 23, 59), now, chinese: true),
      '前天',
    );
    expect(
      macHistoryTime(DateTime(2026, 11, 23), now, chinese: true),
      '2026-11-23',
    );
    expect(
      macHistoryTime(now, now.add(const Duration(hours: 4)), chinese: true),
      '4 小时前',
    );
  });

  test(
    'complete files are deduplicated by ID and limited to the newest 30',
    () {
      final entries = [
        for (var i = 0; i < 31; i++)
          MacTransferHistoryEntry(
            id: '$i',
            name: '$i.pdf',
            kind: 'pdf',
            completedAt: now.add(Duration(seconds: i)),
            sent: true,
          ),
      ];
      final history = mergeMacTransferHistory([
        entries.reversed,
        [entries.last],
      ], limit: 30);
      expect(history.length, 30);
      expect(history.first.id, '30');
      expect(history.last.id, '1');
    },
  );

  test('received and sent files with the same ID have separate rows', () {
    final received = MacTransferHistoryEntry(
      id: 'id',
      name: 'received.png',
      kind: 'image',
      completedAt: now,
      sent: false,
    );
    final sent = MacTransferHistoryEntry(
      id: 'id',
      name: 'sent.txt',
      kind: 'text',
      completedAt: now.add(const Duration(seconds: 1)),
      sent: true,
      path: '/Users/test/Downloads/sent.txt',
      bookmark: 'test-bookmark',
    );
    final encoded = MacTransferHistoryEntry.fromJson(sent.toJson());
    expect(encoded.completedAt, sent.completedAt);
    expect(encoded.path, sent.path);
    expect(encoded.bookmark, sent.bookmark);
    final legacy = MacTransferHistoryEntry.fromJson(received.toJson());
    expect(legacy.path, isNull);
    expect(legacy.bookmark, isNull);
    expect(
      mergeMacTransferHistory([
        [received],
        [encoded],
      ]).map((row) => row.name),
      ['sent.txt', 'received.png'],
    );
  });
}
