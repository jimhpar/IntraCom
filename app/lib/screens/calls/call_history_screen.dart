import 'dart:async';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../../services/api_service.dart';
import '../../services/signaling_service.dart';
import '../../theme/ios_theme.dart';
import '../calling/in_call_screen.dart';

class CallHistoryScreen extends StatefulWidget {
  const CallHistoryScreen({super.key});

  @override
  State<CallHistoryScreen> createState() => _CallHistoryScreenState();
}

class _CallHistoryScreenState extends State<CallHistoryScreen> {
  List<Map<String, dynamic>> _allCalls = [];
  bool _loading = true;
  int _selectedSegment = 0; // 0 = All, 1 = Missed
  StreamSubscription? _signalSub;

  @override
  void initState() {
    super.initState();
    _loadHistory();
    ApiService.instance.callHistoryRefreshNotifier.addListener(_onRefreshSignal);
    _signalSub = SignalingService.instance.messageStream.listen((msg) {
      final type = msg['type'];
      if (type == 'call_offer' ||
          type == 'call_answer' ||
          type == 'call_hangup' ||
          type == 'call_reject' ||
          type == 'call_unavailable') {
        Future.delayed(const Duration(milliseconds: 600), () {
          if (mounted) _loadHistory(silent: true);
        });
      }
    });
  }

  void _onRefreshSignal() {
    if (mounted) _loadHistory(silent: true);
  }

  @override
  void dispose() {
    ApiService.instance.callHistoryRefreshNotifier.removeListener(_onRefreshSignal);
    _signalSub?.cancel();
    super.dispose();
  }

  Future<void> _loadHistory({bool silent = false}) async {
    if (!silent) {
      setState(() => _loading = true);
    }
    final list = await ApiService.instance.getCallHistory();
    if (mounted) {
      setState(() {
        _allCalls = list;
        _loading = false;
      });
    }
  }

