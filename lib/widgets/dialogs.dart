import 'package:flutter/material.dart';

/// Closes the dialog that [context] belongs to, once. Two taps landing in the
/// same frame on a dialog button would otherwise pop it twice: the dialog,
/// and then the screen that was behind it.
void closeDialog<T>(BuildContext context, [T? result]) {
  if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.of(context).pop(result);
}
