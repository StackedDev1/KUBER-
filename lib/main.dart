import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

void main() {
  runApp(const KuberApp());
}

class KuberApp extends StatelessWidget {
  const KuberApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Kuber',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0F766E),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
      ),
      home: const KuberHomeScreen(),
    );
  }
}

class KuberHomeScreen extends StatefulWidget {
  const KuberHomeScreen({super.key});

  @override
  State<KuberHomeScreen> createState() => _KuberHomeScreenState();
}

class _KuberHomeScreenState extends State<KuberHomeScreen> {
  // Uses 10.0.2.2 for Android Emulator to reach host machine's localhost:3000
  String get baseUrl {
    if (kIsWeb) return 'http://localhost:3000/api';
    return 'https://ltd-island-origin-pcs.trycloudflare.com/api';
  }

  static const _methodChannel = MethodChannel('com.kuber.app/payment_bridge');
  static const _eventChannel = EventChannel('com.kuber.app/payment_events');
  StreamSubscription? _paymentSub;

  int _currentTab = 0;
  String _activeUserId =
      'u1'; // Switchable between Payer (u1) and Borrowers (u2, u3, u4) to test all flows!

  List<dynamic> _users = [];
  List<dynamic> _groups = [];
  List<dynamic> _expenses = [];
  List<dynamic> _notifications = [];
  bool _loading = true;
  bool _listenerEnabled = false;

  // Money Buddy AI State
  Map<String, dynamic>? _aiSummaryData;
  bool _aiLoading = false;
  final TextEditingController _aiQuestionController = TextEditingController();
  String? _aiChatAnswer;
  String? _aiChatError;
  bool _aiAsking = false;

  @override
  void initState() {
    super.initState();
    _initAndroidNotificationBridge();
    _fetchBootstrap();
    _fetchAiSummary();
  }

  @override
  void dispose() {
    _paymentSub?.cancel();
    _aiQuestionController.dispose();
    super.dispose();
  }

  Future<void> _initAndroidNotificationBridge() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final enabled = await _methodChannel
              .invokeMethod<bool>('isNotificationServiceEnabled') ??
          false;
      setState(() => _listenerEnabled = enabled);