  Future<void> _clearAll() async {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).cardColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'Clear Call History?',
          style: TextStyle(
            color: isDark ? Colors.white : const Color(0xFF1C1C1E),
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Text(
          'Are you sure you want to remove all call records? This cannot be undone.',
          style: TextStyle(color: isDark ? Colors.white70 : const Color(0xFF3A3A3C)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear All', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      final success = await ApiService.instance.clearCallHistory();
      if (success && mounted) {
        setState(() {
          _allCalls.clear();
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Call history cleared'), duration: Duration(seconds: 2)),
        );
      }
    }
  }

  Future<void> _deleteCall(String id) async {
    final success = await ApiService.instance.deleteCallLog(id);
    if (success && mounted) {
      setState(() {
        _allCalls.removeWhere((c) => c['id'] == id);
      });
    }
  }

  String _formatCallTime(dynamic timestamp) {
    if (timestamp == null) return '';
    try {
      final dt = DateTime.parse(timestamp.toString()).toLocal();
      final now = DateTime.now();
      final diffDays = now.difference(dt).inDays;

      final hour = dt.hour > 12 ? dt.hour - 12 : (dt.hour == 0 ? 12 : dt.hour);
      final period = dt.hour >= 12 ? 'PM' : 'AM';
      final min = dt.minute.toString().padLeft(2, '0');
      final timeStr = '$hour:$min $period';

      if (diffDays == 0 && dt.day == now.day) {
        return timeStr;
      } else if (diffDays <= 1) {
        return 'Yesterday';
      } else if (diffDays < 7) {
        const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
        return days[dt.weekday - 1];
      } else {
        return '${dt.day}/${dt.month}';
      }
    } catch (_) {
      return '';
    }
  }

  String _formatDuration(int seconds) {
    if (seconds <= 0) return 'Missed';
    final m = seconds ~/ 60;
    final s = seconds % 60;
    if (m > 0) {
      return '${m}m ${s}s';
    }
    return '${s}s';
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryTextColor = isDark ? Colors.white : const Color(0xFF1C1C1E);
    final secondaryTextColor = isDark ? Colors.white54 : const Color(0xFF8E8E93);
    final dividerColor = isDark ? Colors.white10 : const Color(0xFFE5E5EA);

    final filteredCalls = _selectedSegment == 1
        ? _allCalls.where((c) => (c['status'] ?? '').toString().toLowerCase() == 'missed').toList()
        : _allCalls;

    return Scaffold(
      appBar: AppBar(
        title: CupertinoSlidingSegmentedControl<int>(
          backgroundColor: isDark ? const Color(0xFF2C2C2E) : const Color(0xFFE5E5EA),
          thumbColor: isDark ? const Color(0xFF636366) : Colors.white,
          groupValue: _selectedSegment,
          children: {
            0: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                'All',
                style: TextStyle(
                  color: primaryTextColor,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            1: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                'Missed',
                style: TextStyle(
                  color: primaryTextColor,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          },
          onValueChanged: (val) {
            if (val != null) setState(() => _selectedSegment = val);
          },
        ),
        centerTitle: true,
        actions: [
          if (_allCalls.isNotEmpty)
            TextButton(
              onPressed: _clearAll,
              child: const Text(
                'Clear',
                style: TextStyle(color: Colors.redAccent, fontSize: 16, fontWeight: FontWeight.w500),
              ),
            ),
          IconButton(
            icon: Icon(Icons.refresh, color: secondaryTextColor),
            onPressed: _loadHistory,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : filteredCalls.isEmpty
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        CupertinoIcons.phone_badge_plus,
                        size: 64,
                        color: secondaryTextColor.withValues(alpha: 0.5),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        _selectedSegment == 1 ? 'No Missed Calls' : 'No Recent Calls',
                        style: TextStyle(fontSize: 18, color: secondaryTextColor, fontWeight: FontWeight.w500),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Your call history will appear here.',
                        style: TextStyle(fontSize: 14, color: secondaryTextColor.withValues(alpha: 0.7)),
                      ),
                    ],
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _loadHistory,
                  child: ListView.separated(
                    itemCount: filteredCalls.length,
                    separatorBuilder: (context, index) => Divider(height: 1, indent: 56, color: dividerColor),
                    itemBuilder: (ctx, idx) {
                      final call = filteredCalls[idx];
                      final isOutgoing = call['is_outgoing'] == true;
                      final isMissed = (call['status'] ?? '').toString().toLowerCase() == 'missed';
                      final isVideo = (call['call_type'] ?? '').toString().toLowerCase() == 'video';
                      final peerName = call['peer_name'] ?? call['peer_number'] ?? 'IntraCom User';
                      final peerNumber = call['peer_number'] ?? '';
                      final peerDistrict = call['peer_district'] ?? '';
                      final duration = call['duration_seconds'] is int ? call['duration_seconds'] as int : 0;
                      final timeStr = _formatCallTime(call['started_at']);

                      return Dismissible(
                        key: Key(call['id']?.toString() ?? '$idx'),
                        direction: DismissDirection.endToStart,
                        background: Container(
                          color: Colors.red,
                          alignment: Alignment.centerRight,
                          padding: const EdgeInsets.only(right: 20),
                          child: const Icon(CupertinoIcons.trash, color: Colors.white),
                        ),
                        onDismissed: (_) {
                          if (call['id'] != null) {
                            _deleteCall(call['id'].toString());
                          }
                        },
                        child: ListTile(
                          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                          leading: Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Icon(
                              isOutgoing
                                  ? CupertinoIcons.arrow_up_right
                                  : (isMissed ? CupertinoIcons.arrow_down_left : CupertinoIcons.arrow_down_left),
                              color: isMissed
                                  ? Colors.redAccent
                                  : (isOutgoing ? IosTheme.accentBlue : IosTheme.primaryGreen),
                              size: 18,
                            ),
                          ),
                          title: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  peerName,
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                    color: isMissed ? Colors.redAccent : primaryTextColor,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Text(
                                timeStr,
                                style: TextStyle(fontSize: 13, color: secondaryTextColor),
                              ),
                            ],
                          ),
                          subtitle: Row(
                            children: [
                              if (isVideo)
                                Padding(
                                  padding: const EdgeInsets.only(right: 4),
                                  child: Icon(CupertinoIcons.video_camera, size: 14, color: secondaryTextColor),
                                ),
                              Text(
                                '$peerNumber ${peerDistrict.isNotEmpty ? "• $peerDistrict" : ""}',
                                style: TextStyle(fontSize: 13, color: secondaryTextColor),
                              ),
                              if (!isMissed && duration > 0) ...[
                                Text(' • ', style: TextStyle(color: secondaryTextColor)),
                                Text(_formatDuration(duration), style: TextStyle(fontSize: 12, color: secondaryTextColor)),
                              ],
                            ],
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Audio Call',
                                icon: const Icon(CupertinoIcons.phone_fill, color: IosTheme.primaryGreen, size: 20),
                                onPressed: () {
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) => InCallScreen(
                                        targetNumber: peerNumber,
                                        targetName: peerName,
                                        isVideo: false,
                                      ),
                                    ),
                                  );
                                },
                              ),
                              IconButton(
                                tooltip: 'Video Call',
                                icon: const Icon(CupertinoIcons.video_camera_solid, color: IosTheme.accentBlue, size: 22),
                                onPressed: () {
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) => InCallScreen(
                                        targetNumber: peerNumber,
                                        targetName: peerName,
                                        isVideo: true,
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ],
                          ),
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => CallPeerDetailScreen(
                                  peerNumber: peerNumber,
                                  peerName: peerName,
                                  peerDistrict: peerDistrict,
                                  allCalls: _allCalls,
                                ),
                              ),
                            );
                          },
                        ),
                      );
                    },
                  ),
                ),
    );
  }
}

