import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceplatform_app/widgets/vp_fit_column.dart';

void main() {
  const plain = Key('plain'), gives = Key('gives'), last = Key('last');

  /// 50 of plain, 100 down to 40 that gives, 20 down to 10 that fills, 30.
  Future<void> show(WidgetTester tester, double height) => tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SizedBox(
          width: 200,
          height: height,
          child: const VpFitPage(
            children: [
              SizedBox(key: plain, width: 80, height: 50),
              VpFit(
                least: 40,
                most: 100,
                child: SizedBox(key: gives, width: 60),
              ),
              VpFit.gap(20, least: 10, fill: true),
              SizedBox(key: last, width: 80, height: 30),
            ],
          ),
        ),
      ),
    ),
  );

  double height(WidgetTester t, Key k) => t.getSize(find.byKey(k)).height;
  double end(WidgetTester t) =>
      t.getRect(find.byKey(last)).bottom -
      t.getRect(find.byType(VpFitPage)).top;
  double scroll(WidgetTester t) => t
      .state<ScrollableState>(find.byType(Scrollable))
      .position
      .maxScrollExtent;

  testWidgets('room to spare: as drawn, and the filler takes the rest', (
    tester,
  ) async {
    await show(tester, 400);
    expect(height(tester, gives), 100);
    expect(end(tester), 400);
    expect(scroll(tester), 0);
    // Centred, as a Column's children are.
    expect(tester.getCenter(find.byKey(plain)).dx, 400);
  });

  testWidgets('too little: each gives its share, and nothing scrolls', (
    tester,
  ) async {
    // 200 as drawn, 130 at the least: half way.
    await show(tester, 165);
    expect(height(tester, gives), 70);
    expect(height(tester, plain), 50);
    expect(end(tester), 165);
    expect(scroll(tester), 0);
  });

  testWidgets('less than the least: it scrolls', (tester) async {
    await show(tester, 100);
    expect(height(tester, gives), 40);
    expect(scroll(tester), 30);
  });
}
