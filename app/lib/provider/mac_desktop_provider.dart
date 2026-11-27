import 'dart:async';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/model/persistence/favorite_device.dart';
import 'package:localsend_app/model/persistence/mac_transfer_history.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/file_transfer_provider.dart';
import 'package:localsend_app/provider/http_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/network/send_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/receive_history_provider.dart';
import 'package:localsend_app/util/message_preview.dart';
import 'package:localsend_app/util/native/cross_file_converters.dart';
import 'package:localsend_app/util/native/macos_channel.dart';
import 'package:localsend_app/util/native/tray_helper.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/file_status.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:localsend_isolates/rust/api/model.dart';
import 'package:localsend_isolates/util/rust.dart';
import 'package:logging/logging.dart';
import 'package:refena_flutter/refena_flutter.dart';

final _logger = Logger('MacDesktop');

String macDesktopText(String english, String chinese) => LocaleSettings.currentLocale.languageCode == 'zh' ? chinese : english;

typedef MacDesktopSettings = ({bool hideMenuBar, String? fingerprint});

final macDesktopProvider = NotifierProvider<MacDesktopService, MacDesktopSettings>(
  (ref) => MacDesktopService(),
);

class MacDesktopService extends Notifier<MacDesktopSettings> {
  PersistenceService get _persistence => ref.read(persistenceProvider);
  Future<Device?>? _currentProbe;
  String? _probingFingerprint;
  bool _sending = false;
  int _refreshRequest = 0;
  Timer? _refreshTimer;
  StreamSubscription<Object?>? _favoriteChanges;

  @override
  MacDesktopSettings init() => (
    hideMenuBar: _persistence.macHideMenuBar,
    fingerprint: _persistence.macQuickSendFingerprint,
  );

  Future<void> setMenuBarHidden(bool value) async {
    await setMacStatusBarVisible(!value);
    await _persistence.setMacHideMenuBar(value);
    state = (hideMenuBar: value, fingerprint: state.fingerprint);
  }

  Future<void> setTarget(String? fingerprint) async {
    await _persistence.setMacQuickSendFingerprint(fingerprint);
    state = (hideMenuBar: state.hideMenuBar, fingerprint: fingerprint);
    await publishTarget(checkReachability: false);
    _scheduleRefresh();
  }

  void start() {
    _refreshTimer ??= Timer.periodic(
      const Duration(minutes: 5),
      (_) => _scheduleRefresh(),
    );
    _favoriteChanges ??= ref.stream(favoritesProvider).listen((event) {
      if (_selectedFavorite(event.prev)?.alias != _selectedFavorite(event.next)?.alias) {
        _scheduleRefresh(publishSelection: true);
      }
    });
    _scheduleRefresh(publishSelection: true);
  }

  @override
  void dispose() {
    _refreshRequest++;
    _refreshTimer?.cancel();
    unawaited(_favoriteChanges?.cancel());
    super.dispose();
  }

  void _scheduleRefresh({bool publishSelection = false}) {
    unawaited(
      (() async {
        if (publishSelection) await publishTarget(checkReachability: false);
        await publishTarget();
      })().catchError((Object error, StackTrace stackTrace) {
        _logger.warning('Could not update the quick-send target.', error, stackTrace);
      }),
    );
  }

  FavoriteDevice? get _favorite => _selectedFavorite(ref.read(favoritesProvider));

  FavoriteDevice? _selectedFavorite(List<FavoriteDevice> devices) => devices.firstWhereOrNull((device) => device.fingerprint == state.fingerprint);

  Future<void> publishTarget({bool checkReachability = true}) async {
    final request = ++_refreshRequest;
    final favorite = _favorite;
    final checked = favorite != null && checkReachability;
    final target = checked ? await _probe(favorite) : null;
    if (request != _refreshRequest || favorite?.fingerprint != _favorite?.fingerprint) return;

    await updateMacQuickSendTarget({
      'alias': _favorite?.alias,
      'status': checked ? (target == null ? 'offline' : 'online') : 'unknown',
      'checkedAt': checked ? DateTime.now().millisecondsSinceEpoch : null,
    });
  }

