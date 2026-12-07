import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../app_language.dart';
import '../features/profile_ui.dart' show BotAvatar;
import '../protocol.dart';
import '../ui_common.dart';
import '../workspace.dart';
import 'live_settings.dart';
import 'gemini_live.dart';

/// User-facing Live call copy (`call.live.*`).
class CallCopy {
  CallCopy._();
  static String get button => tr('음성 통화', 'Voice call');
  static String get starting => tr('연결하고 있어요…', 'Connecting…');
  static String get live => tr('통화 중', 'In call');
  static String get ending => tr('통화를 끝내고 있어요…', 'Ending the call…');
  static String get ended => tr('통화가 끝났어요.', 'Call ended.');
  static String get endedIdle => tr(
    '한동안 말이 없어서 통화를 끝냈어요.',
    'The call ended because no one spoke for a while.',
  );
  static String get endedExpired =>
      tr('통화 시간이 다 돼서 끝났어요.', 'The call reached its time limit.');
  static String get endedContent => tr(
    '음성 공급자가 이 대화를 이어 갈 수 없다고 해서 끝났어요.',
    'The call ended because the voice provider couldn\'t continue this conversation.',
  );
  static String get endedDeleted =>
      tr('대화가 지워져서 통화가 끝났어요.', 'The call ended because the chat was deleted.');
  static String get endedShutdown => tr(
    '컴퓨터의 OpenMausBot이 꺼져서 통화가 끝났어요.',
    'The call ended because OpenMausBot on your computer shut down.',
  );
  static String get endedSignedOut => tr(
    '이 휴대폰의 연결이 해제돼서 통화가 끝났어요.',
    'The call ended because this phone was disconnected.',
  );
  static String get dropped => tr('통화 연결이 끊겼어요.', 'The call dropped.');
  static String get droppedNoAudio => tr(
    '음성이 연결되지 않았어요. 네트워크를 확인하고 다시 걸어 주세요.',
    'The audio didn\'t connect. Check your network and call again.',
  );
  static String get needsKey => tr(
    '컴퓨터에 음성 통화 키가 없어요. 컴퓨터의 OpenMausBot 설정 → 음성 통화에서 키를 넣어 주세요.',
    'Your computer has no voice call key. Add one on your computer in OpenMausBot settings → Voice call.',
  );
  static String get micDenied => tr(
    '마이크 권한이 없어요. 휴대폰 설정에서 MyMausApp의 마이크를 허용해 주세요.',
    'MyMausApp can\'t use the microphone. Allow it in your phone settings.',
  );
  static String get relayed => tr(
    '컴퓨터의 음성 통화 공급자(Fish Audio·Gemini·ElevenLabs)는 아직 MyMausApp에서 걸 수 없어요. OpenAI 또는 Azure로 바꾸면 걸 수 있어요.',
    'MyMausApp can\'t call with your computer\'s voice provider (Fish Audio, Gemini, ElevenLabs) yet. Switch to OpenAI or Azure to call.',
  );
  static String get noOffer =>
      tr('휴대폰에서 통화를 준비하지 못했어요.', 'Couldn\'t set up the call on this phone.');
  static String get notConnected => tr(
    '컴퓨터와 연결된 뒤에 다시 걸어 주세요.',
    'Connect to your computer, then call again.',
  );
  static String get mute => tr('음소거', 'Mute');
  static String get unmute => tr('음소거 해제', 'Unmute');
  static String get hangUp => tr('끊기', 'Hang up');
  static String get retry => tr('다시 걸기', 'Call again');
  static String get close => tr('닫기', 'Close');
  static String busy(String client) => tr(
    '${clientName(client)}에서 이미 통화 중이에요. 그 통화를 끝낸 뒤에 걸어 주세요.',
    'You\'re already in a call from ${clientName(client)}. End that call, then call again.',
  );
  static String clientName(String client) => switch (client) {
    'desktop' => tr('컴퓨터 앱', 'the computer app'),
    'web' => tr('웹 브라우저', 'a web browser'),
    'ios' => tr('iPhone', 'an iPhone'),
    'android' => tr('Android 휴대폰', 'an Android phone'),
    _ => tr('다른 기기', 'another device'),
  };
}

enum CallPhase { idle, starting, live, ending, ended, failed }

