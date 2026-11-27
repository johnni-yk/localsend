import 'dart:async';

import 'package:flutter/services.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/util/native/taskbar_helper.dart';
import 'package:localsend_app/util/native/tray_helper.dart';

const _methodChannel = MethodChannel('main-delegate-channel');

Future<bool> restoreWindowFrame() async {
  return await _methodChannel.invokeMethod<bool>('restoreWindowFrame') ?? false;
}

Future<void> configureWindowFrameAutosave({required bool enabled}) async {
  await _methodChannel.invokeMethod('configureWindowFrameAutosave', {
    'enabled': enabled,
  });
}

Future<void> setupStatusBar({required bool visible}) async {
  final chinese = LocaleSettings.currentLocale.languageCode == 'zh';
  await _methodChannel.invokeMethod('setupStatusBar', {
    'open': t.tray.open,
    'quit': t.tray.close,
    'quickSend': chinese ? '快捷发送' : 'Quick Send',
    'shortcutUnavailable': chinese ? '不可用' : 'Unavailable',
    'visible': visible,
  });
}

Future<void> setMacStatusBarVisible(bool visible) => _methodChannel.invokeMethod<void>('setStatusBarVisible', visible);

Future<void> showMacQuickSend() => _methodChannel.invokeMethod<void>('showQuickSend');

typedef MacQuickSendShortcut = ({String label, bool registered});

Future<MacQuickSendShortcut?> getMacQuickSendShortcut() => _readShortcut('getQuickSendShortcut');

Future<MacQuickSendShortcut?> editMacQuickSendShortcut() => _readShortcut('editQuickSendShortcut');

Future<MacQuickSendShortcut?> _readShortcut(String method) async {
  final value = await _methodChannel.invokeMapMethod<String, Object>(method);
  final label = value?['label'];
  return label is String ? (label: label, registered: value?['registered'] == true) : null;
}

Future<String?> createMacHistoryBookmark(String path) => _methodChannel.invokeMethod<String>('createQuickSendHistoryBookmark', path);

Future<bool> hasPendingMacHistoryWidgetRoute() async => await _methodChannel.invokeMethod<bool>('hasPendingHistoryWidgetRoute') ?? false;

Future<void> updateMacQuickSendTarget(Map<String, Object?> target) => _methodChannel.invokeMethod<void>('updateQuickSendTarget', target);

Future<void> updateMacQuickSendProgress(Map<String, Object?> progress) => _methodChannel.invokeMethod<void>('updateQuickSendProgress', progress);

Future<void> setMacQuickSendPinVisible(bool visible) => _methodChannel.invokeMethod<void>('setQuickSendPinVisible', visible);

Future<void> removeExistingDestinationAccess() async {
  await _methodChannel.invokeMethod('removeExistingDestinationAccess');
}

Future<void> persistDestinationFolderAccess(String path) async {
  await _methodChannel.invokeMethod('persistDestinationFolderAccess', path);
}

Future<void> updateDockProgress(double progress) async {
  await _methodChannel.invokeMethod('updateDockProgress', progress);
}

Future<void> setLaunchAtLogin(bool value) async {
  await _methodChannel.invokeMethod('setLaunchAtLogin', value);
}

Future<bool> getLaunchAtLogin() async {
  return await _methodChannel.invokeMethod('getLaunchAtLogin');
}

Future<void> setLaunchAtLoginMinimized(bool value) async {
  await _methodChannel.invokeMethod('setLaunchAtLoginMinimized', value);
}

Future<bool> getLaunchAtLoginMinimized() async {
  return await _methodChannel.invokeMethod('getLaunchAtLoginMinimized');
}

Future<bool> isLaunchedAsLoginItem() async {
  return await _methodChannel.invokeMethod('isLaunchedAsLoginItem');
}

Future<void> setDockIcon(TaskbarIcon icon) async {
  await _methodChannel.invokeMethod('setDockIcon', icon.index);
}

Future<bool> isReduceMotionEnabledMacOs() async {
  return await _methodChannel.invokeMethod('isReduceMotionEnabled') ?? false;
}

Future<void> openFirewallSettings() async {
  await _methodChannel.invokeMethod('openFirewallSettings');
}

// This happens:
/// - on macOS when text is dropped onto the app Dock icon
/// - on macOS when text is dropped onto the app menu bar icon
/// - on macOS when text\web link are shared to the app using the share extension (i.e. the system share menu)
final _pendingFilesStreamController = StreamController<List<String>>.broadcast();
Stream<List<String>> get pendingFilesStream => _pendingFilesStreamController.stream;

/// This happens:
/// - on macOS when text is dropped onto the app Dock icon
/// - on macOS when text is dropped onto the app menu bar icon
/// - on macOS when text\web link are shared to the app using the share extension (i.e. the system share menu)
final _pendingStringsStreamController = StreamController<List<String>>.broadcast();
Stream<List<String>> get pendingStringsStream => _pendingStringsStreamController.stream;

/// Sets up the method call handler.
/// Any call from swift native code is dropped until this method is called.
Future<void> setupMethodCallHandler(
  Future<Object?> Function(MethodCall) handleDesktopCall,
) async {
  _methodChannel.setMethodCallHandler((call) async {
    switch (call.method) {
      case 'onPendingFiles':
        _pendingFilesStreamController.add((call.arguments as List).cast<String>());
        break;
      case 'onPendingStrings':
        _pendingStringsStreamController.add((call.arguments as List).cast<String>());
        break;
      case 'showLocalSendFromMenuBar':
        await showFromTray();
        break;
      default:
        return handleDesktopCall(call);
    }
    return null;
  });

  await _methodChannel.invokeMethod('methodChannelInitialized');
}
