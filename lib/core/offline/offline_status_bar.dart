import 'package:flutter/material.dart';

import 'offline_service.dart';

/// A thin bar on top of every screen while there is no internet, or
/// while payments taken offline are not sent yet. Tap: the offline page.
class OfflineStatusBar extends StatelessWidget {
  final Widget child;
  final GlobalKey<NavigatorState> navigatorKey;

  const OfflineStatusBar({super.key, required this.child, required this.navigatorKey});

  @override
  Widget build(BuildContext context) {
    final service = OfflineService.instance;

    return AnimatedBuilder(
      animation: Listenable.merge([service.online, service.pending, service.problems]),
      builder: (context, _) {
        final offline = service.isOffline;
        final pending = service.pending.value;
        final problems = service.problems.value;

        String? text;
        Color color = const Color(0xFFDC2626);
        if (offline) {
          text = 'No internet: payments and attendance are saved on this phone'
              '${pending > 0 ? ' · $pending not sent yet' : ''}';
        } else if (pending > 0) {
          color = const Color(0xFFD97706);
          text = 'Sending $pending item${pending == 1 ? '' : 's'} taken without internet...';
        } else if (problems > 0) {
          color = const Color(0xFFB45309);
          text = '$problems offline item${problems == 1 ? '' : 's'} need the admin (web: Payment Sync Problems)';
        }

        if (text == null) return child;

        return Column(
          children: [
            Material(
              color: color,
              child: SafeArea(
                bottom: false,
                child: InkWell(
                  onTap: () => navigatorKey.currentState?.pushNamed('/offline-status'),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    child: Row(
                      children: [
                        Icon(offline ? Icons.wifi_off_rounded : Icons.sync_rounded, color: Colors.white, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            text,
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 13),
                          ),
                        ),
                        const Icon(Icons.chevron_right_rounded, color: Colors.white, size: 18),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: MediaQuery.removePadding(context: context, removeTop: true, child: child),
            ),
          ],
        );
      },
    );
  }
}
