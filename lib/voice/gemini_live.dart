// Gemini transport and relay protocol adapted from OpenMausBot e1cc6a2
// src/lib/live-call-gemini.ts and live-call-fish.ts (Apache-2.0).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../protocol.dart';

typedef RelayRequest = Future<Json> Function(Json body);

/// Never forward a server-issued Gemini token to an arbitrary host.
Uri geminiSocketUri(Json session) {
  final uri = Uri.tryParse(field(session, 'ws_url') ?? '');
  final token = field(session, 'token') ?? '';
  if (uri == null ||
      uri.scheme != 'wss' ||
      uri.host != 'generativelanguage.googleapis.com' ||
      (uri.hasPort && uri.port != 443) ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.path !=
          '/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContentConstrained' ||
      !RegExp(r'^auth_tokens/[\w.-]{1,512}$').hasMatch(token)) {
    throw const FormatException('Invalid Gemini session endpoint');
  }
  return uri.replace(queryParameters: {'access_token': token});
}

abstract class GeminiAudio {
  Future<void> start(
    void Function(Uint8List) pcm,
    void Function() failed, {
    required bool speaker,
  });
  Future<void> play(Uint8List pcm);
  Future<void> flush();
  Future<void> output(bool speaker);
  Future<void> close();
}

class AndroidGeminiAudio implements GeminiAudio {
  static const _channel = MethodChannel('mymaus/geminiAudio');
  static int _nextId = 0;
  static int? _active;
  final int _id = ++_nextId;

  static Future<bool> permission() async =>
      await _channel.invokeMethod<bool>('permission') ?? false;

  @override
  Future<void> start(
    void Function(Uint8List) pcm,
    void Function() failed, {
    required bool speaker,
  }) async {
    _active = _id;
    _channel.setMethodCallHandler((call) async {
      final data = call.arguments;
      if (data is! Map || data['id'] != _id || _active != _id) return;
      if (call.method == 'pcm' && data['pcm'] is Uint8List) {
        pcm(data['pcm'] as Uint8List);
      } else if (call.method == 'error') {
        failed();
      }
    });
    try {
      await _channel.invokeMethod<void>('start', {
        'id': _id,
        'speaker': speaker,
      });
    } catch (_) {
      await close();
      rethrow;
    }
  }

  Future<void> _invoke(String method, [Json extra = const {}]) async {
    if (_active != _id) return;
    await _channel.invokeMethod<void>(method, {'id': _id, ...extra});
  }

  @override
  Future<void> play(Uint8List pcm) => _invoke('play', {'pcm': pcm});
  @override
  Future<void> flush() => _invoke('flush');
  @override
  Future<void> output(bool speaker) => _invoke('output', {'speaker': speaker});
  @override
  Future<void> close() async {
    if (_active != _id) return;
    _active = null;
    _channel.setMethodCallHandler(null);
    await _channel.invokeMethod<void>('stop', {'id': _id});
  }
}

/// Ordered, idempotent event delivery and command polling for the harness.
class GeminiRelay {
  GeminiRelay(
    this.sessionId,
    this.token,
    this.request,
    this.command,
    this.failed,
  );
  final String sessionId;
  final String token;
  final RelayRequest request;
  final void Function(Json) command;
  final void Function() failed;
  final List<Json> _events = [];
  bool _closed = false;
  bool _sending = false;
  int _delivered = 0;

  Future<Json> _post(Json body) =>
      request({'sessionId': sessionId, 'token': token, ...body});

  void add(Json event) {
    if (_closed) return;
    if (_events.length >= 1000) {
      close();
      failed();
      return;
    }
    _events.add(event);
    if (!_sending) {
      _sending = true;
      unawaited(_send());
    }
  }

  void _apply(Json answer) {
    if (_closed) return;
    for (final item in objects(answer['commands'])) {
      if (_closed) return;
      command(item);
    }
    if (answer['closed'] == true && !_closed) {
      close();
      failed();
    }
  }

