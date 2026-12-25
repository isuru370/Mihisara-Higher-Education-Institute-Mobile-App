import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'offline_service.dart';

/// Offline payments: internet, the copy on this phone, the payments not
/// sent yet, and this phone's name for offline receipts (PH1).
class OfflineStatusPage extends StatefulWidget {
  const OfflineStatusPage({super.key});

  @override
  State<OfflineStatusPage> createState() => _OfflineStatusPageState();
}

class _OfflineStatusPageState extends State<OfflineStatusPage> {
  final _code = TextEditingController();
  bool _saving = false;
  bool _checking = false;
  String? _error;

  OfflineService get _service => OfflineService.instance;

  @override
  void initState() {
    super.initState();
    _code.text = _service.deviceCode ?? '';
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _saveName() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final code = await _service.registerDevice(_code.text);
      if (!mounted) return;
      _code.text = code;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(backgroundColor: Colors.green, content: Text('This phone is $code. Offline receipts: $code-000001, ...')),
      );
    } catch (e) {
      setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _checkNow() async {
    setState(() => _checking = true);
    await _service.check();
    if (mounted) setState(() => _checking = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Offline mode')),
      body: AnimatedBuilder(
        animation: Listenable.merge([_service.online, _service.pending, _service.problems, _service.info]),
        builder: (context, _) {
          final online = _service.online.value;
          final info = _service.info.value;
          final pending = _service.pending.value;
          final problems = _service.problems.value;

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _tile(
                icon: online == false ? Icons.wifi_off_rounded : Icons.wifi_rounded,
                color: online == false ? Colors.red : Colors.green,
                title: online == false ? 'No internet' : (online == true ? 'Online' : 'Checking...'),
                subtitle: online == false
                    ? 'Payments and attendance are saved on this phone and sent by themselves when the internet is back.'
                    : 'Payments and attendance go to the server at once.',
              ),
              _tile(
                icon: Icons.inventory_2_outlined,
                color: info.savedAt == null ? Colors.orange : Colors.blue,
                title: info.savedAt == null
                    ? 'No offline copy yet'
                    : 'Offline copy: ${info.students} students',
                subtitle: info.savedAt == null
                    ? 'It is downloaded when the phone is online (after login).'
                    : 'Updated ${DateFormat('d MMM, h:mm a').format(info.savedAt!)}',
              ),
              _tile(
                icon: Icons.outbox_rounded,
                color: pending > 0 ? Colors.orange : Colors.green,
                title: pending > 0 ? '$pending payment / attendance item${pending == 1 ? '' : 's'} not sent yet' : 'Everything is sent',
                subtitle: pending > 0
                    ? 'Do not uninstall the app or clear its data until they are sent.'
                    : null,
              ),
              if (problems > 0)
                _tile(
                  icon: Icons.report_problem_outlined,
                  color: Colors.deepOrange,
                  title: '$problems sync problem${problems == 1 ? '' : 's'}',
                  subtitle: 'Taken without internet but not saved (for example the month was paid on another phone '
                      'or computer). The admin fixes them on the web: Payment Sync Problems.',
                ),
              if (pending > 0) ...[
                const SizedBox(height: 8),
                const Text('Waiting to be sent (in this order)', style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                for (final item in _service.pendingItems())
                  Card(
                    margin: const EdgeInsets.symmetric(vertical: 3),
                    child: ListTile(
                      dense: true,
                      leading: Icon(_icon(item['type']!), color: Colors.orange.shade800),
                      title: Text(item['title']!, style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text([item['type'], item['subtitle'], item['at']].where((t) => (t ?? '').isNotEmpty).join(' · ')),
                    ),
                  ),
              ],
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _checking ? null : _checkNow,
                icon: _checking
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.sync_rounded),
                label: const Text('Check and send now'),
              ),
              const Divider(height: 32),
              const Text('Name of this phone', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              const Text(
                'Receipts printed without internet start with this name, for example PH1-000045. '
                'Every phone and computer needs its own name.',
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _code,
                textCapitalization: TextCapitalization.characters,
                maxLength: 12,
                decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'PH1'),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(_error!, style: const TextStyle(color: Colors.red, fontWeight: FontWeight.w600)),
                ),
              FilledButton(
                onPressed: _saving ? null : _saveName,
                child: _saving
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Text('Save the name'),
              ),
            ],
          );
        },
      ),
    );
  }

  IconData _icon(String type) {
    switch (type) {
      case 'Registration':
        return Icons.person_add_alt_1_rounded;
      case 'Add to class':
        return Icons.class_rounded;
      case 'Attendance':
        return Icons.fact_check_outlined;
      default:
        return Icons.payments_outlined;
    }
  }

  Widget _tile({required IconData icon, required Color color, required String title, String? subtitle}) {
    return Card(
      child: ListTile(
        leading: Icon(icon, color: color, size: 30),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: subtitle == null ? null : Text(subtitle),
      ),
    );
  }
}