  Future<Device?> _probe(FavoriteDevice favorite) async {
    final current = _currentProbe;
    if (_probingFingerprint == favorite.fingerprint && current != null) return current;

    _probingFingerprint = favorite.fingerprint;
    final request = _resolve(favorite);
    _currentProbe = request;
    try {
      return await request;
    } finally {
      if (identical(_currentProbe, request)) {
        _currentProbe = null;
        _probingFingerprint = null;
      }
    }
  }

  Future<Device?> _resolve(FavoriteDevice favorite) async {
    final client = ref.read(httpProvider).pinnedTo(favorite.fingerprint);
    final payload = ref.read(deviceFullInfoProvider).toRegisterDto();
    final attempted = <(String, int)>{};

    Future<Device?> attempt((String, int) address) async {
      if (!attempted.add(address)) return null;
      final (host, port) = address;
      try {
        final response = await client
            .register(protocol: ProtocolType.https, ip: host, port: port, payload: payload)
            .timeout(const Duration(seconds: 5));
        final device = response.body.toDevice(host, port, true);
        return device.fingerprint == favorite.fingerprint ? device : null;
      } catch (_) {
        return null;
      }
    }

    Future<Device?> tryDiscoveredAddress() async {
      final nearby = ref.read(nearbyDevicesProvider).devices[favorite.fingerprint];
      final host = nearby?.ip;
      if (nearby == null || host == null || !nearby.https) return null;
      return attempt((host, nearby.port));
    }

    final discovered = await tryDiscoveredAddress();
    if (discovered != null) return discovered;

    ref.redux(nearbyDevicesProvider).dispatch(StartMulticastScan());
    // Only TLS proves the certificate fingerprint matches the chosen favorite.
    final known = await attempt((favorite.ip, favorite.port));
    if (known != null) return known;

    // A phone that changed IP can respond to the announcement while the saved address is probed.
    await Future<void>.delayed(const Duration(milliseconds: 700));
    return tryDiscoveredAddress();
  }

