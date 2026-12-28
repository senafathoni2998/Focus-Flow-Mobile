import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/providers/chat_provider.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';

import 'support/fake_server.dart';

/// Talking to the assistant. What the next account gets to see of it is in
/// sign_out_test.dart.
void main() {
  late FakeServer server;
  late App app;

  setUp(() async {
    server = await FakeServer.start();
    app = await App.open(server, await emptyDisk());
  });

  ChatController chat() => app.read(chatControllerProvider.notifier);
  List<String> said() => <String>[for (final m in app.read(chatControllerProvider)) m.content];

  test('what it did shows in the lists, and it can be asked again', () async {
    app.watch(tasksControllerProvider);
    await chat().send('Add a task: Buy milk');
    expect(said(), <String>['Add a task: Buy milk', 'Added it.']);
    expect(chat().isSending, isFalse);
    await until(() => app.read(tasksControllerProvider).valueOrNull?.length == 1, 'the task');
  });

  test('without an answer the question stays, marked as failed', () async {
    server.reachable = false;
    await chat().send('Plan my day');
    expect(said().first, 'Plan my day');
    expect(app.read(chatControllerProvider).last.failed, isTrue);
    expect(chat().isSending, isFalse);
  });

  test('cleared while it is still thinking, it stays clear', () async {
    final void Function() release = server.hold('/chat');
    final Future<void> sent = chat().send('Plan my day');
    await until(() => server.asked.last == 'POST /chat', 'the question');
    chat().clear();
    release();
    await sent;
    expect(said(), isEmpty);
    expect(chat().isSending, isFalse);
  });
}
