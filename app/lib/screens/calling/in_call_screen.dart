import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../services/api_service.dart';
import '../../services/browser_alert_service.dart';
import '../../services/native_alert_service.dart';
import '../../services/signaling_service.dart';
import '../../theme/ios_theme.dart';

class InCallScreen extends StatefulWidget {
  final String targetNumber;
  final String targetName;
  final bool isVideo;
  final bool isIncoming;
  final bool initialConnected;
  final dynamic remoteOffer;

  const InCallScreen({
    super.key,
    required this.targetNumber,
    this.targetName = 'IntraCom User',
    this.isVideo = false,
    this.isIncoming = false,
    this.initialConnected = false,
    this.remoteOffer,
  });

  @override
  State<InCallScreen> createState() => _InCallScreenState();
}

class _InCallScreenState extends State<InCallScreen> {
  bool _isMuted = false;
  bool _isSpeakerOn = false;
  bool _isVideoCamOn = false;
  bool _isFrontCamera = true;
  late bool _isConnected;
  bool _isPeerRinging = false;
  String? _mediaWarning;
  String _iceStatus = '';

  Timer? _callTimer;
  Timer? _ringTimeoutTimer;
  int _callSeconds = 0;
  StreamSubscription? _signalingSub;

  // WebRTC state
  RTCPeerConnection? _peerConnection;
  MediaStream? _localStream;
  MediaStream? _remoteStream;
  final RTCVideoRenderer _localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();
  final GlobalKey _remoteViewKey = GlobalKey();
  bool _renderersInitialized = false;
  bool _remoteHasVideo = false;
  final List<RTCIceCandidate> _pendingRemoteCandidates = [];
  bool _remoteDescSet = false;
  List<MediaDeviceInfo> _audioOutputs = [];
  String? _selectedAudioOutputId;

