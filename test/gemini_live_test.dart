import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/protocol.dart';
import 'package:mymausbot/voice/gemini_live.dart';

const session = <String, dynamic>{
  'session_id': 'gemini_test',
  'model': 'models/gemini-test',
  'token': 'auth_tokens/test-token',
  'ws_url':
      'wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContentConstrained',
};

class FakeAudio implements GeminiAudio {
  void Function(Uint8List)? mic;
  final played = <Uint8List>[];
  int flushes = 0;
  bool closed = false;
  @override
  Future<void> start(
    void Function(Uint8List) pcm,
    void Function() failed, {
    required bool speaker,
  }) async {
    mic = pcm;
  }

  @override
  Future<void> play(Uint8List pcm) async {
    played.add(pcm);
  }

  @override
  Future<void> flush() async {
    flushes++;
  }

  @override
  Future<void> close() async {
    closed = true;
  }

  @override
  Future<void> output(bool speaker) async {}
}

class FakeSocket extends Stream<dynamic> implements WebSocket {
  final incoming = StreamController<dynamic>();
  final sent = <Json>[];
  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => incoming.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  void add(dynamic data) {
    final message = object(jsonDecode(data as String))!;
    sent.add(message);
    if (message.containsKey('setup')) receive({'setupComplete': {}});
  }

  void receive(Json message) => incoming.add(jsonEncode(message));
  @override
  Future<void> close([int? code, String? reason]) async {
    unawaited(incoming.close());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> until(bool Function() ready) async {
  for (var i = 0; i < 300 && !ready(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(ready(), isTrue);
}

void main() {
  test('only the canonical TLS Gemini endpoint receives the ephemeral token', () {
    expect(
      geminiSocketUri(session).queryParameters['access_token'],
      'auth_tokens/test-token',
    );
    for (final url in [
      'ws://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContentConstrained',
      'wss://attacker.example/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContentConstrained',
      'wss://generativelanguage.googleapis.com:444/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContentConstrained',
    ]) {
      expect(
        () => geminiSocketUri({...session, 'ws_url': url}),
        throwsFormatException,
      );
    }
  });

  test(
    'duplex PCM, mute, interruption, transcript before delegate, and cleanup',
    () async {
      final audio = FakeAudio();
      final socket = FakeSocket();
      final events = <Json>[];
      final offsets = <int>[];
      final wait = Completer<Json>();
      final heard = <String>[];
      final said = <String>[];
      var ready = false;
      var ended = false;
      final live = GeminiLive(
        transport: {'session': session, 'relayToken': 'relay-test'},
        request: (body) async {
          if (body['wait'] == true) return wait.future;
          offsets.add(body['from'] as int);
          final batch = objects(body['events']);
          events.addAll(batch);
          final delegation = batch
              .where((e) => e['type'] == 'delegate')
              .firstOrNull;
          return {
            'closed': false,
            'commands': [
              if (delegation != null)
                {
                  'type': 'say',
                  'delegationId': delegation['id'],
                  'content': 'Done',
                },
            ],
          };
        },
        audio: audio,
        connect: (_) async => socket,
        onReady: () => ready = true,
        onHeard: heard.add,
        onCaption: said.add,
        onEnded: () => ended = true,
      );
      addTearDown(() async {
        await live.close();
        if (!wait.isCompleted) wait.complete({'closed': true});
      });
      await live.start(speaker: true, muted: false);
      expect(ready, isTrue);
      expect(socket.sent.first['setup'], {
        'model': 'models/gemini-test',
        'sessionResumption': {},
      });
      audio.mic!(Uint8List.fromList([1, 2]));
      expect(
        object(object(socket.sent.last['realtimeInput'])?['audio'])?['data'],
        'AQI=',
      );
      live.setMuted(true);
      final before = socket.sent.length;
      audio.mic!(Uint8List.fromList([3, 4]));
      expect(socket.sent.length, before);
      live.setMuted(false);
      socket.receive({
        'serverContent': {
          'inputTranscription': {'text': 'check build'},
          'modelTurn': {
            'parts': [
              {
                'inlineData': {
                  'mimeType': 'audio/pcm;rate=24000',
                  'data': 'AQI=',
                },
              },
            ],
          },
          'outputTranscription': {'text': 'Working'},
        },
      });
      await until(() => audio.played.isNotEmpty && said.isNotEmpty);
      expect(heard.last, 'check build');
      expect(said.last, 'Working');
      socket.receive({
        'serverContent': {'interrupted': true},
      });
      await until(() => audio.flushes == 1);
      socket.receive({
        'serverContent': {
          'inputTranscription': {'text': 'run tests'},
        },
      });
      socket.receive({
        'toolCall': {
          'functionCalls': [
            {
              'id': 'tool-1',
              'name': 'delegate',
              'args': {'request': 'untrusted argument'},
            },
          ],
        },
      });
      await until(() => socket.sent.any((e) => e.containsKey('toolResponse')));
      final i = events.indexWhere((e) => e['type'] == 'delegate');
      expect(i, greaterThan(0));
      expect(events[i - 1]['text'], 'run tests');
      expect(events[i]['id'], 'tool-1');
      expect(events[i].containsKey('args'), isFalse);
      expect(offsets.first, 0);
      await live.close();
      expect(audio.closed, isTrue);
      expect(ended, isFalse);
    },
  );
}
