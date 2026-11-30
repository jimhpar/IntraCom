import 'dart:async';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'contacts/contacts_screen.dart';
import 'calls/call_history_screen.dart';
import 'dialer/dialer_screen.dart';
import 'messages/messages_screen.dart';
import 'hangout/hangout_screen.dart';
import 'profile/profile_screen.dart';
import 'calling/in_call_screen.dart';
import 'messages/chat_screen.dart';
import '../services/api_service.dart';
import '../services/browser_alert_service.dart';
import '../services/native_alert_service.dart';
import '../services/signaling_service.dart';
import '../theme/ios_theme.dart';

class MainNavigationScreen extends StatefulWidget {
  const MainNavigationScreen({super.key});

  @override
  State<MainNavigationScreen> createState() => _MainNavigationScreenState();
}

class _MainNavigationScreenState extends State<MainNavigationScreen> with WidgetsBindingObserver {
  int _currentIndex = 2; // Default to Keypad/Dialer (index 2) like iPhone
  StreamSubscription? _signalingSub;
  bool _isIncomingCallVisible = false;
  bool _incomingCancelled = false;
  bool _isAppInForeground = true;
  BuildContext? _incomingCallDialogCtx;
  Timer? _incomingAutoDismissTimer;
  Map<String, dynamic>? _pendingIncomingCall;