  Future<void> _send() async {
    var failures = 0;
    try {
      while (!_closed && _events.isNotEmpty) {
        final batch = _events.take(20).toList();
        try {
          final answer = await _post({'events': batch, 'from': _delivered});
          if (_closed) return;
          _delivered += batch.length;
          _events.removeRange(0, batch.length);
          failures = 0;
          _apply(answer);
        } catch (_) {
          if (++failures >= 5) {
            close();
            failed();
            return;
          }
          await Future<void>.delayed(const Duration(seconds: 1));
        }
      }
    } finally {
      _sending = false;
    }
  }

  Future<void> poll() async {
    var failures = 0;
    while (!_closed) {
      try {
        _apply(await _post({'wait': true}));
        failures = 0;
      } catch (_) {
        if (++failures >= 5) {
          close();
          failed();
          return;
        }
        await Future<void>.delayed(Duration(seconds: failures));
      }
    }
  }

  void close() {
    _closed = true;
    _events.clear();
  }
}

typedef GeminiConnect = Future<WebSocket> Function(Uri uri);

class GeminiLive {
  GeminiLive({
    required this.transport,
    required RelayRequest request,
    required this.onReady,
    required this.onHeard,
    required this.onCaption,
    required this.onEnded,
    GeminiAudio? audio,
    GeminiConnect? connect,
  }) : audio = audio ?? AndroidGeminiAudio(),
       _connect = connect ?? ((uri) => WebSocket.connect(uri.toString())) {
    final session = object(transport['session']);
    final id = field(session, 'session_id');
    final token = field(transport, 'relayToken');
    final model = field(session, 'model');
    if (session == null ||
        id == null ||
        token == null ||
        model == null ||
        !RegExp(r'^models/[\w.-]{1,80}$').hasMatch(model)) {
      throw const FormatException('Invalid Gemini transport');
    }
    _session = session;
    _relay = GeminiRelay(id, token, request, _command, _fail);
  }

  final Json transport;
  final GeminiAudio audio;
  final GeminiConnect _connect;
  final void Function() onReady;
  final void Function(String) onHeard;
  final void Function(String) onCaption;
  final void Function() onEnded;
  late final Json _session;
  late final GeminiRelay _relay;
  final _clock = Stopwatch()..start();
  WebSocket? _socket;
  StreamSubscription<dynamic>? _subscription;
  Completer<void>? _setup;
  bool _closed = false;
  bool _ready = false;
  bool _muted = false;
  bool _linked = false;
  bool _speaking = false;
  int? _speechStart;
  int? _heardStart;
  String _heard = '';
  String _said = '';
  String? _handle;
  int _reconnects = 0;
  final _pending = <Json>[];
  final _held = <Json>[];
  final _cancelled = <String>{};
  final _waiting = <String, ({String name, Timer timer})>{};
  Timer? _quiet;
  Timer? _limit;
  bool _heardFinal = false;
  bool _flushing = false;
  bool _starting = true;
  int get _now => _clock.elapsedMilliseconds;

  Future<void> start({required bool speaker, required bool muted}) async {
    _muted = muted;
    try {
      await _open();
      if (_closed) return;
      await audio.start(_pcm, _fail, speaker: speaker);
      if (_closed) {
        await audio.close();
        return;
      }
      _ready = true;
      _starting = false;
      _relay.add({'type': 'connected'});
      unawaited(_relay.poll());
      onReady();
    } catch (_) {
      await close();
      // Do not surface a WebSocket exception that may contain the token URL.
      throw StateError('Could not connect to Gemini Live.');
    }
  }

