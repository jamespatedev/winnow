import 'dart:io';

import 'package:flutter/services.dart';

/// Winnow's native calls: Android (registered as a plugin, so they also work in the background upload task), macOS and
/// iOS.
class WinnowNative {
  static const _channel = MethodChannel('winnow_native');

  /// Android's "media management" special access: trash without a confirm dialog each time.
  static Future<bool> canManageMedia() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('canManageMedia') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> openManageMedia() async {
    if (Platform.isAndroid) await _channel.invokeMethod<void>('openManageMedia');
  }

  /// A Google access token for [scopes]. [interactive]: may show the account picker / consent screen (needs the app
  /// on screen); otherwise returns null when the user would have to be asked.
  static Future<String?> googleToken(List<String> scopes, {bool interactive = false}) =>
      _channel.invokeMethod<String>('googleToken', {'scopes': scopes, 'interactive': interactive});

  /// Android: shows or updates the upload notification, which keeps Winnow running while it uploads (a foreground
  /// service). False if Android won't start it (only from the app on screen). [onCancel]: its Cancel button.
  static Future<bool> uploadShow(String title, String text, int done, int total, void Function() onCancel) async {
    if (!Platform.isAndroid) return false;
    _onUploadCancel = onCancel;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'uploadCancelled') _onUploadCancel?.call();
    });
    try {
      return await _channel.invokeMethod<bool>(
              'uploadShow', {'title': title, 'text': text, 'done': done, 'total': total}) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static void Function()? _onUploadCancel;

  static Future<void> uploadHide() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('uploadHide');
    } catch (_) {}
  }

  /// Android 13+: asks to show notifications (the upload progress), if not allowed yet.
  static Future<void> askNotifications() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('askNotifications');
    } catch (_) {}
  }

  /// Opens another app by package name. False when it isn't installed.
  static Future<bool> openApp(String package) async =>
      Platform.isAndroid && (await _channel.invokeMethod<bool>('openApp', {'package': package}) ?? false);

  /// Opens a web page in the browser.
  static Future<void> openUrl(String url) async {
    if (Platform.isAndroid || Platform.isMacOS || Platform.isIOS) return _channel.invokeMethod<void>('openUrl', {'url': url});
    if (Platform.isLinux) await Process.run('xdg-open', [url]);
    if (Platform.isWindows) await Process.run('explorer', [url]);
  }

  /// macOS: for each file, its displayed width and height, when it was taken (epoch ms; from EXIF or the video's
  /// creation date, absent when unknown) and a video's length in seconds. Null entries for files it can't read.
  static Future<List<Map<String, Object?>?>> probe(List<String> paths) async {
    final out = await _channel.invokeListMethod<Object?>('probe', {'paths': paths}) ?? [];
    return [for (final o in out) o == null ? null : (o as Map).cast<String, Object?>()];
  }

  /// macOS: an upright JPEG thumbnail at most [size] px on its long side (photos incl. HEIC and RAW, and videos).
  static Future<Uint8List?> thumb(String path, int size) =>
      _channel.invokeMethod<Uint8List>('thumb', {'path': path, 'size': size});

  /// macOS: moves files to the Trash. Returns the paths moved.
  static Future<List<String>> trash(List<String> paths) async =>
      await _channel.invokeListMethod<String>('trash', {'paths': paths}) ?? [];

  /// iOS and macOS: the Photos album [known] when it still exists (renamed to [title] if needed), else the album
  /// already called [title], else a new one. Returns its id.
  static Future<String> albumEnsure(String title, String? known) async =>
      (await _channel.invokeMethod<String>('albumEnsure', {'title': title, 'known': known}))!;

  /// The albums already in the library (Photos albums; on Android, folders in Pictures/): id, title, and when the
  /// first and last photo in each was taken (epoch ms, absent when unknown).
  static Future<List<Map<String, Object?>>> albumList() async => [
        for (final a in await _channel.invokeListMethod<Object?>('albumList') ?? const [])
          (a as Map).cast<String, Object?>(),
      ];

  /// iOS and macOS: adds library photos (by id) to a Photos album.
  static Future<void> albumAdd(String album, List<String> assets) =>
      _channel.invokeMethod<void>('albumAdd', {'album': album, 'assets': assets});

  /// iOS and macOS: removes library photos from a Photos album (they stay in the library).
  static Future<void> albumRemove(String album, List<String> assets) =>
      _channel.invokeMethod<void>('albumRemove', {'album': album, 'assets': assets});

  /// iOS and macOS: whether a photo is still in the library.
  static Future<bool> assetExists(String id) async =>
      await _channel.invokeMethod<bool>('assetExists', {'id': id}) ?? false;

  /// Android: turns library photo [id] by [turns] quarter turns clockwise (EXIF orientation only). "ok", or
  /// "unsupported", "denied" or "missing".
  static Future<String> rotate(String id, int turns) async =>
      await _channel.invokeMethod<String>('rotate', {'id': id, 'turns': turns}) ?? 'missing';
}
