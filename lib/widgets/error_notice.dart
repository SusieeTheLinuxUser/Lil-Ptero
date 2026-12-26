import 'package:flutter/material.dart';

/// Displays an inline error message with an icon and semantic "Error" prefix
/// so colour is never the only sign of a failure.
class ErrorNotice extends StatelessWidget {
  final String message;
  final bool liveRegion;

  const ErrorNotice(this.message, {super.key, this.liveRegion = false});

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.error;
    return Semantics(
      liveRegion: liveRegion,
      child: MergeSemantics(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              label: 'Error',
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(Icons.error_outline, color: color, size: 20),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(message, style: TextStyle(color: color)),
            ),
          ],
        ),
      ),
    );
  }
}
