import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/widgets/common.dart';

/// A title is one line of text, which is to be seen whole all the same.
void main() {
  final TextEditingController text = TextEditingController();
  setUp(text.clear);
  tearDownAll(text.dispose);

  Future<void> show(WidgetTester tester, {VoidCallback? onDone}) => tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 300,
              child: LineField(
                controller: text,
                decoration: const InputDecoration(labelText: 'Title'),
                onEditingComplete: onDone,
              ),
            ),
          ),
        ),
      ));

  double height(WidgetTester tester) => tester.getSize(find.byType(TextField)).height;

  testWidgets('grows with what is typed', (WidgetTester tester) async {
    await show(tester);
    await tester.enterText(find.byType(TextField), 'Short');
    await tester.pump();
    final double one = height(tester);
    await tester.enterText(find.byType(TextField),
        'Send the quarterly figures to the accountant and ask about the rest');
    await tester.pump();
    expect(height(tester), greaterThan(one * 1.5));
  });

  testWidgets('has no line breaks in it', (WidgetTester tester) async {
    await show(tester);
    await tester.enterText(find.byType(TextField), 'Buy milk\nand bread');
    expect(text.text, 'Buy milk and bread');
  });

  testWidgets('is finished with the key that would start a new line', (WidgetTester tester) async {
    int done = 0;
    await show(tester, onDone: () => done++);
    await tester.showKeyboard(find.byType(TextField));
    expect(tester.testTextInput.setClientArgs!['inputAction'], 'TextInputAction.done');
    expect((tester.testTextInput.setClientArgs!['inputType'] as Map<String, dynamic>)['name'],
        'TextInputType.text');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    expect(done, 1);
  });
}