/// What an ended call says, from its `endReason`; `dropped` ones offer a retry.
({String text, bool dropped}) endNotice(String? reason) => switch (reason) {
  'idle' => (text: CallCopy.endedIdle, dropped: false),
  'expired' => (text: CallCopy.endedExpired, dropped: false),
  'content' => (text: CallCopy.endedContent, dropped: false),
  'deleted' => (text: CallCopy.endedDeleted, dropped: false),
  'shutdown' => (text: CallCopy.endedShutdown, dropped: false),
  'signed-out' => (text: CallCopy.endedSignedOut, dropped: false),
  'connection-lost' ||
  'sideband-lost' ||
  'error' => (text: CallCopy.dropped, dropped: true),
  _ => (text: CallCopy.ended, dropped: false),
};

const _captionChars = 240;
const _heardChars = 160;

/// The bot's spoken words ([caption]) and the person's ([heard]) after one
/// `oai-events` data channel event, as OpenMausBot's client keeps them.
({String caption, String heard}) applyCaption(
  ({String caption, String heard}) current,
  Json event,
) {
  final delta = event['delta'] is String ? event['delta'] as String : '';
  String tail(String text, int keep) =>
      text.length > keep ? text.substring(text.length - keep) : text;
  return switch (event['type']) {
    'session.output_transcript.delta' => (
      caption: tail(current.caption + delta, _captionChars),
      heard: '',
    ),
    'session.input_transcript.delta' => (
      caption: current.caption,
      heard: tail(current.heard + delta, _heardChars),
    ),
    _ => current,
  };
}

/// One WebRTC Live call with a bot (`POST /api/live/session`), followed
/// through the stream's `live.call` frames. The server holds the provider
/// key and answers the phone's SDP offer; nothing of the key reaches here.
class LiveCall extends ChangeNotifier {
  LiveCall(this.store, {required this.botId, required this.threadId}) {
    _frames = store.frames.listen(onFrame, onError: (Object _) {});
  }

  final Workspace store;
  final String botId;
  final String threadId;
  late final StreamSubscription<Json> _frames;

  CallPhase phase = CallPhase.idle;
  String? callId;
  String caption = '';
  String heard = '';
  String? notice;
  bool canRetry = false;
  bool muted = false;
  DateTime? liveSince;

  GeminiLive? _gemini;
  MediaStream? _microphone;
  RTCPeerConnection? _peer;
  RTCDataChannel? _channel;
  bool _serverAttached = false;
  bool _channelOpen = false;
  bool _hangingUp = false;
  int _generation = 0;
  Timer? _connectTimer;
  Timer? _closeTimer;
  Timer? _heardTimer;
  Json? _seen;
  bool _disposed = false;

  bool get running =>
      phase == CallPhase.starting ||
      phase == CallPhase.live ||
      phase == CallPhase.ending;