class CallPeerDetailScreen extends StatefulWidget {
  final String peerNumber;
  final String peerName;
  final String peerDistrict;
  final List<Map<String, dynamic>> allCalls;

  const CallPeerDetailScreen({
    super.key,
    required this.peerNumber,
    required this.peerName,
    required this.peerDistrict,
    required this.allCalls,
  });

  @override
  State<CallPeerDetailScreen> createState() => _CallPeerDetailScreenState();
}

class _CallPeerDetailScreenState extends State<CallPeerDetailScreen> {
  bool _isSavedContact = false;
  late String _displayName;
  List<Map<String, dynamic>> _peerCalls = [];

  String _clean(String s) => s.replaceAll('+', '').replaceAll('-', '').trim();

  @override
  void initState() {
    super.initState();
    _displayName = widget.peerName;
    _filterCalls();
    _checkIfSavedContact();
  }

  void _filterCalls() {
    final targetClean = _clean(widget.peerNumber);
    _peerCalls = widget.allCalls.where((c) {
      final numClean = _clean((c['peer_number'] ?? '').toString());
      return numClean == targetClean ||
          (targetClean.length == 7 && numClean.endsWith(targetClean)) ||
          (numClean.length == 7 && targetClean.endsWith(numClean));
    }).toList();
  }

  Future<void> _checkIfSavedContact() async {
    final saved = await ApiService.instance.getSavedContacts();
    final targetClean = _clean(widget.peerNumber);
    final match = saved.where((c) {
      final numClean = _clean((c['number'] ?? '').toString());
      return numClean == targetClean ||
          (targetClean.length == 7 && numClean.endsWith(targetClean)) ||
          (numClean.length == 7 && targetClean.endsWith(numClean));
    }).toList();
    if (mounted) {
      setState(() {
        _isSavedContact = match.isNotEmpty;
        if (match.isNotEmpty && (match.first['name'] ?? '').toString().isNotEmpty) {
          _displayName = match.first['name'].toString();
        }
      });
    }
  }