  Future<void> _open() async {
    final connection = _connect(geminiSocketUri(_session));
    final socket = await connection.timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        // A late handshake must not leave an orphaned provider socket.
        unawaited(
          connection.then<void>((late) async {
            await late.close();
          }, onError: (Object _) {}),
        );
        throw TimeoutException('Gemini handshake timed out');
      },
    );
    if (_closed) {
      await socket.close();
      return;
    }
    _socket = socket;
    final setup = Completer<void>();
    _setup = setup;
    _subscription = socket.listen(
      (dynamic raw) {
        if (_closed || !identical(socket, _socket)) return;
        try {
          final message = object(
            jsonDecode(raw is String ? raw : utf8.decode(raw as List<int>)),
          );
          if (message == null) return;
          if (message.containsKey('setupComplete') && !setup.isCompleted) {
            _linked = true;
            setup.complete();
            _flush();
          }
          _message(message);
        } catch (_) {
          _fail();
        }
      },
      onError: (Object _) => _lost(socket),
      onDone: () => _lost(socket),
    );
    socket.add(
      jsonEncode({
        'setup': {
          'model': _session['model'],
          'sessionResumption': {if (_handle != null) 'handle': _handle},
        },
      }),
    );
    await setup.future.timeout(const Duration(seconds: 15));
  }

  void _lost(WebSocket socket) {
    if (_closed || !identical(socket, _socket)) return;
    _socket = null;
    _linked = false;
    final setup = _setup;
    if (setup != null && !setup.isCompleted) {
      setup.completeError(StateError('Gemini disconnected'));
      return;
    }
    if (_starting || _handle == null || ++_reconnects > 12) {
      _fail();
      return;
    }
    // In-flight tool IDs may no longer exist in a resumed session.
    for (final item in _waiting.values) {
      item.timer.cancel();
    }
    _waiting.clear();
    _held.clear();
    _pending.removeWhere((m) => m.containsKey('toolResponse'));
    _clearHeld();
    _endSpeech();
    unawaited(_audioAction(audio.flush()));
    unawaited(_open().catchError((Object _) => _fail()));
  }

  void _send(Json message) {
    final socket = _socket;
    if (!_closed && _linked && socket != null) {
      try {
        socket.add(jsonEncode(message));
      } catch (_) {
        _fail();
      }
    }
  }

  void _pcm(Uint8List bytes) {
    if (_ready && !_muted && _linked && bytes.isNotEmpty) {
      _send({
        'realtimeInput': {
          'audio': {
            'mimeType': 'audio/pcm;rate=16000',
            'data': base64Encode(bytes),
          },
        },
      });
    }
  }

  Future<void> _audioAction(Future<void> action) async {
    try {
      await action;
    } catch (_) {
      _fail();
    }
  }

  void setMuted(bool muted) {
    if (muted && !_muted) {
      _send({
        'realtimeInput': {'audioStreamEnd': true},
      });
    }
    _muted = muted;
  }

  Future<void> setOutput(bool speaker) => audio.output(speaker);

  void _message(Json message) {
    final content = object(message['serverContent']);
    if (content != null) {
      final heard = field(object(content['inputTranscription']), 'text');
      if (heard != null && heard.isNotEmpty) {
        _heardStart ??= _now;
        _heard += heard;
        onHeard(_heard);
        if (_held.isNotEmpty) _quietRelease();
      }
      if (content['interrupted'] == true) {
        _said = '';
        _heardFinal = false;
        unawaited(_audioAction(audio.flush()));
        _endSpeech();
      }
      for (final part in objects(object(content['modelTurn'])?['parts'])) {
        final inline = object(part['inlineData']);
        final data = field(inline, 'data');
        final mime = field(inline, 'mimeType') ?? '';
        if (data == null ||
            !mime.startsWith('audio/pcm') ||
            content['interrupted'] == true) {
          continue;
        }
        if (_held.isEmpty) _finishHeard();
        _speaking = true;
        _speechStart ??= _now;
        unawaited(_audioAction(audio.play(base64Decode(data))));
      }
      final said = field(object(content['outputTranscription']), 'text');
      if (said != null && said.isNotEmpty) {
        if (_held.isEmpty) _finishHeard();
        _said += said;
        onCaption(_said);
      }
      if (content['turnComplete'] == true) {
        if (_held.isEmpty) _finishHeard();
        _said = '';
        _heardFinal = false;
        _endSpeech();
      }
    }
    final cancellations = object(message['toolCallCancellation'])?['ids'];
    if (cancellations is List) {
      for (final id in cancellations.whereType<String>()) {
        _cancelled.add(id);
        _waiting.remove(id)?.timer.cancel();
      }
      _held.removeWhere((call) => _cancelled.contains(call['id']));
      if (_held.isEmpty) _clearHeld();
    }
    final calls = objects(object(message['toolCall'])?['functionCalls']);
    if (calls.isNotEmpty) {
      _held.addAll(calls);
      if (_heard.isNotEmpty || _heardFinal) _quietRelease();
      _limit ??= Timer(const Duration(seconds: 2), _releaseCalls);
    }
    final update = object(message['sessionResumptionUpdate']);
    final handle = field(update, 'newHandle');
    if (update?['resumable'] == true && handle != null && handle.isNotEmpty) {
      _handle = handle;
    }
  }

  void _finishHeard() {
    final text = _heard.trim();
    if (text.isEmpty) return;
    _relay.add({
      'type': 'heard',
      'text': text.length > 2000 ? text.substring(0, 2000) : text,
      'startMs': _heardStart ?? _now,
      'endMs': _now,
    });
    _heard = '';
    _heardStart = null;
    _heardFinal = true;
  }

  void _endSpeech() {
    final start = _speechStart;
    if (start != null) {
      _relay.add({'type': 'spoke', 'startMs': start, 'endMs': _now});
    }
    _speechStart = null;
    _speaking = false;
    _flush();
  }

  void _quietRelease() {
    _quiet?.cancel();
    _quiet = Timer(const Duration(milliseconds: 400), _releaseCalls);
  }

  void _clearHeld() {
    _quiet?.cancel();
    _quiet = null;
    _limit?.cancel();
    _limit = null;
  }

  void _releaseCalls() {
    _clearHeld();
    if (_closed) return;
    final calls = List<Json>.of(_held);
    _held.clear();
    _finishHeard();
    _heardFinal = false;
    for (final call in calls) {
      final id = field(call, 'id') ?? '';
      final name = field(call, 'name') ?? '';
      if (id.isEmpty || _cancelled.contains(id)) continue;
      if (name != 'delegate' || !RegExp(r'^[\w.:-]{1,120}$').hasMatch(id)) {
        _answer(id, name, 'Unsupported tool.');
        continue;
      }
      if (_waiting.containsKey(id)) continue;
      _waiting[id] = (
        name: name,
        timer: Timer(const Duration(seconds: 8), () {
          if (_waiting.remove(id) != null) {
            _answer(
              id,
              name,
              'I am working on it; the result will follow as an update.',
            );
          }
        }),
      );
      _relay.add({'type': 'delegate', 'id': id, 'atMs': _now});
    }
  }

  void _answer(String id, String name, String text) {
    if (_cancelled.contains(id)) return;
    _post({
      'toolResponse': {
        'functionResponses': [
          {
            'id': id,
            'name': name,
            'response': {'result': text, 'scheduling': 'WHEN_IDLE'},
          },
        ],
      },
    });
  }

  void _command(Json command) {
    if (command['type'] == 'close') {
      _fail();
      return;
    }
    final text = field(command, 'content');
    if (text == null) return;
    final id = field(command, 'delegationId');
    if (id != null && _cancelled.contains(id)) return;
    final waiting = _waiting.remove(id);
    if (waiting != null) {
      waiting.timer.cancel();
      _answer(id!, waiting.name, text);
      return;
    }
    _post({
      'clientContent': {
        'turns': [
          {
            'role': 'user',
            'parts': [
              {'text': '[OpenMausBot] $text'},
            ],
          },
        ],
        'turnComplete': command['kind'] != 'thinking',
      },
    });
  }

  void _post(Json message) {
    if (_closed) return;
    if (_pending.length >= 100) {
      _fail();
      return;
    }
    _pending.add(message);
    _flush();
  }

  void _flush() {
    if (_flushing) return;
    _flushing = true;
    try {
      while (!_closed &&
          _linked &&
          _pending.isNotEmpty &&
          !(_speaking && _pending.first.containsKey('clientContent'))) {
        _send(_pending.removeAt(0));
      }
    } finally {
      _flushing = false;
    }
  }

  void _fail() {
    if (_closed) return;
    unawaited(close());
    onEnded();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _ready = false;
    _linked = false;
    _clearHeld();
    _relay.close();
    for (final item in _waiting.values) {
      item.timer.cancel();
    }
    _waiting.clear();
    _pending.clear();
    final setup = _setup;
    if (setup != null && !setup.isCompleted) {
      setup.completeError(StateError('Gemini call closed'));
    }
    final socket = _socket;
    _socket = null;
    try {
      await audio.close();
    } catch (_) {}
    try {
      await _subscription?.cancel();
    } catch (_) {}
    try {
      await socket?.close().timeout(const Duration(seconds: 2));
    } catch (_) {}
  }
}
