import 'package:flutter/services.dart';

/// The few things only Android itself can do. See MainActivity.kt.
class Device {
  static const _channel = MethodChannel('playlist_saver/device');

  Future<String> cacheDir() async => (await _channel.invokeMethod<String>('cacheDir'))!;

  Future<void> askPermissions() => _channel.invokeMethod('askPermissions');

  /// Rewrites YouTube's streaming file as a normal M4A. The audio is copied as is.
  Future<void> remux(String from, String to) => _channel.invokeMethod('remux', {'from': from, 'to': to});

  Future<bool> exists(String folder, String name) async =>
      await _channel.invokeMethod<bool>('exists', {'folder': folder, 'name': name}) ?? false;

  /// Copies a finished file into the phone's shared Music folder.
  Future<void> save(String from, String folder, String name) =>
      _channel.invokeMethod('save', {'from': from, 'folder': folder, 'name': name});

  /// Shows a notification and keeps downloading while the screen is off.
  Future<void> keepAlive(String text) => _channel.invokeMethod('keepAlive', {'text': text});

  Future<void> release() => _channel.invokeMethod('release');
}
