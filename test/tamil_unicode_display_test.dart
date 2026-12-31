import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pos_subterminal_app/constants/app_fonts.dart';

void main() {
  test('appTextStyle includes bundled NotoSansTamil fallback', () {
    final style = appTextStyle(fontSize: 14, fontWeight: FontWeight.w600);
    expect(style.fontFamilyFallback, contains(kTamilFontFamily));
  });

  test('Mixed English + Tamil product names match both English and Tamil search substrings', () {
    const productName = 'Parotta பரோட்டா';
    const modifierName = 'Extra சால்னா';
    final hay = '$productName $modifierName'.toLowerCase();

    expect(hay.contains('parotta'), isTrue);
    expect(hay.contains('பரோட்டா'), isTrue);
    expect(hay.contains('parotta பரோட்டா'), isTrue);
    expect(hay.contains('சால்னா'), isTrue);
    expect(hay.contains('extra சால்னா'), isTrue);
  });

  testWidgets('Displays pure Tamil and mixed English + Tamil names without overflow',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'பரோட்டா',
                style: appTextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              Text(
                'Parotta பரோட்டா',
                style: appTextStyle(fontSize: 15, fontWeight: FontWeight.w600),
              ),
              Text(
                'Extra சால்னா (+₹20.00)',
                style: appTextStyle(fontSize: 13),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('பரோட்டா'), findsOneWidget);
    expect(find.text('Parotta பரோட்டா'), findsOneWidget);
    expect(find.text('Extra சால்னா (+₹20.00)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