      _paymentSub = _eventChannel.receiveBroadcastStream().listen((event) {
        if (event is Map) {
          final amount = (event['amount'] as num?)?.toDouble() ?? 0.0;
          final merchant = event['merchant']?.toString() ?? 'UPI Payment';
          if (amount > 0 && mounted) {
            _promptIsGroupPayment(amount: amount, title: merchant);
          }
        }
      });
    } catch (_) {
      // Safe fallback when running on desktop/web
    }
  }

  Future<void> _fetchBootstrap() async {
    setState(() => _loading = true);
    try {
      final res = await http.get(Uri.parse('$baseUrl/bootstrap'));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        setState(() {
          _users = data['users'] ?? [];
          _groups = data['groups'] ?? [];
          _expenses = data['expenses'] ?? [];
          _notifications = data['notifications'] ?? [];
        });
      }
    } catch (e) {
      _showSnack(
          'Could not reach backend at $baseUrl. Ensure Node server is running.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _fetchAiSummary() async {
    setState(() => _aiLoading = true);
    try {
      final res = await http.get(Uri.parse('$baseUrl/ai/summary'));
      if (res.statusCode == 200) {
        setState(() => _aiSummaryData = jsonDecode(res.body));
      }
    } catch (_) {
      // Local fallback if backend is unreachable
      setState(() {
        _aiSummaryData = {
          'totalSpent': 0,
          'categoryBreakdown': {},
          'topCategory': 'Unavailable',
          'topAmount': 0,
          'aiStatus': 'OFFLINE_ERROR',
          'warning':
              'Cannot reach server. Start the Node.js backend to load Money Buddy AI.',
          'aiSummary': 'Offline mode active.',
          'suggestions': ['Check your connection to the Kuber backend server.']
        };
      });
    } finally {
      if (mounted) setState(() => _aiLoading = false);
    }
  }

  Future<void> _askMoneyBuddy() async {
    final q = _aiQuestionController.text.trim();
    if (q.isEmpty) return;

    setState(() {
      _aiAsking = true;
      _aiChatError = null;
      _aiChatAnswer = null;
    });

    try {
      final res = await http.post(
        Uri.parse('$baseUrl/ai/ask'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'question': q}),
      );
      final data = jsonDecode(res.body);
      if (res.statusCode == 200) {
        setState(() => _aiChatAnswer = data['answer']);
      } else {
        setState(() {
          _aiChatError = data['message'] ?? 'AI is overloaded right now.';
          _aiChatAnswer = data['fallbackAnswer'];
        });
      }
    } catch (e) {
      setState(() {
        _aiChatError = 'AI request failed. Please check backend connection.';
      });
    } finally {
      if (mounted) setState(() => _aiAsking = false);
    }
  }

  // =========================================================
  // REQUIREMENT 1: Payment Notification -> "Was this a group payment?"
  // =========================================================
  void _promptIsGroupPayment({required double amount, required String title}) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.notifications_active,
            color: Color(0xFF0F766E), size: 36),
        title: const Text('Payment Detected'),
        content: Text(
          'You just paid ₹${amount.toStringAsFixed(0)} ($title). \n\n Was this a group payment?',
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              _showSnack('Logged as personal expense.');
            },
            child: const Text('No, Personal'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              _openGroupSplitSheet(initialAmount: amount, initialTitle: title);
            },
            child: const Text('Yes, Group Payment'),
          ),
        ],
      ),
    );
  }

  void _openGroupSplitSheet(
      {required double initialAmount, required String initialTitle}) {
    final titleCtrl = TextEditingController(text: initialTitle);
    final amountCtrl =
        TextEditingController(text: initialAmount.toStringAsFixed(0));
    String selectedCategory = 'Food & Dining';
    DateTime dueDate = DateTime.now().add(const Duration(days: 2));
    final otherUsers = _users.where((u) => u['id'] != _activeUserId).toList();
    final selectedMemberIds = otherUsers.map((u) => u['id'].toString()).toSet();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => Padding(
          padding: EdgeInsets.only(
            left: 20,
            right: 20,
            top: 20,
            bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Split Group Payment',
                    style:
                        TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                const SizedBox(height: 12),
                TextField(
                  controller: titleCtrl,
                  decoration: const InputDecoration(
                      labelText: 'Payment Title', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: amountCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                      labelText: 'Total Amount (₹)',
                      border: OutlineInputBorder()),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: selectedCategory,
                  decoration: const InputDecoration(
                      labelText: 'Category', border: OutlineInputBorder()),
                  items: [
                    'Food & Dining',
                    'Transport',
                    'Groceries',
                    'Utilities',
                    'Entertainment',
                    'General'
                  ]
                      .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                      .toList(),
                  onChanged: (v) => setSheetState(() => selectedCategory = v!),
                ),
                const SizedBox(height: 10),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Last Day of Repayment'),
                  subtitle:
                      Text(DateFormat('dd MMM yyyy, hh:mm a').format(dueDate)),
                  trailing: OutlinedButton(
                    onPressed: () async {
                      final picked = await showDatePicker(
                        context: ctx,
                        initialDate: dueDate,
                        firstDate: DateTime.now(),
                        lastDate: DateTime.now().add(const Duration(days: 60)),
                      );
                      if (picked != null) {
                        setSheetState(() {
                          dueDate = DateTime(
                              picked.year, picked.month, picked.day, 21, 0);
                        });
                      }
                    },
                    child: const Text('Change'),
                  ),
                ),
                const Text('Send Accept/Reject Notification To:',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                ...otherUsers.map((u) {
                  final uid = u['id'].toString();
                  return CheckboxListTile(
                    value: selectedMemberIds.contains(uid),
                    title: Text(u['name']),
                    onChanged: (checked) {
                      setSheetState(() {
                        if (checked == true) {
                          selectedMemberIds.add(uid);
                        } else {
                          selectedMemberIds.remove(uid);
                        }
                      });
                    },
                  );
                }),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    icon: const Icon(Icons.send),
                    label: const Text('Send Split Requests to Group'),
                    onPressed: () async {
                      if (selectedMemberIds.isEmpty) return;
                      Navigator.pop(ctx);
                      await http.post(
                        Uri.parse('$baseUrl/expenses/group'),
                        headers: {'Content-Type': 'application/json'},
                        body: jsonEncode({
                          'title': titleCtrl.text.trim(),
                          'category': selectedCategory,
                          'totalAmount':
                              double.tryParse(amountCtrl.text) ?? initialAmount,
                          'payerId': _activeUserId,
                          'groupId': 'g1',
                          'dueDate': dueDate.toIso8601String(),
                          'memberIds': selectedMemberIds.toList(),
                        }),
                      );
                      await _fetchBootstrap();
                      await _fetchAiSummary();
                      _showSnack(
                          'Accept/Reject share notifications sent to group members!');
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _respondToShare(String expenseId, String action) async {
    await http.post(
      Uri.parse('$baseUrl/expenses/$expenseId/respond'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'userId': _activeUserId, 'action': action}),
    );
    await _fetchBootstrap();
    _showSnack(action == 'ACCEPT'
        ? 'You accepted your share.'
        : 'You rejected this share.');
  }

  Future<void> _markSharePaid(String expenseId) async {
    await http.post(
      Uri.parse('$baseUrl/expenses/$expenseId/mark-paid'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'userId': _activeUserId}),
    );
    await _fetchBootstrap();
    _showSnack('Marked as Paid! Waiting for payer to click Payment Done.');
  }

  Future<void> _confirmPaymentDone(
      String expenseId, String borrowerId, bool confirmed) async {
    await http.post(
      Uri.parse('$baseUrl/expenses/$expenseId/confirm-payment'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'borrowerId': borrowerId, 'confirmed': confirmed}),
    );
    await _fetchBootstrap();
    _showSnack(
        confirmed ? 'Payment Done confirmed!' : 'Marked as not received.');
  }

  Future<void> _triggerReminderCheckNow() async {
    final res = await http.post(Uri.parse('$baseUrl/reminders/check-now'));
    if (res.statusCode == 200) {
      final data = jsonDecode(res.body);
      await _fetchBootstrap();
      _showSnack(
          'Reminder scan complete (${data['triggered']} new reminders sent).');
    }
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final userNotifications =
        _notifications.where((n) => n['userId'] == _activeUserId).toList();

    return Scaffold(
      appBar: AppBar(
        title:
            const Text('Kuber', style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          // Role Switcher so you can test Payer vs Borrower flows on one device!
          if (_users.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  value: _activeUserId,
                  icon: const Icon(Icons.person_outline),
                  items: _users
                      .map((u) => DropdownMenuItem<String>(
                            value: u['id'].toString(),
                            child: Text(u['name'].toString().split(' ').first,
                                style: const TextStyle(fontSize: 13)),
                          ))
                      .toList(),
                  onChanged: (val) {
                    if (val != null) setState(() => _activeUserId = val);
                  },
                ),
              ),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : IndexedStack(
              index: _currentTab,
              children: [
                _buildSplitsTab(),
                _buildNotificationsTab(userNotifications),
                _buildMoneyBuddyAiTab(),
              ],
            ),
      floatingActionButton: _currentTab == 0
          ? FloatingActionButton.extended(
              onPressed: () => _promptIsGroupPayment(
                  amount: 850, title: 'Zomato / UPI Payment'),
              icon: const Icon(Icons.notifications_active),
              label: const Text('Simulate Payment Alert'),
            )
          : null,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentTab,
        onDestinationSelected: (idx) {
          setState(() => _currentTab = idx);
          if (idx == 2) _fetchAiSummary();
        },
        destinations: [
          const NavigationDestination(
              icon: Icon(Icons.group_outlined),
              selectedIcon: Icon(Icons.group),
              label: 'Group Splits'),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: userNotifications.isNotEmpty,
              label: Text('${userNotifications.length}'),
              child: const Icon(Icons.notifications_outlined),
            ),
            label: 'Alerts & Reminders',
          ),
          const NavigationDestination(
              icon: Icon(Icons.auto_awesome_outlined),
              selectedIcon: Icon(Icons.auto_awesome),
              label: 'MONEY BUDDY AI'),
        ],
      ),
    );
  }

  // =========================================================
  // TAB 1: GROUP SPLITS & PAYMENT VERIFICATION
  // =========================================================
  Widget _buildSplitsTab() {
    return RefreshIndicator(
      onRefresh: _fetchBootstrap,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Android Notification Listener Status Banner
          Card(
            color:
                _listenerEnabled ? Colors.teal.shade50 : Colors.amber.shade50,
            child: ListTile(
              leading: Icon(
                _listenerEnabled
                    ? Icons.verified_user
                    : Icons.notification_important,
                color: _listenerEnabled ? Colors.teal : Colors.amber.shade800,
              ),
              title: Text(
                _listenerEnabled
                    ? 'Auto Payment Notification Reader: ON'
                    : 'Enable Payment Notification Access',
                style:
                    const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
              ),
              subtitle: const Text(
                'Reads GPay/PhonePe/Paytm alerts and asks if it was a group payment.',
                style: TextStyle(fontSize: 12),
              ),
              trailing: TextButton(
                onPressed: () async {
                  if (!kIsWeb &&
                      defaultTargetPlatform == TargetPlatform.android) {
                    await _methodChannel
                        .invokeMethod('openNotificationAccessSettings');
                    _initAndroidNotificationBridge();
                  } else {
                    _promptIsGroupPayment(
                        amount: 600, title: 'Demo UPI Payment');
                  }
                },
                child: Text(_listenerEnabled ? 'Settings' : 'Enable'),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Active Group Payments',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              TextButton.icon(
                onPressed: _triggerReminderCheckNow,
                icon: const Icon(Icons.alarm, size: 18),
                label: const Text('Run 12h/Due Check'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ..._expenses.map((exp) => _buildExpenseCard(exp)),
          const SizedBox(height: 70),
        ],
      ),
    );
  }

  Widget _buildExpenseCard(Map<String, dynamic> exp) {
    final isPayer = exp['payerId'] == _activeUserId;
    final dueDate = DateTime.tryParse(exp['dueDate'] ?? '') ?? DateTime.now();
    final shares = (exp['shares'] as List<dynamic>? ?? []);

    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(exp['title'],
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.bold)),
                ),
                Chip(
                  label: Text('₹${exp['totalAmount']}',
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  backgroundColor: Colors.teal.shade50,
                ),
              ],
            ),
            Text(
              'Category: ${exp['category']}  •  Due: ${DateFormat('dd MMM, hh:mm a').format(dueDate)}',
              style: TextStyle(color: Colors.grey.shade700, fontSize: 12),
            ),
            const Divider(height: 20),
            ...shares.map((s) {
              final status = s['status'].toString();
              final isMyShare = s['userId'] == _activeUserId;

              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${s['userName']} — ₹${s['amount']}',
                              style:
                                  const TextStyle(fontWeight: FontWeight.w600)),
                          Text(_statusLabel(status),
                              style: TextStyle(
                                  fontSize: 12, color: _statusColor(status))),
                        ],
                      ),
                    ),
                    // Borrower Actions: Accept / Reject Share
                    if (isMyShare && status == 'PENDING_ACCEPT') ...[
                      OutlinedButton(
                        onPressed: () => _respondToShare(exp['id'], 'REJECT'),
                        child: const Text('Reject'),
                      ),
                      const SizedBox(width: 6),
                      FilledButton(
                        onPressed: () => _respondToShare(exp['id'], 'ACCEPT'),
                        child: const Text('Accept'),
                      ),
                    ],
                    // Borrower Action: Click "Paid" button
                    if (isMyShare && status == 'ACCEPTED')
                      FilledButton.icon(
                        icon: const Icon(Icons.payment, size: 16),
                        label: const Text('Paid'),
                        onPressed: () => _markSharePaid(exp['id']),
                      ),
                    // Payer Action: Confirm "Payment Done" after borrower clicks Paid
                    if (isPayer && status == 'PAID_CLAIMED') ...[
                      TextButton(
                        onPressed: () =>
                            _confirmPaymentDone(exp['id'], s['userId'], false),
                        child: const Text('Not Yet'),
                      ),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                            backgroundColor: Colors.green.shade700),
                        icon: const Icon(Icons.check_circle, size: 16),
                        label: const Text('Payment Done'),
                        onPressed: () =>
                            _confirmPaymentDone(exp['id'], s['userId'], true),
                      ),
                    ],
                  ],
                ),
              );
            }),
          ],
        ),
      ),
    );
  }

  String _statusLabel(String status) {
    switch (status) {
      case 'PENDING_ACCEPT':
        return 'Waiting to accept/reject share';
      case 'ACCEPTED':
        return 'Share accepted • Repayment pending';
      case 'REJECTED':
        return 'Share rejected by member';
      case 'PAID_CLAIMED':
        return 'Borrower clicked Paid • Awaiting payer confirmation';
      case 'CONFIRMED':
        return 'Settled • Payer clicked Payment Done';
      default:
        return status;
    }
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'CONFIRMED':
        return Colors.green.shade700;
      case 'PAID_CLAIMED':
        return Colors.orange.shade800;
      case 'REJECTED':
        return Colors.red.shade700;
      default:
        return Colors.blueGrey;
    }
  }

  // =========================================================
  // TAB 2: IN-APP NOTIFICATIONS & REPAYMENT REMINDERS
  // =========================================================
  Widget _buildNotificationsTab(List<dynamic> items) {
    if (items.isEmpty) {
      return const Center(child: Text('No notifications for this user yet.'));
    }
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: items.length,
      itemBuilder: (ctx, i) {
        final n = items[i];
        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          child: ListTile(
            leading: Icon(
              n['type'].toString().startsWith('REMINDER')
                  ? Icons.alarm_on
                  : Icons.notifications_active,
              color: const Color(0xFF0F766E),
            ),
            title: Text(n['title'],
                style: const TextStyle(fontWeight: FontWeight.bold)),
            subtitle: Text(n['body']),
          ),
        );
      },
    );
  }

  // =========================================================
  // TAB 3: MONEY BUDDY AI (Summary, Categories, Max Spend, Q&A + Fallback)
  // =========================================================
  Widget _buildMoneyBuddyAiTab() {
    final data = _aiSummaryData;
    final rawBreakdown = data?['categoryBreakdown'];
    final Map<String, dynamic> breakdown =
        rawBreakdown is Map ? Map<String, dynamic>.from(rawBreakdown) : {};
    final suggestions = (data?['suggestions'] as List<dynamic>?) ?? [];
    final warning = data?['warning']?.toString();

    return RefreshIndicator(
      onRefresh: _fetchAiSummary,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (warning != null && warning.isNotEmpty)
            Container(
              padding: const EdgeInsets.all(12),
              margin: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(
                color: Colors.amber.shade100,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.amber.shade700),
              ),
              child: Row(
                children: [
                  Icon(Icons.warning_amber_rounded,
                      color: Colors.amber.shade900),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      warning,
                      style: TextStyle(
                          color: Colors.amber.shade900,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500),
                    ),
                  ),
                ],
              ),
            ),

          if (_aiLoading)
            const Center(
                child: Padding(
                    padding: EdgeInsets.all(24),
                    child: CircularProgressIndicator()))
          else if (data != null) ...[
            // Total Spent & Max Category Highlight Cards
            Row(
              children: [
                Expanded(
                  child: Card(
                    color: const Color(0xFF0F766E),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('TOTAL SPENT',
                              style: TextStyle(
                                  color: Colors.white70, fontSize: 11)),
                          const SizedBox(height: 6),
                          Text(
                            '₹${data['totalSpent']}',
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: 22,
                                fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Card(
                    color: Colors.deepOrange.shade50,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('MAX SPEND CATEGORY',
                              style: TextStyle(
                                  color: Colors.deepOrange.shade800,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold)),
                          const SizedBox(height: 6),
                          Text(
                            '${data['topCategory']} (₹${data['topAmount']})',
                            style: TextStyle(
                                color: Colors.deepOrange.shade900,
                                fontSize: 16,
                                fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // AI Spending Summary
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.auto_awesome,
                            color: Color(0xFF0F766E), size: 20),
                        SizedBox(width: 8),
                        Text('AI Spending Summary',
                            style: TextStyle(
                                fontSize: 16, fontWeight: FontWeight.bold)),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(data['aiSummary'] ?? ''),
                    const Divider(height: 20),
                    const Text('Category Breakdown',
                        style: TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 6),
                    ...breakdown.entries.map((e) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(e.key),
                              Text('₹${e.value}',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold)),
                            ],
                          ),
                        )),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),

            // Smart Suggestions
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.lightbulb_outline,
                            color: Colors.amber, size: 22),
                        SizedBox(width: 8),
                        Text('Smart Spending Suggestions',
                            style: TextStyle(
                                fontSize: 16, fontWeight: FontWeight.bold)),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ...suggestions.map((s) => Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('• ',
                                  style:
                                      TextStyle(fontWeight: FontWeight.bold)),
                              Expanded(child: Text(s.toString())),
                            ],
                          ),
                        )),
                  ],
                ),
              ),
            ),
          ],

          const SizedBox(height: 16),

          // Ask Money Buddy AI Q&A Box
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Ask Money Buddy AI',
                      style:
                          TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 4),
                  const Text(
                      'Ask anything about your spending, pending splits, or budget.',
                      style: TextStyle(fontSize: 12, color: Colors.grey)),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _aiQuestionController,
                          decoration: const InputDecoration(
                            hintText: 'e.g., How much did I spend on food?',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          onSubmitted: (_) => _askMoneyBuddy(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _aiAsking ? null : _askMoneyBuddy,
                        child: _aiAsking
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white))
                            : const Text('Ask'),
                      ),
                    ],
                  ),
                  if (_aiChatError != null) ...[
                    const SizedBox(height: 10),
                    Text(_aiChatError!,
                        style: TextStyle(
                            color: Colors.red.shade700,
                            fontWeight: FontWeight.w600,
                            fontSize: 13)),
                  ],
                  if (_aiChatAnswer != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.teal.shade50,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(_aiChatAnswer!),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