  // Ordered: Contacts -> Recents (Call History) -> Keypad -> Messages -> Hangout -> Profile
  final List<Widget> _screens = const [
    ContactsScreen(),
    CallHistoryScreen(),
    DialerScreen(),
    MessagesScreen(),
    HangoutScreen(),
    ProfileScreen(),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _listenForIncomingEvents();
    // Initial fetch to populate Navbar unread red dot immediately
    ApiService.instance.getConversations();
    BrowserAlertService.requestNotificationPermission();
    NativeAlertService.initAndStartBackgroundService();
    NativeAlertService.setCallKitCallbacks(
      onAccept: () {
        final c = _pendingIncomingCall;
        if (c == null || !mounted) return;
        _pendingIncomingCall = null;
        _dismissIncomingCallPopup();
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => InCallScreen(
              targetNumber: c['number'],
              targetName: c['name'],
              isVideo: c['isVideo'] == true,
              isIncoming: true,
              initialConnected: true,
              remoteOffer: c['offer'],
            ),
          ),
        );
      },
      onDecline: () {
        final c = _pendingIncomingCall;
        if (c == null) return;
        _pendingIncomingCall = null;
        SignalingService.instance.sendHangup(c['number']);
        _dismissIncomingCallPopup();
      },
      onVoipToken: (token) {
        ApiService.instance.registerVoipToken(token);
      },
    );
    NativeAlertService.getVoipToken().then((token) {
      if (token != null && token.isNotEmpty) {
        ApiService.instance.registerVoipToken(token);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _isAppInForeground = state == AppLifecycleState.resumed;
    if (_isAppInForeground) {
      SignalingService.instance.ensureConnected();
    }
  }

  void _dismissIncomingCallPopup() {
    _incomingCancelled = true;
    _incomingAutoDismissTimer?.cancel();
    _incomingAutoDismissTimer = null;
    BrowserAlertService.stopRingtone();
    BrowserAlertService.stopTabFlash();
    BrowserAlertService.closeCallNotification();
    NativeAlertService.cancelIncomingCallNotification();
    if (_incomingCallDialogCtx != null && mounted) {
      try {
        Navigator.of(_incomingCallDialogCtx!, rootNavigator: true).pop();
      } catch (_) {}
      _incomingCallDialogCtx = null;
    }
    _isIncomingCallVisible = false;
  }

  void _listenForIncomingEvents() {
    _signalingSub = SignalingService.instance.messageStream.listen((msg) async {
      if (!mounted) return;

      final type = msg['type'];

      if (type == 'call_offer' && !_isIncomingCallVisible) {
        // Ignore stale call offers older than 30s (e.g. waking up a sleeping background tab)
        final ts = msg['timestamp'];
        if (ts is int) {
          final ageMs = DateTime.now().millisecondsSinceEpoch - ts;
          if (ageMs > 30000) return;
        }

        final callerNumber = (msg['from'] ?? 'Unknown Caller').toString();
        final callerName = (msg['caller_name'] ?? 'IntraCom User').toString();
        final isVideo = msg['call_type'] == 'video';
        final offerPayload = msg['payload'];

        _incomingCancelled = false;
        _pendingIncomingCall = {
          'number': callerNumber,
          'name': callerName,
          'isVideo': isVideo,
          'offer': offerPayload,
        };
        // Acknowledge to caller that receiver's device is actually ringing now
        SignalingService.instance.sendCallRinging(callerNumber);
        final isLocked = await NativeAlertService.isDeviceLocked();

        BrowserAlertService.playRingtone();
        BrowserAlertService.startTabFlash('📞 Incoming Call: $callerName');
        BrowserAlertService.showCallNotification(callerName, callerNumber);

        if (!_isAppInForeground || isLocked) {
          // On Android: triggers full-screen intent on lockscreen, or heads-up banner when unlocked in another app
          await NativeAlertService.showIncomingCallNotification(
            callerName: callerName,
            callerNumber: callerNumber,
            isVideo: isVideo,
          );
        }

        if (mounted && !_incomingCancelled) {
          _showIncomingCallDialog(
            callerNumber,
            callerName,
            isVideo,
            offerPayload,
            fullScreenLock: isLocked,
          );
        }
      } else if (type == 'call_hangup' || type == 'call_reject') {
        if (_isIncomingCallVisible || _incomingCallDialogCtx != null) {
          _dismissIncomingCallPopup();
        } else {
          // In case hangup arrived in the same microtask batch right before dialog builder ran
          _incomingCancelled = true;
          BrowserAlertService.stopRingtone();
          BrowserAlertService.stopTabFlash();
          BrowserAlertService.closeCallNotification();
          NativeAlertService.cancelIncomingCallNotification();
        }
      } else if (type == 'chat_message' || type == 'hub_chat_message') {
        final isHub = type == 'hub_chat_message';
        final payload = msg['payload'] ?? {};
        final text = (payload['content'] ?? payload['text'] ?? msg['content'] ?? '').toString();
        final senderName = (msg['caller_name'] ?? payload['sender_name'] ?? msg['from'] ?? 'User').toString();
        final senderNum = (msg['from'] ?? payload['sender_num'] ?? '').toString();
        final hubId = (msg['hangout_id'] ?? payload['hangout_id'] ?? '').toString();

        // Don't notify for our own echo in hub chat
        final myNum = ApiService.instance.currentUser?['full_number'] ?? '';
        if (isHub && senderNum == myNum) return;

        // Refresh unread counts for Navbar Red Dot & Chat Threads
        if (!isHub) {
          ApiService.instance.getConversations();
        }

        final activePeer = SignalingService.instance.activeChatPeer ?? '';
        final cleanActive = activePeer.replaceAll('+', '').replaceAll('-', '');
        final cleanTarget = (isHub ? hubId : senderNum).replaceAll('+', '').replaceAll('-', '');
        final isSameChatOpen = cleanActive.isNotEmpty &&
            (cleanActive == cleanTarget ||
                (cleanActive.length == 7 && cleanTarget.endsWith(cleanActive)) ||
                (cleanTarget.length == 7 && cleanActive.endsWith(cleanTarget)));

        if (text.isNotEmpty && !isSameChatOpen) {
          BrowserAlertService.playMessageSound();
          BrowserAlertService.startTabFlash('💬 $senderName: $text');

          if (!_isAppInForeground) {
            NativeAlertService.showMessageNotification(
              senderName: isHub ? '$senderName (Hangout)' : senderName,
              text: text,
            );
          }

          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: const Color(0xFF1C1C1E),
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              content: Row(
                children: [
                  const Icon(CupertinoIcons.chat_bubble_fill, color: IosTheme.primaryGreen, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(senderName, style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white)),
                        Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70)),
                      ],
                    ),
                  ),
                ],
              ),
              action: SnackBarAction(
                label: 'Reply',
                textColor: IosTheme.primaryGreen,
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ChatScreen(
                        contactName: isHub ? 'Hangout Chat' : senderName,
                        contactNumber: isHub ? hubId : senderNum,
                        isHubChat: isHub,
                      ),
                    ),
                  );
                },
              ),
              duration: const Duration(seconds: 4),
            ),
          );
        }
      }
    });
  }

  void _showIncomingCallDialog(
    String callerNumber,
    String callerName,
    bool isVideo,
    dynamic offerPayload, {
    bool fullScreenLock = false,
  }) {
    _isIncomingCallVisible = true;

    _incomingAutoDismissTimer?.cancel();
    _incomingAutoDismissTimer = Timer(const Duration(seconds: 32), () {
      if (_isIncomingCallVisible && mounted) {
        _dismissIncomingCallPopup();
      }
    });

    if (fullScreenLock) {
      showGeneralDialog(
        context: context,
        barrierDismissible: false,
        barrierColor: Colors.black,
        pageBuilder: (ctx, anim1, anim2) {
          _incomingCallDialogCtx = ctx;
          if (_incomingCancelled) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (ctx.mounted) Navigator.of(ctx, rootNavigator: true).pop();
            });
          }
          return Scaffold(
            backgroundColor: Colors.black,
            body: SafeArea(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const SizedBox(height: 48),
                  Column(
                    children: [
                      Text(
                        isVideo ? 'Incoming Video Call' : 'Incoming IntraCom Call',
                        style: const TextStyle(
                          fontSize: 16,
                          color: IosTheme.primaryGreen,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        callerName,
                        style: const TextStyle(fontSize: 32, fontWeight: FontWeight.bold, color: Colors.white),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
                        decoration: BoxDecoration(
                          color: Colors.white12,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Text(
                          callerNumber,
                          style: const TextStyle(fontSize: 18, color: Colors.white, fontWeight: FontWeight.w600, letterSpacing: 1),
                        ),
                      ),
                      const SizedBox(height: 44),
                      const CircleAvatar(
                        radius: 62,
                        backgroundColor: Color(0xFF2C2C2E),
                        child: Icon(Icons.person, size: 64, color: Colors.white70),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 56, left: 44, right: 44),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Column(
                          children: [
                            GestureDetector(
                              onTap: () {
                                _isIncomingCallVisible = false;
                                BrowserAlertService.stopRingtone();
                                BrowserAlertService.stopTabFlash();
                                NativeAlertService.cancelIncomingCallNotification();
                                SignalingService.instance.sendHangup(callerNumber);
                                Navigator.pop(ctx);
                              },
                              child: Container(
                                width: 74,
                                height: 74,
                                decoration: const BoxDecoration(color: Color(0xFFFF3B30), shape: BoxShape.circle),
                                child: const Icon(Icons.call_end, size: 36, color: Colors.white),
                              ),
                            ),
                            const SizedBox(height: 8),
                            const Text('Decline', style: TextStyle(color: Colors.white70, fontSize: 13)),
                          ],
                        ),
                        Column(
                          children: [
                            GestureDetector(
                              onTap: () {
                                _isIncomingCallVisible = false;
                                BrowserAlertService.stopRingtone();
                                BrowserAlertService.stopTabFlash();
                                NativeAlertService.cancelIncomingCallNotification();
                                Navigator.pop(ctx);
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => InCallScreen(
                                      targetNumber: callerNumber,
                                      targetName: callerName,
                                      isVideo: isVideo,
                                      isIncoming: true,
                                      initialConnected: true,
                                      remoteOffer: offerPayload,
                                    ),
                                  ),
                                );
                              },
                              child: Container(
                                width: 74,
                                height: 74,
                                decoration: const BoxDecoration(color: IosTheme.primaryGreen, shape: BoxShape.circle),
                                child: const Icon(Icons.call, size: 36, color: Colors.white),
                              ),
                            ),
                            const SizedBox(height: 8),
                            const Text('Accept', style: TextStyle(color: Colors.white70, fontSize: 13, fontWeight: FontWeight.bold)),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ).then((_) {
        _incomingAutoDismissTimer?.cancel();
        _incomingAutoDismissTimer = null;
        _isIncomingCallVisible = false;
        _incomingCallDialogCtx = null;
        BrowserAlertService.stopRingtone();
        BrowserAlertService.stopTabFlash();
        BrowserAlertService.closeCallNotification();
        NativeAlertService.cancelIncomingCallNotification();
      });
      return;
    }

    showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black54,
      builder: (ctx) {
        _incomingCallDialogCtx = ctx;
        if (_incomingCancelled) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (ctx.mounted) Navigator.of(ctx, rootNavigator: true).pop();
          });
        }
        return Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.only(top: 24, left: 16, right: 16),
            child: Material(
              color: Colors.transparent,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1C1C1E),
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: Colors.white12, width: 1),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.55),
                        blurRadius: 24,
                        offset: const Offset(0, 10),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              color: IosTheme.primaryGreen.withValues(alpha: 0.18),
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              isVideo ? CupertinoIcons.videocam_fill : CupertinoIcons.phone_fill,
                              color: IosTheme.primaryGreen,
                              size: 24,
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  isVideo ? 'Incoming Video Call' : 'Incoming IntraCom Call',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: IosTheme.primaryGreen,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  callerName,
                                  style: const TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.white,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                                Text(
                                  callerNumber,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    color: Colors.white60,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      Row(
                        children: [
                          Expanded(
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFFFF3B30),
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              icon: const Icon(Icons.call_end, size: 18),
                              label: const Text('Decline', style: TextStyle(fontWeight: FontWeight.bold)),
                              onPressed: () {
                                _isIncomingCallVisible = false;
                                BrowserAlertService.stopRingtone();
                                BrowserAlertService.stopTabFlash();
                                SignalingService.instance.sendHangup(callerNumber);
                                Navigator.pop(ctx);
                              },
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: IosTheme.primaryGreen,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              icon: const Icon(Icons.call, size: 18),
                              label: const Text('Accept', style: TextStyle(fontWeight: FontWeight.bold)),
                              onPressed: () {
                                _isIncomingCallVisible = false;
                                BrowserAlertService.stopRingtone();
                                BrowserAlertService.stopTabFlash();
                                Navigator.pop(ctx);
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => InCallScreen(
                                      targetNumber: callerNumber,
                                      targetName: callerName,
                                      isVideo: isVideo,
                                      isIncoming: true,
                                      initialConnected: true,
                                      remoteOffer: offerPayload,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ).then((_) {
      _incomingAutoDismissTimer?.cancel();
      _incomingAutoDismissTimer = null;
      _isIncomingCallVisible = false;
      _incomingCallDialogCtx = null;
      BrowserAlertService.stopRingtone();
      BrowserAlertService.stopTabFlash();
      BrowserAlertService.closeCallNotification();
      NativeAlertService.cancelIncomingCallNotification();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _incomingAutoDismissTimer?.cancel();
    _signalingSub?.cancel();
    super.dispose();
  }

  Widget _buildMessagesNavIcon(bool active) {
    return ValueListenableBuilder<int>(
      valueListenable: ApiService.instance.unreadMessagesNotifier,
      builder: (context, unreadCount, _) {
        final icon = Icon(active ? CupertinoIcons.chat_bubble_2_fill : CupertinoIcons.chat_bubble_2);
        if (unreadCount <= 0) return icon;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            icon,
            Positioned(
              right: -6,
              top: -4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                constraints: const BoxConstraints(minWidth: 14, minHeight: 14),
                decoration: BoxDecoration(
                  color: const Color(0xFFFF3B30),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  unreadCount > 99 ? '99+' : unreadCount.toString(),
                  style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _currentIndex,
        children: _screens,
      ),
      bottomNavigationBar: BottomNavigationBar(
        type: BottomNavigationBarType.fixed,
        currentIndex: _currentIndex,
        onTap: (index) {
          setState(() => _currentIndex = index);
          if (index == 1) {
            ApiService.instance.callHistoryRefreshNotifier.value++;
          }
        },
        items: [
          const BottomNavigationBarItem(
            icon: Icon(CupertinoIcons.person_2),
            activeIcon: Icon(CupertinoIcons.person_2_fill),
            label: 'Contacts',
          ),
          const BottomNavigationBarItem(
            icon: Icon(CupertinoIcons.clock),
            activeIcon: Icon(CupertinoIcons.clock_fill),
            label: 'Recents',
          ),
          const BottomNavigationBarItem(
            icon: Icon(CupertinoIcons.circle_grid_3x3),
            activeIcon: Icon(CupertinoIcons.circle_grid_3x3_fill),
            label: 'Keypad',
          ),
          BottomNavigationBarItem(
            icon: _buildMessagesNavIcon(false),
            activeIcon: _buildMessagesNavIcon(true),
            label: 'Messages',
          ),
          const BottomNavigationBarItem(
            icon: Icon(CupertinoIcons.speaker_2),
            activeIcon: Icon(CupertinoIcons.speaker_2_fill),
            label: 'Hangout',
          ),
          const BottomNavigationBarItem(
            icon: Icon(CupertinoIcons.person_crop_circle),
            activeIcon: Icon(CupertinoIcons.person_crop_circle_fill),
            label: 'Profile',
          ),
        ],
      ),
    );
  }
}