  Future<void> start() async {
    if (running) return;
    final api = store.api;
    if (api == null || !store.connected) {
      _set(() {
        phase = CallPhase.failed;
        notice = CallCopy.notConnected;
        canRetry = true;
      });
      return;
    }
    await _release();
    final mine = ++_generation;
    _serverAttached = false;
    _channelOpen = false;
    _hangingUp = false;
    _set(() {
      phase = CallPhase.starting;
      callId = null;
      caption = '';
      heard = '';
      notice = null;
      canRetry = false;
      liveSince = null;
    });
    try {
      // The computer selects the provider. Keep the original WebRTC path
      // for all non-Gemini providers and for unsupported platforms.
      if (Platform.isAndroid) {
        Json config = {};
        try {
          config = await api.call('GET', '/api/config');
        } on ApiError {
          // Older or restricted servers can still use WebRTC.
        }
        if (mine != _generation) return;
        if (field(object(config['live']), 'provider') == 'gemini') {
          await _startGemini(api, mine);
          return;
        }
      }
      final stream = await navigator.mediaDevices.getUserMedia({
        'audio': {
          'echoCancellation': true,
          'noiseSuppression': true,
          'autoGainControl': true,
        },
        'video': false,
      });
      if (mine != _generation) {
        await _stop(stream);
        return;
      }
      _microphone = stream;
      for (final track in stream.getAudioTracks()) {
        track.enabled = !muted;
      }
      final peer = await createPeerConnection({'sdpSemantics': 'unified-plan'});
      _peer = peer;
      peer.onConnectionState = (state) {
        if (mine != _generation) return;
        if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
          _connectTimer?.cancel();
          unawaited(_applySavedOutput(mine));
        } else if (state ==
            RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
          unawaited(_dropped(CallCopy.dropped));
        }
      };
      for (final track in stream.getAudioTracks()) {
        await peer.addTrack(track, stream);
      }
      // The event channel must exist before the offer is created.
      final channel = await peer.createDataChannel(
        'oai-events',
        RTCDataChannelInit(),
      );
      _channel = channel;
      channel.onDataChannelState = (state) {
        if (mine != _generation) return;
        if (state == RTCDataChannelState.RTCDataChannelOpen) {
          _channelOpen = true;
          _goLiveWhenReady();
        }
      };
      channel.onMessage = (message) {
        if (mine == _generation && !message.isBinary) {
          _onChannelMessage(message.text);
        }
      };
      await peer.setLocalDescription(await peer.createOffer());
      await _iceGathered(peer);
      if (mine != _generation) return;
      final sdp = (await peer.getLocalDescription())?.sdp;
      if (sdp == null || sdp.isEmpty) throw StateError(CallCopy.noOffer);
      final result = await api.call(
        'POST',
        '/api/live/session',
        body: {
          'botId': botId,
          'threadId': threadId,
          'sdp': sdp,
          'client': 'android',
        },
        timeout: const Duration(seconds: 35),
      );
      final call = object(result['call']);
      final id = field(call, 'callId');
      if (mine != _generation) {
        if (id != null) unawaited(_endOnServer(id));
        return;
      }
      _set(() => callId = id);
      final transport = object(result['transport']);
      if (transport?['type'] != 'webrtc' || field(transport, 'sdp') == null) {
        // A relayed provider (Fish Audio, Gemini, ElevenLabs) needs its
        // own SDK on the phone.
        if (id != null) unawaited(_endOnServer(id));
        await _finish((text: CallCopy.relayed, dropped: false), keep: true);
        return;
      }
      applyServerCall(call);
      // The stream frame can overtake this answer; it was ignored then.
      if (_seen != null && _seen?['callId'] == id) applyServerCall(_seen);
      if (mine != _generation) return;
      await peer.setRemoteDescription(
        RTCSessionDescription(field(transport, 'sdp'), 'answer'),
      );
      if (mine != _generation) return;
      if (peer.connectionState !=
          RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        _connectTimer = Timer(const Duration(seconds: 20), () {
          if (mine == _generation) unawaited(_dropped(CallCopy.droppedNoAudio));
        });
      }
    } catch (error) {
      if (mine != _generation) return;
      final id = callId;
      if (id != null) unawaited(_endOnServer(id));
      await _release();
      final body = error is ApiError ? error.body : null;
      final busyWith = object(body?['activeCall']);
      final denied = error.toString().toLowerCase().contains('permission');
      _set(() {
        phase = CallPhase.failed;
        if (body?['needsKey'] == true) {
          notice = CallCopy.needsKey;
          canRetry = false;
        } else if (busyWith != null) {
          notice = CallCopy.busy(field(busyWith, 'client') ?? '');
          canRetry = true;
        } else if (denied) {
          notice = CallCopy.micDenied;
          canRetry = true;
        } else {
          notice = error is ApiError
              ? (error.detail ?? error.toString())
              : error is StateError
              ? error.message
              : CallCopy.dropped;
          canRetry =
              !(error is ApiError &&
                  (error.status == 401 || error.status == 403));
        }
      });
    }
  }

  Future<void> _startGemini(MausApi api, int mine) async {
    if (!await AndroidGeminiAudio.permission()) {
      throw StateError(CallCopy.micDenied);
    }
    if (mine != _generation) return;
    final result = await api.call(
      'POST',
      '/api/live/session',
      body: {
        'botId': botId,
        'threadId': threadId,
        'client': 'android',
        'relays': ['gemini'],
      },
      timeout: const Duration(seconds: 35),
    );
    final call = object(result['call']);
    final id = field(call, 'callId');
    if (mine != _generation) {
      if (id != null) unawaited(_endOnServer(id));
      return;
    }
    _set(() => callId = id);
    final transport = object(result['transport']);
    if (id == null || transport == null || transport['type'] != 'gemini') {
      throw StateError(CallCopy.relayed);
    }
    applyServerCall(call);
    if (_seen != null && _seen?['callId'] == id) applyServerCall(_seen);
    if (mine != _generation) return;
    final gemini = GeminiLive(
      transport: transport,
      request: (body) => api.call(
        'POST',
        '/api/live/relay',
        body: body,
        timeout: const Duration(seconds: 25),
      ),
      onReady: () {
        if (mine != _generation) return;
        _channelOpen = true;
        _goLiveWhenReady();
      },
      onHeard: (text) {
        if (mine != _generation) return;
        _set(
          () => heard = text.length > _heardChars
              ? text.substring(text.length - _heardChars)
              : text,
        );
      },
      onCaption: (text) {
        if (mine != _generation) return;
        _set(() {
          caption = text.length > _captionChars
              ? text.substring(text.length - _captionChars)
              : text;
          heard = '';
        });
      },
      onEnded: () {
        if (mine == _generation) unawaited(_dropped(CallCopy.dropped));
      },
    );
    _gemini = gemini;
    final output = await CallOutput.load();
    if (mine != _generation) return;
    await gemini.start(speaker: output == CallOutput.speaker, muted: muted);
    if (mine != _generation) return;
    if (phase == CallPhase.starting) {
      _connectTimer = Timer(const Duration(seconds: 20), () {
        if (mine == _generation && phase == CallPhase.starting) {
          unawaited(_dropped(CallCopy.droppedNoAudio));
        }
      });
    }
  }

  Future<void> _applySavedOutput(int generation) async {
    try {
      final output = await CallOutput.load();
      if (generation == _generation) await setOutput(output);
    } catch (_) {
      // The native audio session keeps its automatic route.
    }
  }

  Future<void> setOutput(CallOutput output) async {
    if (_gemini != null && !_disposed) {
      await _gemini!.setOutput(output == CallOutput.speaker);
      return;
    }
    if (_disposed ||
        _peer?.connectionState !=
            RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
      return;
    }
    switch (output) {
      case CallOutput.speaker:
        await Helper.setSpeakerphoneOnButPreferBluetooth();
      case CallOutput.earpiece:
        await Helper.setSpeakerphoneOn(false);
    }
  }

  Future<void> hangUp() async {
    if (!running) return;
    final id = callId;
    _hangingUp = true;
    _set(() => phase = CallPhase.ending);
    if (id == null) {
      await _finish((text: CallCopy.ended, dropped: false));
      return;
    }
    await _stopCapturing();
    await _endOnServer(id);
    // The `live.call` frame finishes it; if the stream is down, do it here.
    _closeTimer ??= Timer(const Duration(seconds: 4), () {
      unawaited(_finish((text: CallCopy.ended, dropped: false)));
    });
  }

  void setMuted(bool value) {
    _set(() => muted = value);
    _gemini?.setMuted(value);
    for (final track in _microphone?.getAudioTracks() ?? <MediaStreamTrack>[]) {
      track.enabled = !value;
    }
  }

  @visibleForTesting
  void onFrame(Json frame) {
    if (frame['kind'] != 'live.call' || !frame.containsKey('call')) return;
    final call = object(frame['call']);
    _seen = call;
    applyServerCall(call);
  }

  @visibleForTesting
  void applyServerCall(Json? call) {
    if (callId == null) return;
    if (call == null) {
      if (phase == CallPhase.starting || phase == CallPhase.live) {
        unawaited(_finish((text: CallCopy.ended, dropped: false)));
      } else if (phase == CallPhase.ending) {
        unawaited(_finish((text: CallCopy.ended, dropped: false)));
      }
      return;
    }
    if (call['callId'] != callId) return;
    switch (call['status']) {
      case 'ended':
        final reason = field(call, 'endReason');
        final notice = endNotice(reason);
        final detail = field(call, 'error');
        unawaited(
          _finish((
            text: (reason == 'hung-up' && _hangingUp) || detail == null
                ? notice.text
                : detail,
            dropped: notice.dropped,
          )),
        );
      case 'ending':
        _serverAttached = true;
        unawaited(_stopCapturing());
        _connectTimer?.cancel();
        if (phase != CallPhase.ending) _set(() => phase = CallPhase.ending);
      default:
        if (call['status'] != 'connecting') _serverAttached = true;
        _goLiveWhenReady();
    }
  }

  @visibleForTesting
  void markChannelOpen() {
    _channelOpen = true;
    _goLiveWhenReady();
  }

  @visibleForTesting
  void startedForTest(String id) {
    phase = CallPhase.starting;
    callId = id;
  }

  void _goLiveWhenReady() {
    if (phase != CallPhase.starting || !_serverAttached || !_channelOpen) {
      return;
    }
    _connectTimer?.cancel();
    _set(() {
      phase = CallPhase.live;
      liveSince = DateTime.now();
    });
  }

  void _onChannelMessage(String? raw) {
    if (raw == null) return;
    Json? event;
    try {
      event = object(jsonDecode(raw));
    } on FormatException {
      return;
    }
    if (event == null) return;
    if (event['type'] == 'session.closed') {
      unawaited(_stopCapturing());
      _connectTimer?.cancel();
      _closeTimer ??= Timer(const Duration(seconds: 3), () {
        unawaited(_finish((text: CallCopy.ended, dropped: false)));
      });
      return;
    }
    final next = applyCaption((caption: caption, heard: heard), event);
    if (next.caption == caption && next.heard == heard) return;
    _set(() {
      caption = next.caption;
      heard = next.heard;
    });
    if (event['type'] == 'session.input_transcript.delta') {
      _heardTimer?.cancel();
      _heardTimer = Timer(const Duration(seconds: 4), () {
        _set(() => heard = '');
      });
    }
  }

  Future<void> _iceGathered(RTCPeerConnection peer) async {
    if (peer.iceGatheringState ==
        RTCIceGatheringState.RTCIceGatheringStateComplete) {
      return;
    }
    final done = Completer<void>();
    peer.onIceGatheringState = (state) {
      if (state == RTCIceGatheringState.RTCIceGatheringStateComplete &&
          !done.isCompleted) {
        done.complete();
      }
    };
    await done.future.timeout(const Duration(seconds: 3), onTimeout: () {});
  }

  Future<void> _dropped(String text) async {
    final id = callId;
    await _finish((text: text, dropped: true));
    if (id != null) await _endOnServer(id);
  }

  Future<void> _endOnServer(String id) async {
    try {
      await store.api?.call(
        'POST',
        '/api/live/call/end',
        body: {'callId': id},
        timeout: const Duration(seconds: 8),
      );
    } catch (_) {
      // Already over on the computer.
    }
  }

  Future<void> _finish(
    ({String text, bool dropped}) result, {
    bool keep = false,
  }) async {
    _generation++;
    await _release();
    _set(() {
      phase = result.dropped ? CallPhase.failed : CallPhase.ended;
      notice = result.text;
      canRetry = result.dropped || keep;
      liveSince = null;
      heard = '';
    });
  }

  Future<void> _stopCapturing() async {
    final gemini = _gemini;
    _gemini = null;
    await gemini?.close();
    final microphone = _microphone;
    _microphone = null;
    if (microphone != null) await _stop(microphone);
  }

  Future<void> _stop(MediaStream stream) async {
    for (final track in stream.getTracks()) {
      try {
        await track.stop();
      } catch (_) {}
    }
    try {
      await stream.dispose();
    } catch (_) {}
  }

  Future<void> _release() async {
    _connectTimer?.cancel();
    _closeTimer?.cancel();
    _closeTimer = null;
    _heardTimer?.cancel();
    await _stopCapturing();
    final channel = _channel;
    final peer = _peer;
    _channel = null;
    _peer = null;
    try {
      await channel?.close();
    } catch (_) {}
    try {
      await peer?.close();
    } catch (_) {}
  }

  void _set(VoidCallback change) {
    if (_disposed) return;
    change();
    notifyListeners();
  }

  @override
  void dispose() {
    final id = callId;
    if (running && id != null) unawaited(_endOnServer(id));
    _disposed = true;
    _generation++;
    unawaited(_frames.cancel());
    unawaited(_release());
    super.dispose();
  }
}