  Future<void> _showAddToContactDialog() async {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final nameCtrl = TextEditingController(
      text: (_displayName == widget.peerNumber || _displayName == 'IntraCom User') ? '' : _displayName,
    );
    final savedName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Theme.of(ctx).cardColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'Add to Contacts',
          style: TextStyle(color: isDark ? Colors.white : const Color(0xFF1C1C1E), fontWeight: FontWeight.bold),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              autofocus: true,
              style: TextStyle(color: isDark ? Colors.white : const Color(0xFF1C1C1E)),
              decoration: const InputDecoration(
                labelText: 'Contact Name',
                hintText: 'Enter name...',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Number: ${widget.peerNumber}',
                style: TextStyle(color: isDark ? Colors.white70 : Colors.black54, fontSize: 13),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: IosTheme.primaryGreen),
            onPressed: () {
              final n = nameCtrl.text.trim();
              if (n.isNotEmpty) Navigator.pop(ctx, n);
            },
            child: const Text('Save', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (savedName != null && savedName.isNotEmpty) {
      await ApiService.instance.addContact(
        name: savedName,
        number: widget.peerNumber,
        district: widget.peerDistrict.isNotEmpty ? widget.peerDistrict : 'IntraCom',
      );
      if (mounted) {
        setState(() {
          _isSavedContact = true;
          _displayName = savedName;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Added "$savedName" (${widget.peerNumber}) to Contacts!'),
            backgroundColor: IosTheme.primaryGreen,
          ),
        );
      }
    }
  }

  String _formatDetailedDate(dynamic timestamp) {
    if (timestamp == null) return '';
    try {
      final dt = DateTime.parse(timestamp.toString()).toLocal();
      final hour = dt.hour > 12 ? dt.hour - 12 : (dt.hour == 0 ? 12 : dt.hour);
      final period = dt.hour >= 12 ? 'PM' : 'AM';
      final min = dt.minute.toString().padLeft(2, '0');
      return '${dt.day}/${dt.month}/${dt.year} • $hour:$min $period';
    } catch (_) {
      return '';
    }
  }

  String _formatDuration(int seconds) {
    if (seconds <= 0) return 'Missed';
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return m > 0 ? '${m}m ${s}s' : '${s}s';
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final primaryText = isDark ? Colors.white : const Color(0xFF1C1C1E);
    final secondaryText = isDark ? Colors.white54 : const Color(0xFF8E8E93);
    final cardColor = Theme.of(context).cardColor;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Contact & Call Info'),
        centerTitle: true,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: cardColor,
              borderRadius: BorderRadius.circular(18),
            ),
            child: Column(
              children: [
                CircleAvatar(
                  radius: 36,
                  backgroundColor: IosTheme.primaryGreen.withValues(alpha: 0.18),
                  child: Text(
                    _displayName.isNotEmpty ? _displayName[0].toUpperCase() : '?',
                    style: const TextStyle(fontSize: 30, fontWeight: FontWeight.bold, color: IosTheme.primaryGreen),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  _displayName,
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: primaryText),
                ),
                const SizedBox(height: 4),
                Text(
                  widget.peerNumber,
                  style: const TextStyle(fontSize: 16, color: IosTheme.primaryGreen, fontWeight: FontWeight.w500),
                ),
                if (widget.peerDistrict.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(widget.peerDistrict, style: TextStyle(fontSize: 13, color: secondaryText)),
                ],
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: IosTheme.primaryGreen,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      icon: const Icon(CupertinoIcons.phone_fill, size: 18),
                      label: const Text('Audio'),
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => InCallScreen(
                              targetNumber: widget.peerNumber,
                              targetName: _displayName,
                              isVideo: false,
                            ),
                          ),
                        );
                      },
                    ),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: IosTheme.accentBlue,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      icon: const Icon(CupertinoIcons.video_camera_solid, size: 20),
                      label: const Text('Video'),
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => InCallScreen(
                              targetNumber: widget.peerNumber,
                              targetName: _displayName,
                              isVideo: true,
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: _isSavedContact
                      ? OutlinedButton.icon(
                          onPressed: null,
                          icon: const Icon(Icons.check_circle, color: IosTheme.primaryGreen),
                          label: const Text('Saved in Contacts', style: TextStyle(color: IosTheme.primaryGreen)),
                        )
                      : OutlinedButton.icon(
                          onPressed: _showAddToContactDialog,
                          icon: const Icon(CupertinoIcons.person_add, color: IosTheme.accentBlue),
                          label: const Text('Add to Contacts'),
                        ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          Text(
            'Call History (${_peerCalls.length})',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: secondaryText),
          ),
          const SizedBox(height: 8),
          Container(
            decoration: BoxDecoration(
              color: cardColor,
              borderRadius: BorderRadius.circular(14),
            ),
            child: _peerCalls.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(20),
                    child: Center(child: Text('No calls recorded', style: TextStyle(color: secondaryText))),
                  )
                : ListView.separated(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: _peerCalls.length,
                    separatorBuilder: (_, _) => Divider(height: 1, color: isDark ? Colors.white10 : const Color(0xFFE5E5EA)),
                    itemBuilder: (_, idx) {
                      final call = _peerCalls[idx];
                      final isOutgoing = call['is_outgoing'] == true;
                      final isMissed = (call['status'] ?? '').toString().toLowerCase() == 'missed';
                      final isVideo = (call['call_type'] ?? '').toString().toLowerCase() == 'video';
                      final duration = call['duration_seconds'] is int ? call['duration_seconds'] as int : 0;
                      return ListTile(
                        leading: Icon(
                          isOutgoing ? CupertinoIcons.arrow_up_right : CupertinoIcons.arrow_down_left,
                          color: isMissed ? Colors.redAccent : (isOutgoing ? IosTheme.accentBlue : IosTheme.primaryGreen),
                          size: 18,
                        ),
                        title: Row(
                          children: [
                            Text(
                              isOutgoing ? 'Outgoing' : (isMissed ? 'Missed' : 'Incoming'),
                              style: TextStyle(
                                color: isMissed ? Colors.redAccent : primaryText,
                                fontWeight: FontWeight.w600,
                                fontSize: 15,
                              ),
                            ),
                            const SizedBox(width: 6),
                            if (isVideo)
                              Icon(CupertinoIcons.video_camera_solid, size: 15, color: secondaryText),
                          ],
                        ),
                        subtitle: Text(_formatDetailedDate(call['started_at']), style: TextStyle(color: secondaryText, fontSize: 12)),
                        trailing: Text(
                          _formatDuration(duration),
                          style: TextStyle(color: isMissed ? Colors.redAccent : secondaryText, fontSize: 13),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
