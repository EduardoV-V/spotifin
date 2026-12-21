import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Log de erros persistente (arquivo rotativo), para diagnosticar falhas que
/// não aparecem no logcat de builds de release. Nunca registre tokens/senhas.
class AppLog {
  AppLog._();

  static const _maxBytes = 512 * 1024;
  static File? _file;
  static final _pending = <String>[];
  static Future<void>? _writing;

  static Future<void> init() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final f = File('${dir.path}${Platform.pathSeparator}spotifin.log');
      if (await f.exists() && await f.length() > _maxBytes) {
        final old = File('${f.path}.1');
        if (await old.exists()) await old.delete();
        await f.rename(old.path);
      }
      _file = File('${dir.path}${Platform.pathSeparator}spotifin.log');
      _flush();
    } catch (e) {
      debugPrint('AppLog indisponível: $e');
    }
  }

  static String _scrub(String s) => s
      .replaceAll(RegExp(r'Token="[^"]*"'), 'Token="***"')
      .replaceAll(RegExp(r'api_key=[^&\s]+'), 'api_key=***')
      .replaceAll(RegExp(r'Bearer\s+\S+'), 'Bearer ***');

  static void info(String msg) => _add('INFO', msg);

  static void error(Object error, [StackTrace? st, String? context]) {
    final b = StringBuffer();
    if (context != null) b.write('[$context] ');
    b.write(error);
    if (st != null) {
      final lines = st.toString().split('\n').take(25).join('\n');
      b.write('\n$lines');
    }
    _add('ERROR', b.toString());
  }

  static String? _lastMsg;
  static DateTime _lastAt = DateTime(0);

  static void _add(String level, String msg) {
    // Erros idênticos em rajada (ex.: um aviso por item de lista) entram uma
    // vez só por minuto, para não empurrar os erros úteis para fora do log.
    final now = DateTime.now();
    if (msg == _lastMsg && now.difference(_lastAt).inSeconds < 60) return;
    _lastMsg = msg;
    _lastAt = now;
    final line = '${now.toIso8601String()} $level ${_scrub(msg)}';
    debugPrint(line);
    _pending.add(line);
    _flush();
  }

  static void _flush() {
    final f = _file;
    if (f == null || _pending.isEmpty || _writing != null) return;
    final chunk = '${_pending.join('\n')}\n';
    _pending.clear();
    _writing = f
        .writeAsString(chunk, mode: FileMode.append, flush: true)
        .catchError((_) => f)
        .whenComplete(() {
      _writing = null;
      _flush();
    });
  }

  /// Conteúdo atual (o mais recente por último).
  static Future<String> read() async {
    final f = _file;
    if (f == null) return '';
    try {
      final parts = <String>[];
      final old = File('${f.path}.1');
      if (await old.exists()) parts.add(await old.readAsString());
      if (await f.exists()) parts.add(await f.readAsString());
      return parts.join();
    } catch (_) {
      return '';
    }
  }

  static Future<void> clear() async {
    final f = _file;
    if (f == null) return;
    try {
      if (await f.exists()) await f.writeAsString('');
      final old = File('${f.path}.1');
      if (await old.exists()) await old.delete();
    } catch (_) {}
  }
}