  @override
  void initState() {
    super.initState();
    _isVideoCamOn = widget.isVideo;
    _isSpeakerOn = widget.isVideo; // Audio calls start in normal earpiece mode; video calls start in speaker mode
    _isConnected = widget.initialConnected;

    // 1. Listen for peer signaling responses BEFORE starting WebRTC
    _signalingSub = SignalingService.instance.messageStream.listen((msg) {
      if (!mounted) return;

      final type = msg['type'];
      final from = (msg['from'] ?? '').toString();
      final cleanFrom = from.replaceAll('-', '').replaceAll('+', '');
      final cleanTarget = widget.targetNumber.replaceAll('-', '').replaceAll('+', '');

      final isMatch = from.isEmpty ||
          from == widget.targetNumber ||
          cleanFrom == cleanTarget ||
          (cleanTarget.length == 7 && cleanFrom.endsWith(cleanTarget)) ||
          (cleanFrom.length == 7 && cleanTarget.endsWith(cleanFrom));

      if (type == 'call_ringing' && isMatch) {
        if (!_isConnected && !_isPeerRinging) {
          setState(() => _isPeerRinging = true);
          BrowserAlertService.playRingback();
          NativeAlertService.startRingback();
        }
      } else if (type == 'call_answer' && isMatch) {
        _ringTimeoutTimer?.cancel();
        BrowserAlertService.stopRingback();
        NativeAlertService.stopRingback();
        if (!_isConnected) {
          setState(() {
            _isConnected = true;
          });
          _startTimer();
        }
        _handleRemoteAnswer(msg['payload']);
        _applyNativeSpeakerphone(delayedReapply: true);
      } else if (type == 'call_renegotiate' && isMatch) {
        _handleRemoteRenegotiate(msg['payload']);
      } else if (type == 'call_ice' && isMatch) {
        _handleRemoteIce(msg['payload']);
      } else if ((type == 'call_hangup' || type == 'call_reject') && isMatch) {
        _ringTimeoutTimer?.cancel();
        BrowserAlertService.stopRingback();
        NativeAlertService.stopRingback();
        _onPeerHangup();
      } else if (type == 'call_unavailable') {
        _ringTimeoutTimer?.cancel();
        _callTimer?.cancel();
        BrowserAlertService.stopRingback();
        NativeAlertService.stopRingback();
        if (mounted) {
          final reason = msg['payload']?['reason'] ?? 'User is currently offline or unreachable';
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(reason), backgroundColor: Colors.redAccent, duration: const Duration(seconds: 4)),
          );
          Navigator.pop(context);
        }
      }
    });

    if (_isConnected) {
      _startTimer();
    } else {
      // Wait for call_ringing from peer before playing ringback tone
      // 2. Start a 30-second Ringing Timeout
      _ringTimeoutTimer = Timer(const Duration(seconds: 30), () {
        if (!_isConnected && mounted) {
          _callTimer?.cancel();
          BrowserAlertService.stopRingback();
          NativeAlertService.stopRingback();
          SignalingService.instance.sendHangup(widget.targetNumber);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('No Answer (Call timed out after 30s)'),
              backgroundColor: Colors.orangeAccent,
              duration: Duration(seconds: 4),
            ),
          );
          Navigator.pop(context);
        }
      });
    }

    // 3. Initialize WebRTC media permissions, TURN/STUN ICE, and SDP exchange
    _initWebRTC();
  }

  Future<void> _applyNativeSpeakerphone({bool delayedReapply = false}) async {
    if (kIsWeb) return;
    try {
      await Helper.setSpeakerphoneOn(_isSpeakerOn);
    } catch (_) {}
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      // On iOS, AppDelegate only calls overrideOutputAudioPort without resetting AVAudioSession category
      try {
        await NativeAlertService.setSpeakerphoneOn(_isSpeakerOn);
      } catch (_) {}
    }
    if (delayedReapply) {
      // Re-apply once after initial WebRTC audio unit startup so default speaker state sticks
      Future.delayed(const Duration(milliseconds: 350), () async {
        if (!mounted) return;
        try {
          await Helper.setSpeakerphoneOn(_isSpeakerOn);
        } catch (_) {}
        if (defaultTargetPlatform == TargetPlatform.iOS) {
          try {
            await NativeAlertService.setSpeakerphoneOn(_isSpeakerOn);
          } catch (_) {}
        }
      });
    }
  }

  Future<void> _loadAudioOutputs() async {
    try {
      final devices = await navigator.mediaDevices.enumerateDevices();
      final outputs = devices.where((d) => d.kind == 'audiooutput').toList();
      if (mounted) {
        setState(() {
          _audioOutputs = outputs;
        });
      }
      if (!kIsWeb) {
        await _applyNativeSpeakerphone();
      } else if (!_isSpeakerOn && outputs.isNotEmpty) {
        // On Web, prefer earpiece / headset / default non-speaker output when starting an audio call
        final nonSpeaker = outputs.where((d) {
          final lbl = d.label.toLowerCase();
          return lbl.contains('earpiece') || lbl.contains('headset') || lbl.contains('headphone') || lbl.contains('bluetooth') || lbl.contains('airpod');
        }).toList();
        if (nonSpeaker.isNotEmpty) {
          await _selectAudioOutput(nonSpeaker.first, silent: true);
        }
      }
    } catch (_) {}
  }

  Future<void> _initWebRTC() async {
    try {
      await _localRenderer.initialize();
      await _remoteRenderer.initialize();
      if (mounted) {
        setState(() => _renderersInitialized = true);
      }

      // Fetch authenticated STUN + TURN servers in parallel with media permission
      final iceFuture = ApiService.instance.getIceServers();

      // Request native Android/iOS runtime permissions before getUserMedia
      if (!kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS)) {
        final perms = <Permission>[Permission.microphone];
        if (widget.isVideo) perms.add(Permission.camera);
        if (defaultTargetPlatform == TargetPlatform.android) perms.add(Permission.bluetoothConnect);
        await perms.request();
      }

      // Request browser/device microphone (and HD low-data video if video call) permission
      try {
        _localStream = await navigator.mediaDevices.getUserMedia({
          'audio': {
            'echoCancellation': true,
            'noiseSuppression': true,
            'autoGainControl': true,
          },
          'video': widget.isVideo
              ? {
                  'width': {'ideal': 640},
                  'height': {'ideal': 480},
                  'frameRate': {'ideal': 24},
                }
              : false,
        });
      } catch (e) {
        if (widget.isVideo) {
          // Retry with generic video: true in case ideal constraints failed on this camera
          try {
            _localStream = await navigator.mediaDevices.getUserMedia({
              'audio': true,
              'video': true,
            });
          } catch (_) {
            try {
              _localStream = await navigator.mediaDevices.getUserMedia({
                'audio': {
                  'echoCancellation': true,
                  'noiseSuppression': true,
                  'autoGainControl': true,
                },
                'video': false,
              });
              if (mounted) {
                setState(() {
                  _isVideoCamOn = false;
                  _mediaWarning = 'Camera unavailable — using Audio only';
                });
              }
            } catch (_) {
              if (mounted) {
                setState(() => _mediaWarning = 'Microphone permission denied or unavailable');
              }
            }
          }
        } else {
          if (mounted) {
            setState(() => _mediaWarning = 'Microphone permission denied or unavailable');
          }
        }
      }

      if (_localStream != null && mounted) {
        _localRenderer.srcObject = _localStream;
      }
      // Enumerate audio output devices AFTER getUserMedia permission so Bluetooth/Headset labels are visible
      _loadAudioOutputs();

      final iceServers = await iceFuture;
      _peerConnection = await createPeerConnection({
        'iceServers': iceServers,
        'sdpSemantics': 'unified-plan',
        'iceCandidatePoolSize': 4,
        'bundlePolicy': 'max-bundle',
        'rtcpMuxPolicy': 'require',
      });

      if (_localStream != null) {
        for (final track in _localStream!.getTracks()) {
          final sender = await _peerConnection!.addTrack(track, _localStream!);
          await _tuneSenderBitrate(sender, track.kind);
        }
      } else {
        // Ensure we still receive remote audio/video even if local mic/cam was denied
        await _peerConnection!.addTransceiver(
          kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
          init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
        );
        if (widget.isVideo) {
          await _peerConnection!.addTransceiver(
            kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
            init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
          );
        }
      }

      _peerConnection!.onTrack = (RTCTrackEvent event) async {
        if (!mounted) return;
        final isVideoTrack = event.track.kind == 'video';
        event.track.enabled = true;
        _remoteStream ??= event.streams.isNotEmpty
            ? event.streams[0]
            : await createLocalMediaStream('remote_stream');
        final alreadyHasTrack = _remoteStream!
            .getTracks()
            .any((t) => t.id == event.track.id);
        if (!alreadyHasTrack) {
          await _remoteStream!.addTrack(event.track);
        }
        // Force Web HTMLVideoElement refresh if video track arrived on an existing audio stream
        if (kIsWeb && isVideoTrack) {
          _remoteRenderer.srcObject = null;
        }
        _remoteRenderer.srcObject = _remoteStream;
        if (mounted) {
          setState(() {
            if (isVideoTrack || _remoteStream!.getVideoTracks().isNotEmpty) {
              _remoteHasVideo = true;
            }
          });
        }
      };

      _peerConnection!.onAddStream = (MediaStream stream) {
        if (mounted) {
          setState(() {
            _remoteStream = stream;
            _remoteRenderer.srcObject = stream;
            if (stream.getVideoTracks().isNotEmpty) {
              _remoteHasVideo = true;
            }
          });
        }
      };

      _peerConnection!.onIceConnectionState = (RTCIceConnectionState state) {
        if (!mounted) return;
        if (state == RTCIceConnectionState.RTCIceConnectionStateConnected ||
            state == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
          if (!kIsWeb) {
            _applyNativeSpeakerphone(delayedReapply: true);
          }
        }
        setState(() {
          if (state == RTCIceConnectionState.RTCIceConnectionStateConnected ||
              state == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
            _iceStatus = widget.isVideo ? 'FaceTime HD Connected' : 'HD Voice Connected';
          } else if (state == RTCIceConnectionState.RTCIceConnectionStateChecking) {
            _iceStatus = 'Connecting Media...';
          } else if (state == RTCIceConnectionState.RTCIceConnectionStateFailed) {
            _iceStatus = 'Media Reconnecting...';
          }
        });
      };

      _peerConnection!.onIceCandidate = (RTCIceCandidate candidate) {
        if (candidate.candidate != null) {
          SignalingService.instance.sendIceCandidate(widget.targetNumber, {
            'candidate': candidate.candidate,
            'sdpMid': candidate.sdpMid,
            'sdpMLineIndex': candidate.sdpMLineIndex,
          });
        }
      };

      if (widget.isIncoming) {
        final offerMap = widget.remoteOffer is Map ? widget.remoteOffer as Map : null;
        final offerSdp = offerMap?['sdp']?.toString();
        final offerType = offerMap?['type']?.toString() ?? 'offer';

        if (offerSdp != null && offerSdp.contains('v=')) {
          await _peerConnection!.setRemoteDescription(
            RTCSessionDescription(offerSdp, offerType),
          );
          _remoteDescSet = true;

          // Consume any early ICE candidates buffered by SignalingService before Accept was clicked
          final buffered = SignalingService.instance.consumeBufferedIce(widget.targetNumber);
          for (final item in buffered) {
            await _handleRemoteIce(item);
          }
          await _flushPendingIce();

          final answer = await _peerConnection!.createAnswer();
          await _peerConnection!.setLocalDescription(answer);
          SignalingService.instance.sendCallAnswer(widget.targetNumber, {
            'type': answer.type,
            'sdp': answer.sdp,
          });
        } else {
          SignalingService.instance.sendCallAnswer(widget.targetNumber, {'type': 'answer'});
        }
      } else {
        // Clear any stale ICE buffer for this peer before new offer
        SignalingService.instance.consumeBufferedIce(widget.targetNumber);

        final offer = await _peerConnection!.createOffer({
          'offerToReceiveAudio': true,
          'offerToReceiveVideo': widget.isVideo,
        });
        await _peerConnection!.setLocalDescription(offer);
        SignalingService.instance.sendCallOffer(
          widget.targetNumber,
          {'type': offer.type, 'sdp': offer.sdp},
          callType: widget.isVideo ? 'video' : 'audio',
        );
      }
    } catch (e) {
      if (!widget.isIncoming) {
        SignalingService.instance.sendCallOffer(
          widget.targetNumber,
          {'type': 'offer', 'sdp': 'fallback_signaling'},
          callType: widget.isVideo ? 'video' : 'audio',
        );
      } else {
        SignalingService.instance.sendCallAnswer(widget.targetNumber, {'type': 'answer'});
      }
    }
  }

  /// Caps bitrate for crisp FaceTime-like quality with minimal data usage (~4.8 MB/min video, ~240 KB/min audio)
  Future<void> _tuneSenderBitrate(RTCRtpSender sender, String? kind) async {
    try {
      final params = sender.parameters;
      if (params.encodings != null && params.encodings!.isNotEmpty) {
        for (final enc in params.encodings!) {
          if (kind == 'video') {
            enc.maxBitrate = 650000; // 650 kbps crisp HD
            enc.maxFramerate = 24;
          } else if (kind == 'audio') {
            enc.maxBitrate = 32000; // 32 kbps HD Opus
          }
        }
        await sender.setParameters(params);
      }
    } catch (_) {}
  }

  Future<void> _ensureAudioTracksEnabled() async {
    if (_localStream != null) {
      for (final t in _localStream!.getAudioTracks()) {
        t.enabled = !_isMuted;
      }
    }
    if (_peerConnection != null) {
      try {
        final senders = await _peerConnection!.getSenders();
        for (final sender in senders) {
          if (sender.track?.kind == 'audio') {
            sender.track!.enabled = !_isMuted;
          }
        }
      } catch (_) {}
    }
  }

  Future<void> _handleRemoteRenegotiate(dynamic payload) async {
    if (_peerConnection == null || payload is! Map) return;
    final sdp = payload['sdp']?.toString();
    final type = payload['type']?.toString() ?? 'offer';
    if (sdp != null && sdp.contains('v=')) {
      try {
        await _peerConnection!.setRemoteDescription(RTCSessionDescription(sdp, type));
        _remoteDescSet = true;
        await _ensureAudioTracksEnabled();
        final answer = await _peerConnection!.createAnswer();
        await _peerConnection!.setLocalDescription(answer);
        SignalingService.instance.sendCallAnswer(widget.targetNumber, {
          'type': answer.type,
          'sdp': answer.sdp,
        });
        await _ensureAudioTracksEnabled();
        await _applyNativeSpeakerphone();
      } catch (_) {}
    }
  }

  Future<void> _handleRemoteAnswer(dynamic payload) async {
    if (_peerConnection == null || payload is! Map) return;
    final sdp = payload['sdp']?.toString();
    final type = payload['type']?.toString() ?? 'answer';
    if (sdp != null && sdp.contains('v=')) {
      try {
        await _peerConnection!.setRemoteDescription(RTCSessionDescription(sdp, type));
        _remoteDescSet = true;
        final buffered = SignalingService.instance.consumeBufferedIce(widget.targetNumber);
        for (final item in buffered) {
          await _handleRemoteIce(item);
        }
        await _flushPendingIce();
      } catch (_) {}
    }
  }

  Future<void> _handleRemoteIce(dynamic payload) async {
    if (payload is! Map || payload['candidate'] == null) return;
    final candidate = RTCIceCandidate(
      payload['candidate'].toString(),
      payload['sdpMid']?.toString(),
      payload['sdpMLineIndex'] is int ? payload['sdpMLineIndex'] as int : 0,
    );
    if (_peerConnection != null && _remoteDescSet) {
      try {
        await _peerConnection!.addCandidate(candidate);
      } catch (_) {}
    } else {
      _pendingRemoteCandidates.add(candidate);
    }
  }

  Future<void> _flushPendingIce() async {
    if (_peerConnection == null) return;
    for (final c in _pendingRemoteCandidates) {
      try {
        await _peerConnection!.addCandidate(c);
      } catch (_) {}
    }
    _pendingRemoteCandidates.clear();
  }

  Future<void> _toggleMute() async {
    final nextMuted = !_isMuted;
    setState(() => _isMuted = nextMuted);
    if (_localStream != null) {
      for (final track in _localStream!.getAudioTracks()) {
        track.enabled = !nextMuted;
      }
    }
    if (_peerConnection != null) {
      try {
        final senders = await _peerConnection!.getSenders();
        for (final sender in senders) {
          if (sender.track?.kind == 'audio') {
            sender.track!.enabled = !nextMuted;
          }
        }
      } catch (_) {}
    }
  }

  Future<void> _toggleVideo() async {
    final nextState = !_isVideoCamOn;
    setState(() => _isVideoCamOn = nextState);

    final existingVideoTracks = _localStream?.getVideoTracks() ?? [];
    if (existingVideoTracks.isNotEmpty) {
      for (final track in existingVideoTracks) {
        track.enabled = nextState;
      }
      await _ensureAudioTracksEnabled();
      return;
    }

    // If user started an audio-only call and clicked Video mid-call, acquire camera and renegotiate!
    if (nextState && _peerConnection != null) {
      try {
        if (!kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS)) {
          await Permission.camera.request();
        }
        final camStream = await navigator.mediaDevices.getUserMedia({
          'audio': false,
          'video': {
            'width': {'ideal': 640},
            'height': {'ideal': 480},
            'frameRate': {'ideal': 24},
          },
        });
        final videoTracks = camStream.getVideoTracks();
        if (videoTracks.isNotEmpty) {
          final vTrack = videoTracks.first;
          vTrack.enabled = true;
          _localStream ??= camStream;
          if (_localStream != camStream) {
            await _localStream!.addTrack(vTrack);
          }
          _localRenderer.srcObject = _localStream;
          final sender = await _peerConnection!.addTrack(vTrack, _localStream!);
          await _tuneSenderBitrate(sender, 'video');

          // Ensure existing audio track & sender stay active during video upgrade
          await _ensureAudioTracksEnabled();

          final offer = await _peerConnection!.createOffer({
            'offerToReceiveAudio': true,
            'offerToReceiveVideo': true,
          });
          await _peerConnection!.setLocalDescription(offer);
          SignalingService.instance.sendSignal({
            'type': 'call_renegotiate',
            'to': widget.targetNumber,
            'payload': {'type': offer.type, 'sdp': offer.sdp},
          });
          await _ensureAudioTracksEnabled();
          await _applyNativeSpeakerphone();
          if (mounted) setState(() {});
        }
      } catch (_) {
        if (mounted) {
          setState(() {
            _isVideoCamOn = false;
            _mediaWarning = 'Camera permission denied or unavailable';
          });
        }
      }
    }
  }

  Future<void> _switchCamera() async {
    final videoTracks = _localStream?.getVideoTracks() ?? [];
    if (videoTracks.isEmpty) return;
    try {
      await Helper.switchCamera(videoTracks.first);
      if (mounted) {
        setState(() => _isFrontCamera = !_isFrontCamera);
      }
    } catch (_) {}
  }

  Future<void> _toggleSpeaker() async {
    final nextSpeaker = !_isSpeakerOn;
    setState(() => _isSpeakerOn = nextSpeaker);
    if (!kIsWeb) {
      await _applyNativeSpeakerphone();
      return;
    }

    // On Web: refresh audio outputs and switch between speaker vs earpiece/headset/default
    try {
      final devices = await navigator.mediaDevices.enumerateDevices();
      final outputs = devices.where((d) => d.kind == 'audiooutput').toList();
      if (mounted) setState(() => _audioOutputs = outputs);

      if (outputs.isNotEmpty) {
        MediaDeviceInfo? target;
        if (nextSpeaker) {
          target = outputs.firstWhere(
            (d) => d.label.toLowerCase().contains('speaker'),
            orElse: () => outputs.first,
          );
        } else {
          target = outputs.firstWhere(
            (d) {
              final l = d.label.toLowerCase();
              return l.contains('earpiece') || l.contains('receiver') || l.contains('headphone') || l.contains('headset') || l.contains('bluetooth') || l.contains('airpod');
            },
            orElse: () => outputs.last,
          );
        }
        await _selectAudioOutput(target, silent: true);
      }
    } catch (_) {}
  }

  Future<void> _selectAudioOutput(MediaDeviceInfo device, {bool silent = false}) async {
    try {
      await _remoteRenderer.audioOutput(device.deviceId);
    } catch (_) {}
    try {
      await Helper.selectAudioOutput(device.deviceId);
    } catch (_) {}
    if (mounted) {
      final l = device.label.toLowerCase();
      setState(() {
        _selectedAudioOutputId = device.deviceId;
        if (l.contains('speaker')) {
          _isSpeakerOn = true;
        } else if (l.contains('earpiece') || l.contains('bluetooth') || l.contains('airpod') || l.contains('head')) {
          _isSpeakerOn = false;
        }
      });
      if (!silent) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Audio routed to ${device.label.isNotEmpty ? device.label : "Selected Output"}'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    }
  }

  Future<void> _showAudioOutputPicker() async {
    try {
      final devices = await navigator.mediaDevices.enumerateDevices();
      final outputs = devices.where((d) => d.kind == 'audiooutput').toList();
      if (mounted) setState(() => _audioOutputs = outputs);
    } catch (_) {}

    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1C1C1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Select Audio Output',
                  style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                ListTile(
                  leading: Icon(
                    _isSpeakerOn ? Icons.volume_up : Icons.phone_in_talk,
                    color: IosTheme.primaryGreen,
                  ),
                  title: Text(
                    _isSpeakerOn ? 'Loud Speaker (Active)' : 'Switch to Loud Speaker',
                    style: const TextStyle(color: Colors.white),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    if (!_isSpeakerOn) _toggleSpeaker();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.hearing, color: Colors.white70),
                  title: Text(
                    !_isSpeakerOn ? 'Normal / Earpiece (Active)' : 'Switch to Normal / Earpiece',
                    style: const TextStyle(color: Colors.white),
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    if (_isSpeakerOn) _toggleSpeaker();
                  },
                ),
                if (_audioOutputs.isNotEmpty) const Divider(color: Colors.white12),
                ..._audioOutputs.map((device) {
                  final label = device.label.isNotEmpty ? device.label : 'Audio Device (${device.deviceId.substring(0, device.deviceId.length > 6 ? 6 : device.deviceId.length)})';
                  final isBt = label.toLowerCase().contains('bluetooth') ||
                      label.toLowerCase().contains('airpod') ||
                      label.toLowerCase().contains('buds') ||
                      label.toLowerCase().contains('head');
                  final isSelected = _selectedAudioOutputId == device.deviceId;
                  return ListTile(
                    leading: Icon(
                      isBt ? Icons.bluetooth_audio : Icons.speaker_group_outlined,
                      color: isSelected ? IosTheme.primaryGreen : Colors.white70,
                    ),
                    title: Text(
                      label,
                      style: TextStyle(
                        color: isSelected ? IosTheme.primaryGreen : Colors.white,
                        fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                      ),
                    ),
                    trailing: isSelected ? const Icon(Icons.check, color: IosTheme.primaryGreen) : null,
                    onTap: () {
                      Navigator.pop(ctx);
                      _selectAudioOutput(device);
                    },
                  );
                }),
              ],
            ),
          ),
        );
      },
    );
  }

  void _startTimer() {
    _callTimer?.cancel();
    _callTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() => _callSeconds++);
      }
    });
  }

  void _onPeerHangup() {
    _ringTimeoutTimer?.cancel();
    _callTimer?.cancel();
    BrowserAlertService.stopRingback();
    NativeAlertService.stopRingback();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Call ended'), duration: Duration(seconds: 2)),
      );
      Navigator.pop(context);
    }
  }

  void _endCall() {
    _ringTimeoutTimer?.cancel();
    _callTimer?.cancel();
    BrowserAlertService.stopRingback();
    NativeAlertService.stopRingback();
    SignalingService.instance.sendHangup(widget.targetNumber);
    if (mounted) {
      Navigator.pop(context);
    }
  }

  String _formatDuration(int seconds) {
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  @override
  void dispose() {
    _ringTimeoutTimer?.cancel();
    _callTimer?.cancel();
    _signalingSub?.cancel();
    BrowserAlertService.stopRingback();
    NativeAlertService.stopRingback();
    SignalingService.instance.consumeBufferedIce(widget.targetNumber);
    _localStream?.getTracks().forEach((t) => t.stop());
    _localStream?.dispose();
    _remoteStream?.dispose();
    _peerConnection?.close();
    _localRenderer.dispose();
    _remoteRenderer.dispose();
    Future.delayed(const Duration(milliseconds: 500), () {
      ApiService.instance.callHistoryRefreshNotifier.value++;
    });
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final showRemoteVideo = (_remoteHasVideo || widget.isVideo) && _remoteStream != null && _renderersInitialized;
    final showLocalVideo = _isVideoCamOn && _localStream != null && _localStream!.getVideoTracks().isNotEmpty && _renderersInitialized;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          // Keep ONE stable Positioned.fill RTCVideoView node (using GlobalKey) so Web <video> is never destroyed/recreated!
          if (_renderersInitialized)
            Positioned.fill(
              child: Opacity(
                opacity: showRemoteVideo ? 1.0 : 0.01,
                child: RTCVideoView(
                  _remoteRenderer,
                  key: _remoteViewKey,
                  objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                ),
              ),
            ),

          // Local PiP Video Preview with Front/Back Camera Switch button
          if (showLocalVideo)
            Positioned(
              top: 56,
              right: 20,
              width: 110,
              height: 155,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.white24),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      RTCVideoView(
                        _localRenderer,
                        mirror: _isFrontCamera,
                        objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                      ),
                      Positioned(
                        right: 6,
                        bottom: 6,
                        child: GestureDetector(
                          onTap: _switchCamera,
                          child: Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.6),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.cameraswitch_rounded,
                              color: Colors.white,
                              size: 18,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          SafeArea(
            child: Column(
              children: [
                const SizedBox(height: 30),
                Text(
                  widget.targetName,
                  style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: Colors.white),
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.white10,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    widget.targetNumber,
                    style: const TextStyle(fontSize: 16, color: IosTheme.primaryGreen, fontWeight: FontWeight.w600, letterSpacing: 1),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  _isConnected
                      ? _formatDuration(_callSeconds)
                      : (_isPeerRinging ? 'Ringing...' : 'Connecting...'),
                  style: TextStyle(
                    fontSize: 15,
                    color: _isConnected
                        ? Colors.white70
                        : (_isPeerRinging ? IosTheme.primaryGreen : Colors.amberAccent),
                    fontWeight: _isConnected ? FontWeight.w500 : FontWeight.w600,
                  ),
                ),
                if (_iceStatus.isNotEmpty && _isConnected) ...[
                  const SizedBox(height: 4),
                  Text(
                    _iceStatus,
                    style: const TextStyle(fontSize: 12, color: IosTheme.primaryGreen, fontWeight: FontWeight.w500),
                  ),
                ],
                if (_mediaWarning != null) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.orange.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _mediaWarning!,
                      style: const TextStyle(fontSize: 12, color: Colors.orangeAccent),
                    ),
                  ),
                ],

                const Spacer(),

                if (!showRemoteVideo)
                  Center(
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        if (_isConnected)
                          Container(
                            width: 170,
                            height: 170,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(color: IosTheme.primaryGreen.withValues(alpha: 0.3), width: 2),
                            ),
                          ),
                        CircleAvatar(
                          radius: 65,
                          backgroundColor: const Color(0xFF2C2C2E),
                          child: Icon(
                            widget.isVideo ? Icons.videocam : Icons.person,
                            size: 60,
                            color: Colors.white70,
                          ),
                        ),
                      ],
                    ),
                  ),

                const Spacer(),

                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 32),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          _buildCallActionButton(
                            icon: _isMuted ? Icons.mic_off : Icons.mic,
                            label: 'Mute',
                            isActive: _isMuted,
                            onTap: _toggleMute,
                          ),
                          _buildCallActionButton(
                            icon: Icons.dialpad,
                            label: 'Keypad',
                            isActive: false,
                            onTap: () {},
                          ),
                          _buildCallActionButton(
                            icon: _isSpeakerOn ? Icons.volume_up : Icons.volume_down,
                            label: 'Speaker',
                            isActive: _isSpeakerOn,
                            onTap: _toggleSpeaker,
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          _buildCallActionButton(
                            icon: _isVideoCamOn ? Icons.videocam : Icons.videocam_off,
                            label: 'Video',
                            isActive: _isVideoCamOn,
                            onTap: _toggleVideo,
                          ),
                          _buildCallActionButton(
                            icon: Icons.bluetooth_audio,
                            label: 'Audio',
                            isActive: _selectedAudioOutputId != null,
                            onTap: _showAudioOutputPicker,
                          ),
                          _buildCallActionButton(
                            icon: Icons.chat_bubble_outline,
                            label: 'Chat',
                            isActive: false,
                            onTap: () => Navigator.pop(context),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 36),

                GestureDetector(
                  onTap: _endCall,
                  child: Container(
                    width: 72,
                    height: 72,
                    decoration: const BoxDecoration(
                      color: Colors.redAccent,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.call_end,
                      size: 36,
                      color: Colors.white,
                    ),
                  ),
                ),

                const SizedBox(height: 24),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCallActionButton({
    required IconData icon,
    required String label,
    required bool isActive,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        children: [
          Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(
              color: isActive ? Colors.white : const Color(0xFF2C2C2E),
              shape: BoxShape.circle,
            ),
            child: Icon(
              icon,
              size: 28,
              color: isActive ? Colors.black : Colors.white,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            label,
            style: const TextStyle(fontSize: 12, color: Colors.white70),
          ),
        ],
      ),
    );
  }
}