  Future<Object?> handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'quickSendOpened':
        _scheduleRefresh();
        return null;
      case 'sendQuickFiles':
        final paths = (call.arguments as List).cast<String>();
        if (paths.isEmpty) return _result('Copy or drop files from Finder.', '请从 Finder 复制或拖入文件。');
        return _send(paths: paths);
      case 'sendQuickText':
        final text = call.arguments as String;
        if (text.trim().isEmpty) return _result('No text to send.', '没有可发送的文字。');
        if (!isMessagePreviewWithinLimit(text)) return _result('Text exceeds 16 KiB.', '文字超过 16 KiB。');
        return _send(message: CrossFileConverters.convertMessage(text));
      case 'getTransferHistory':
        return _history();
      default:
        throw MissingPluginException('Unknown macOS method: ${call.method}');
    }
  }

  Map<String, Object?> _result(
    String english,
    String chinese, {
    bool success = false,
  }) => {
    'phase': success ? 'complete' : 'error',
    'message': macDesktopText(english, chinese),
  };

  Future<Map<String, Object?>> _send({List<String> paths = const [], CrossFile? message}) async {
    if (_sending) return _result('A transfer is already in progress.', '正在进行另一项传输。');
    final favorite = _favorite;
    if (favorite == null) return _result('Choose a favorite device in Settings.', '请在设置中选择一台收藏设备。');

    _sending = true;
    String? sessionId;
    var messageAcknowledged = false;
    Timer? progressTimer;
    final send = ref.notifier(sendProvider);
    final transfer = ref.notifier(fileTransferProvider);
    try {
      final target = await _probe(favorite);
      if (favorite.fingerprint != _favorite?.fingerprint) return _result('The quick-send device changed.', '快捷发送设备已更换。');
      if (target == null) {
        _scheduleRefresh();
        return _result('The device is unreachable. Check that encryption is enabled on the receiving device.', '设备不可达，请确认接收端已开启加密。');
      }

      final files = [
        ?message,
        for (final path in paths)
          if (await FileSystemEntity.type(path) == FileSystemEntityType.file) await CrossFileConverters.convertFile(File(path)),
      ];
      if (message == null && files.length != paths.length) return _result('Only readable files can be sent.', '请选择可读取的普通文件。');
      if (favorite.fingerprint != _favorite?.fingerprint) return _result('The quick-send device changed.', '快捷发送设备已更换。');

      progressTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
        final id = sessionId;
        final session = id == null ? null : ref.read(sendProvider)[id];
        if (id == null || session == null || session.status != SessionStatus.sending) return;
        final active = session.files.entries.where((entry) => entry.value.token != null).toList();
        final progress =
            active
                .map(
                  (entry) => transfer.getProgress(sessionId: id, fileId: entry.key),
                )
                .sum /
            active.length;
        if (!progress.isFinite) return;
        unawaited(
          updateMacQuickSendProgress({
            'phase': 'sending',
            'progress': progress,
          }).catchError((Object error) {
            _logger.fine('Could not update the quick-send progress.', error);
          }),
        );
      });

      await send.startSession(
        target: target,
        files: files,
        background: true,
        quickSend: (
          sessionCreated: (id) => sessionId = id,
          messageAcknowledged: () => messageAcknowledged = true,
          pinVisible: (visible) async {
            await setMacQuickSendPinVisible(visible);
            if (visible) await showFromTray();
          },
        ),
      );

      final id = sessionId;
      final session = id == null ? null : ref.read(sendProvider)[id];
      final succeeded = id == null ? 0 : transfer.getStatuses(id).where((status) => status == FileStatus.finished).length;
      if (message != null && (messageAcknowledged || succeeded == files.length)) {
        return _result('Text sent.', '文字已发送。', success: true);
      }
      if (succeeded == files.length) {
        return _result('Files sent.', '文件已发送。', success: true);
      }
      if (succeeded > 0) {
        return _result('$succeeded of ${files.length} files sent.', '已发送 $succeeded / ${files.length} 个文件。');
      }
      return switch (session?.status) {
        SessionStatus.declined => _result('The receiver declined.', '对方拒绝接收。'),
        SessionStatus.recipientBusy => _result(
          'The receiver is busy.',
          '接收设备正忙。',
        ),
        SessionStatus.tooManyAttempts => _result(
          'Too many PIN attempts.',
          'PIN 尝试次数过多。',
        ),
        SessionStatus.finished =>
          message == null ? _result('No files accepted.', '对方未接收文件。') : _result('The receiver did not acknowledge the message.', '对方未确认接收文字。'),
        SessionStatus.canceledBySender || SessionStatus.canceledByReceiver || null => _result('Transfer canceled.', '传输已取消。'),
        _ => _result('Transfer failed.', '发送失败。'),
      };
    } on FileSystemException {
      return _result('A file could not be read.', '无法读取所选文件。');
    } catch (error, stackTrace) {
      _logger.warning('Quick send failed.', error, stackTrace);
      return _result('Transfer failed.', '发送失败。');
    } finally {
      progressTimer?.cancel();
      final id = sessionId;
      if (id != null) send.closeSession(id, clearSelection: false);
      _sending = false;
    }
  }

  List<Map<String, Object>> _history() {
    final received = ref
        .read(receiveHistoryProvider)
        .where((entry) => !entry.isMessage)
        .map(
          (entry) => MacTransferHistoryEntry(
            id: entry.id,
            name: entry.fileName,
            kind: entry.fileType.name,
            completedAt: entry.timestamp,
            sent: false,
            path: entry.path,
          ),
        );
    final now = DateTime.now();
    final chinese = LocaleSettings.currentLocale.languageCode == 'zh';
    return [
      for (final entry in mergeMacTransferHistory([
        received,
        _persistence.getMacSentHistory(),
      ]))
        {
          ...entry.toJson(),
          'timeLabel': macHistoryTime(entry.completedAt, now, chinese: chinese),
        },
    ];
  }
}
