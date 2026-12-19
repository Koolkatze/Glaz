import 'package:flutter/material.dart';

import '../services/services.dart';
import '../theme.dart';

/// Mirilla's part of its page in the Menu tab: start and stop capturing
/// the phone's screen for the glasses (services/mirilla.dart).
class MirillaControls extends StatelessWidget {
  const MirillaControls({super.key});

  @override
  Widget build(BuildContext context) {
    final mirror = Services.instance.mirilla;
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: mirror,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 24, 4, 8),
            child: Text('The phone\'s screen', style: text.titleMedium),
          ),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    mirror.capturing
                        ? 'Capturing: ${mirror.fps} frames a second taken '
                              'by the glasses'
                        : mirror.state == 'off'
                        ? 'Not capturing'
                        : mirror.state,
                    style: text.bodyMedium,
                  ),
                  const SizedBox(height: 12),
                  if (mirror.capturing)
                    OutlinedButton.icon(
                      onPressed: () => mirror.stop(),
                      icon: const Icon(Icons.stop),
                      label: const Text('Stop'),
                    )
                  else
                    FilledButton.icon(
                      onPressed: () => mirror.start(),
                      icon: const Icon(Icons.cast),
                      label: const Text('Start'),
                    ),
                  const SizedBox(height: 12),
                  Text(
                    'Android asks before each capture. Then open YouTube '
                    'or any app, in full screen and landscape: what the '
                    'phone shows goes to Apps > Mirilla on the glasses. The '
                    'sound stays on the phone or its headphones.',
                    style: text.bodySmall?.copyWith(color: FrameColors.grey),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