/// The full-screen call: who, how long, what the bot is saying, mute and
/// hang up. Starts the call when it opens and ends it when it closes.
class LiveCallPage extends StatefulWidget {
  const LiveCallPage({
    super.key,
    required this.store,
    required this.botId,
    required this.threadId,
    required this.name,
    this.autoStart = true,
  });

  final Workspace store;
  final String botId;
  final String threadId;
  final String name;
  final bool autoStart;

  @override
  State<LiveCallPage> createState() => _LiveCallPageState();
}

class _LiveCallPageState extends State<LiveCallPage> {
  late final LiveCall call = LiveCall(
    widget.store,
    botId: widget.botId,
    threadId: widget.threadId,
  );
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    if (widget.autoStart) unawaited(call.start());
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && call.phase == CallPhase.live) setState(() {});
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    call.dispose();
    super.dispose();
  }

  String _status() => switch (call.phase) {
    CallPhase.idle || CallPhase.starting => CallCopy.starting,
    CallPhase.live => '${CallCopy.live} · ${_elapsed()}',
    CallPhase.ending => CallCopy.ending,
    CallPhase.ended || CallPhase.failed => call.notice ?? CallCopy.ended,
  };

  String _elapsed() {
    final since = call.liveSince;
    if (since == null) return '0:00';
    final seconds = DateTime.now().difference(since).inSeconds;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final background = softSurface(context, strength: .042);
    return ListenableBuilder(
      listenable: call,
      builder: (context, _) {
        final over =
            call.phase == CallPhase.ended || call.phase == CallPhase.failed;
        return PopScope(
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) unawaited(call.hangUp());
          },
          child: Scaffold(
            backgroundColor: background,
            appBar: AppBar(
              backgroundColor: background,
              centerTitle: true,
              title: Text(CallCopy.button),
              actions: [
                IconButton(
                  tooltip: tr('실시간 통화 설정', 'Call settings'),
                  icon: const Icon(Icons.tune),
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => LiveSettingsPage(
                        store: widget.store,
                        onOutputChanged: call.setOutput,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            body: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Column(
                  children: [
                    SurfacePanel(
                      child: SizedBox(
                        width: double.infinity,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 20,
                          ),
                          child: Column(
                            spacing: 7,
                            children: [
                              BotAvatar(
                                store: widget.store,
                                bot:
                                    widget.store.bots[widget.botId] ??
                                    {'name': widget.name},
                                size: 62,
                              ),
                              Text(
                                widget.name,
                                style: text.titleLarge,
                                textAlign: TextAlign.center,
                              ),
                              Text(
                                _status(),
                                key: const ValueKey('call-status'),
                                textAlign: TextAlign.center,
                                style: text.bodyMedium?.copyWith(
                                  color: call.phase == CallPhase.failed
                                      ? scheme.error
                                      : scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Expanded(
                      child: SingleChildScrollView(
                        reverse: true,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (call.caption.isNotEmpty)
                              SurfacePanel(
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Text(
                                    call.caption,
                                    style: text.titleMedium,
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              ),
                            if (call.heard.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              Text(
                                tr('나: ${call.heard}', 'You: ${call.heard}'),
                                style: text.bodyMedium?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    if (over)
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 10,
                        runSpacing: 6,
                        children: [
                          OutlinedButton(
                            onPressed: () => Navigator.of(context).maybePop(),
                            child: Text(CallCopy.close),
                          ),
                          if (call.canRetry) ...[
                            FilledButton.icon(
                              onPressed: call.start,
                              icon: const Icon(Icons.call),
                              label: Text(CallCopy.retry),
                            ),
                          ],
                        ],
                      )
                    else
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          IconButton.filledTonal(
                            iconSize: 32,
                            tooltip: call.muted
                                ? CallCopy.unmute
                                : CallCopy.mute,
                            onPressed: () => call.setMuted(!call.muted),
                            icon: Icon(
                              call.muted ? Icons.mic_off : Icons.mic_none,
                            ),
                          ),
                          IconButton.filled(
                            iconSize: 36,
                            tooltip: CallCopy.hangUp,
                            style: IconButton.styleFrom(
                              backgroundColor: scheme.error,
                              foregroundColor: scheme.onError,
                            ),
                            onPressed: call.phase == CallPhase.ending
                                ? null
                                : call.hangUp,
                            icon: const Icon(Icons.call_end),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
