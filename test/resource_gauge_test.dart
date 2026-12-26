import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pterodactyl_mobile/widgets/resource_gauge.dart';

void main() {
  Future<void> pumpGauge(WidgetTester tester, double value) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: ResourceGauge(label: 'CPU', value: value, valueLabel: 'usage')),
    ));
    await tester.pump();
  }

  double? bar(WidgetTester tester) =>
      tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value;

  testWidgets('a value over 1 draws a full bar, never past it', (tester) async {
    // e.g. 250% CPU on a server with a 100% limit (multi-core).
    await pumpGauge(tester, 2.5);
    expect(bar(tester), 1.0);
  });

  testWidgets('a large CPU reading wraps on a small phone', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 288,
          child: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(2)),
            child: ResourceGauge(label: 'CPU', value: 0.9, valueLabel: '365.2% / 400%'),
          ),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a negative value draws an empty bar', (tester) async {
    // e.g. a negative limit from a broken panel response.
    await pumpGauge(tester, -0.5);
    expect(bar(tester), 0.0);
  });

  testWidgets('NaN and infinity draw an empty bar', (tester) async {
    await pumpGauge(tester, double.nan);
    expect(bar(tester), 0.0);
    await pumpGauge(tester, double.infinity);
    expect(bar(tester), 0.0);
  });

  testWidgets('0 and 1 stay put', (tester) async {
    await pumpGauge(tester, 0.0);
    expect(bar(tester), 0.0);
    await pumpGauge(tester, 1.0);
    expect(bar(tester), 1.0);
  });
}
