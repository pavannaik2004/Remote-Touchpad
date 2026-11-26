import 'package:flutter/material.dart';

import '../models/tab_model.dart';
import '../theme.dart';

/// The ▦ overview: every open tab as a card (tap to switch, × to close), a
/// "New tab" card while any kind is still unopened, and "Close all".
///
/// `HomeShell` builds this *in place of* the active tab body, so the body is
/// disposed while the overview is up. [onClose] returns to the active tab.
class TabOverview extends StatelessWidget {
  const TabOverview({super.key, required this.tabs, required this.onClose});

  final TabsController tabs;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: ListenableBuilder(
          listenable: tabs,
          builder: (context, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Header(onClose: onClose),
              Expanded(
                child: GridView.extent(
                  maxCrossAxisExtent: 200,
                  childAspectRatio: 1.25,
                  padding: const EdgeInsets.all(16),
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  children: [
                    for (final kind in tabs.tabs)
                      _TabCard(
                        kind: kind,
                        active: kind == tabs.active,
                        onTap: () {
                          tabs.select(kind);
                          onClose();
                        },
                        onClose: () => tabs.close(kind),
                      ),
                    if (tabs.available.isNotEmpty)
                      _NewTabCard(onTap: () => _pickNewTab(context)),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Center(
                  child: TextButton(
                    key: const ValueKey('tab-close-all'),
                    onPressed: () {
                      tabs.closeAll();
                      onClose();
                    },
                    child: const Text(
                      'Close all',
                      style: TextStyle(color: Colors.redAccent),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _pickNewTab(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      // Scrolls: a sheet is capped at ~9/16 of the screen, and the list of
      // kinds outgrows that on a phone in landscape.
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(24, 20, 24, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'New tab',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
              for (final kind in tabs.available)
                ListTile(
                  leading: Icon(kind.icon, color: Colors.white70),
                  title: Text(
                    kind.label,
                    style: const TextStyle(color: Colors.white),
                  ),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    tabs.open(kind);
                    onClose();
                  },
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.onClose});
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
      child: Row(
        children: [
          const Text(
            'Tabs',
            style: TextStyle(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w500,
            ),
          ),
          const Spacer(),
          IconButton(
            icon: const Icon(Icons.close, color: Colors.white70),
            tooltip: 'Back to tab',
            onPressed: onClose,
          ),
        ],
      ),
    );
  }
}

class _TabCard extends StatelessWidget {
  const _TabCard({
    required this.kind,
    required this.active,
    required this.onTap,
    required this.onClose,
  });

  final TabKind kind;
  final bool active;
  final VoidCallback onTap;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Material(
      key: ValueKey('tab-card-${kind.name}'),
      color: AppTheme.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: active ? Colors.blue : AppTheme.divider,
          width: active ? 1.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Stack(
          children: [
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    kind.icon,
                    size: 32,
                    color: active ? Colors.blue : Colors.white70,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    kind.label,
                    style: TextStyle(
                      color: active ? Colors.white : Colors.white70,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              top: 0,
              right: 0,
              child: IconButton(
                key: ValueKey('tab-close-${kind.name}'),
                icon: const Icon(Icons.close, size: 18, color: Colors.white54),
                tooltip: 'Close ${kind.label}',
                onPressed: onClose,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NewTabCard extends StatelessWidget {
  const _NewTabCard({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      key: const ValueKey('tab-new'),
      color: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppTheme.divider),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.add, size: 32, color: Colors.white54),
              SizedBox(height: 8),
              Text(
                'New tab',
                style: TextStyle(color: Colors.white54, fontSize: 13),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
