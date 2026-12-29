import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/core/api_client.dart';
import 'package:focusflow_mobile/core/api_exception.dart';
import 'package:focusflow_mobile/data/chat_repository.dart';
import 'package:focusflow_mobile/models/chat_message.dart';
import 'package:focusflow_mobile/providers/chat_provider.dart';
import 'package:focusflow_mobile/providers/providers.dart';
import 'package:focusflow_mobile/providers/tasks_provider.dart';

import 'support/fake_server.dart';

class _Recorder implements ApiClient {
  Duration? patience;

  @override
  Future<dynamic> postJson(
    String path, {
    Object? body,
    bool skipAuth = false,
    String? idempotencyKey,
    Duration? patience,
    bool password = false,
  }) async {
    this.patience = patience;
    return <String, dynamic>{'message': 'Done'};
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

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

  test('what it did shows in the lists too when its answer was lost', () async {
    app.watch(tasksControllerProvider);
    await until(() => app.read(tasksControllerProvider).hasValue, 'the tasks');
    final void Function() release = server.hold('/chat');
    final Future<void> sent = chat().send('Add a task: Buy milk');
    await until(() => server.asked.last == 'POST /chat', 'the question');
    server.cut.add('/chat');
    release();
    await sent;
    expect(app.read(chatControllerProvider).last.failed, isTrue);
    // Or it would be asked for a second time, and made a second time.
    await until(() => app.read(tasksControllerProvider).valueOrNull?.length == 1, 'the task');
  });

  test('it is given more time than the server takes to give up', () async {
    final _Recorder api = _Recorder();
    await ChatRepository(api).send(message: 'Plan my day', history: const <ChatMessage>[]);
    // The proxy in front of the server ends a request after 100 seconds.
    expect(api.patience, greaterThan(const Duration(seconds: 100)));
  });

  test('and no more than that', () async {
    server.hold('/chat');
    await expectLater(
      app.read(apiClientProvider).postJson(
            '/chat',
            body: <String, dynamic>{'message': 'Plan my day'},
            patience: const Duration(milliseconds: 50),
          ),
      throwsA(isA<ApiException>().having((ApiException e) => e.hadResponse, 'hadResponse', isFalse)),
    );
  }, timeout: const Timeout(Duration(seconds: 10))); // any other request gives up after 20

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
