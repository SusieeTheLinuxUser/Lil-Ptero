import 'package:flutter/material.dart';

/// Closes the dialog that [context] belongs to, once. Two taps landing in the
/// same frame on a dialog button would otherwise pop it twice: the dialog,
/// and then the screen that was behind it.
void closeDialog<T>(BuildContext context, [T? result]) {
  if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.of(context).pop(result);
}

/// Builds a scrollable [AlertDialog]. When the height above the keyboard is
/// very short (such as landscape with the keyboard open), the action buttons
/// scroll with the content so text fields and errors are never crushed.
AlertDialog appAlertDialog({
  required BuildContext context,
  required Widget title,
  required Widget content,
  required List<Widget> actions,
}) {
  final media = MediaQuery.of(context);
  final availableHeight = media.size.height - media.viewInsets.bottom;
  if (availableHeight < 400) {
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
      titlePadding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
      contentPadding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
      title: title,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          content,
          const SizedBox(height: 16),
          OverflowBar(
            alignment: MainAxisAlignment.end,
            spacing: 8,
            overflowAlignment: OverflowBarAlignment.end,
            children: actions,
          ),
        ],
      ),
    );
  }
  return AlertDialog(
    scrollable: true,
    title: title,
    content: content,
    actions: actions,
  );
}
