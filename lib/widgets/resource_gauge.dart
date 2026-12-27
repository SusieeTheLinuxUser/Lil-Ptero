import 'package:flutter/material.dart';

class ResourceGauge extends StatelessWidget {
  final String label;
  final double value; // 0..1
  final String valueLabel;

  const ResourceGauge({super.key, required this.label, required this.value, required this.valueLabel});

  @override
  Widget build(BuildContext context) {
    final clamped = value.isFinite ? value.clamp(0.0, 1.0) : 0.0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      // One node that reads as "CPU 42.0%" instead of a bare number for the
      // bar and two loose texts.
      child: Semantics(
        label: '$label $valueLabel',
        child: ExcludeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 8,
                children: [Text(label), Text(valueLabel)],
              ),
              const SizedBox(height: 4),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(value: clamped, minHeight: 8),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
