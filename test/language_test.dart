import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:focusflow_mobile/app.dart';
import 'package:focusflow_mobile/core/date_format.dart';
import 'package:focusflow_mobile/core/home_widget.dart';
import 'package:focusflow_mobile/core/l10n.dart';
import 'package:focusflow_mobile/core/material_indonesian.dart';
import 'package:focusflow_mobile/core/offline/queue_op.dart';
import 'package:focusflow_mobile/core/quick_add.dart';
import 'package:focusflow_mobile/core/recurrence.dart';
import 'package:focusflow_mobile/core/review.dart';
import 'package:focusflow_mobile/core/token_storage.dart';
import 'package:focusflow_mobile/features/settings/language_section.dart';
import 'package:focusflow_mobile/models/task.dart';
import 'package:focusflow_mobile/providers/auth_provider.dart';
import 'package:focusflow_mobile/providers/language_provider.dart';

/// Indonesian or English: which it is, that the choice is kept, and what is said
/// outside the screens.

class _SignedOut extends StateNotifier<AuthState> implements AuthController {
  _SignedOut() : super(const AuthState(status: AuthStatus.unauthenticated));
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  setUp(() {
    L10n.choice = LanguageChoice.phone;
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
  });
  tearDown(() => L10n.choice = LanguageChoice.phone);

  void phone(WidgetTester tester, String code) {
    tester.platformDispatcher.localeTestValue = Locale(code);
    tester.platformDispatcher.localesTestValue = <Locale>[Locale(code)];
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
  }

  Future<ProviderContainer> start(WidgetTester tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: <Override>[authControllerProvider.overrideWith((Ref ref) => _SignedOut())],
      child: const FocusFlowApp(),
    ));
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
  }

  group('the language is that of the phone', () {
    // "in" is what old Android calls it.
    for (final (String code, String welcome) in const <(String, String)>[
      ('id', 'Selamat datang kembali'),
      ('in', 'Selamat datang kembali'),
      ('en', 'Welcome back'),
      ('fr', 'Welcome back'),
    ]) {
      testWidgets('$code: $welcome', (WidgetTester tester) async {
        phone(tester, code);
        await start(tester);
        expect(find.text(welcome), findsOneWidget);
      });
    }
  });

  testWidgets('unless another was chosen, which is there at the next start', (WidgetTester tester) async {
    phone(tester, 'en');
    await const LanguageStore().write(LanguageChoice.id);
    await start(tester);
    expect(find.text('Selamat datang kembali'), findsOneWidget);
  });

  testWidgets('a change is seen at once, and whoever was somewhere stays there',
      (WidgetTester tester) async {
    phone(tester, 'en');
    final ProviderContainer app = await start(tester);
    await tester.tap(find.text("Don't have an account? Create one"));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, 'Ann');

    await app.read(languageProvider.notifier).choose(LanguageChoice.id);
    await tester.pumpAndSettle();
    expect(find.text('Buat akun'), findsWidgets);
    expect(find.text('Nama (opsional)'), findsOneWidget);
    expect(find.text('Ann'), findsOneWidget); // what was typed
    expect(find.byTooltip('Kembali'), findsOneWidget); // Material's own

    await app.read(languageProvider.notifier).choose(LanguageChoice.en);
    await tester.pumpAndSettle();
    expect(find.text('Name (optional)'), findsOneWidget);
    expect(find.byTooltip('Back'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the phone set to another language while the app is open', (WidgetTester tester) async {
    phone(tester, 'en');
    await start(tester);
    phone(tester, 'id');
    await tester.pumpAndSettle();
    expect(find.text('Selamat datang kembali'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('chosen in Settings, kept on the phone, and still there after signing out',
      (WidgetTester tester) async {
    await tester.pumpWidget(const ProviderScope(
        child: MaterialApp(home: Scaffold(body: LanguageSection()))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Like this phone'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bahasa Indonesia').last);
    await tester.pumpAndSettle();
    expect(L10n.choice, LanguageChoice.id);
    expect(tr.isIndonesian, isTrue);

    await TokenStorage().saveTokens(access: 'a', refresh: 'r');
    await TokenStorage().clearTokens(); // signing out
    expect(await const LanguageStore().read(), LanguageChoice.id);
  });

  test('days, lengths of time, repeats and counts', () {
    final DateTime now = DateTime(2026, 12, 28, 9);
    L10n.choice = LanguageChoice.id;
    expect(tr.day(now), 'Sen, 28 Des');
    expect(tr.longDay(now), 'Senin, 28 Desember');
    expect(Dates.relativeDay(DateTime(2026, 12, 29), now), 'Besok');
    expect(Dates.relativeDay(DateTime(2027, 8, 1), now), '1 Agu 2027');
    expect(Dates.minutes(75), '1 j 15 m');
    expect(Dates.minutes(120), '2 j');
    expect(Dates.dateTimeLabel(DateTime(2026, 12, 28, 14, 5)), '28 Des, 14.05');
    expect(repeatLabel('weekly', 1, <int>[1, 2, 3, 4, 5]), 'Tiap hari kerja');
    expect(repeatLabel('weekly', 2, <int>[1]), 'Tiap 2 minggu: Sen');
    expect(repeatLabel('daily', 1, const <int>[]), 'Tiap hari');
    expect(tr.count(1, '1 task', '{n} tasks'), '1 tugas');
    expect(tr('More|amount'), 'Tambah');

    L10n.choice = LanguageChoice.en;
    expect(tr.day(now), 'Mon, Dec 28');
    expect(Dates.minutes(75), '1h 15m');
    expect(repeatLabel('weekly', 2, <int>[1]), 'Every 2 weeks: Mon');
    expect(tr.count(1, '1 task', '{n} tasks'), '1 task');
    expect(tr('More|amount'), 'More');
  });

  test('what was put off says why in one language', () {
    L10n.choice = LanguageChoice.id;
    final Task t = Task.fromJson(<String, dynamic>{
      'id': 'a', 'title': 'Pajak', 'dueDate': '2026-12-07', 'postponed': 9,
    });
    expect(undecided(<Task>[t], DateTime(2026, 12, 28)).single.why,
        'Ditunda 9 kali, terlambat 3 minggu');
  });

  test('what the server and the queue say in English, where it is shown', () {
    L10n.choice = LanguageChoice.id;
    expect(tr.said('Task not found'), 'Tugas tidak ditemukan');
    expect(tr.said('Request failed (502).'), 'Permintaan gagal (502).');
    expect(tr.said('This was finished already. It is on Mon, Dec 28 now.'),
        'Ini sudah diselesaikan. Sekarang jadwalnya Sen, 28 Des.');
    expect(tr.said('This is not on the server yet (Task not found). Open it and save it first.'),
        'Ini belum ada di server (Tugas tidak ditemukan). Buka lalu simpan dulu.');
    expect(tr.said('Something nobody has heard of'), 'Something nobody has heard of');
    // Why the assistant has no answer.
    expect(tr.said('Groq takes no more questions for the next 29 minutes.'),
        'Groq tidak menerima pertanyaan lagi selama 29 menit ke depan.');
    expect(
        tr.said('Groq no longer offers the model openai/gpt-oss-120b. Pick another provider in Settings, or set GROQ_MODEL on the server.'),
        'Groq tidak lagi menyediakan model openai/gpt-oss-120b. Pilih penyedia lain di Pengaturan, atau isi GROQ_MODEL di server.');

    String summary(OpKind kind, [Map<String, dynamic>? body, String title = '']) =>
        tr.summary(summaryFor(kind, body, title));
    expect(summary(OpKind.createTask, <String, dynamic>{'title': 'Buy milk'}), 'Tugas baru "Buy milk"');
    expect(summary(OpKind.deleteList, null, 'Work'), 'Hapus daftar "Work"');
    expect(summary(OpKind.deleteTask), 'Hapus tugas');
    expect(summary(OpKind.checkInHabit, <String, dynamic>{'delta': 0.25}, 'Water'), 'Check-in +0,25 pada kebiasaan "Water"');
    expect(summary(OpKind.checkInHabit, <String, dynamic>{'delta': 4500, 'amount': 7500}, 'Walk'),
        'Jadikan 7500 pada kebiasaan "Walk"');
    expect(summary(OpKind.checkInHabit, <String, dynamic>{'delta': 2}, 'Read on the train'),
        'Check-in +2 pada kebiasaan "Read on the train"');
    expect(summary(OpKind.completeSession), 'Sesi fokus selesai');
    // Every kind there is.
    for (final OpKind kind in OpKind.values) {
      final String english = summaryFor(kind, <String, dynamic>{'delta': 1}, 'Zed');
      expect(tr.summary(english), isNot(english), reason: english);
    }
  });

  test('the line that quick add gives as an example is read', () {
    L10n.choice = LanguageChoice.id;
    final String example =
        tr('e.g. Pay rent tomorrow 9am #home').replaceFirst('mis. ', '');
    final QuickAdd read = parseQuickAdd(example, DateTime(2026, 12, 28, 8));
    expect((read.title, read.date, read.time, read.priority), ('Bayar sewa', '2026-12-29', '09:00', 'high'));
    expect(read.tags, <String>['rumah']);
  });

  test('the home-screen widget', () {
    L10n.choice = LanguageChoice.id;
    final Map<String, dynamic> said = jsonDecode(
        WidgetSnapshot(count: 2, titles: const <String>['a'], takenAt: DateTime(2026, 8, 3, 14, 30))
            .toJson()) as Map<String, dynamic>;
    expect(said['headline'], '2 tenggat hari ini');
    expect(said['updatedLabel'], 'Diperbarui 3 Agu, 14.30');
  });

  testWidgets('the widget is drawn again when the language changes', (WidgetTester tester) async {
    final List<String> sent = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('focusflow/widget'), (MethodCall c) async {
      sent.add(c.arguments as String);
      return null;
    });
    final HomeWidgetService widget = HomeWidgetService();
    final WidgetSnapshot same =
        WidgetSnapshot(count: 0, titles: const <String>[], takenAt: DateTime(2026, 8, 3));
    await widget.push(same);
    await widget.push(same);
    L10n.choice = LanguageChoice.id;
    await widget.push(same);
    expect(sent, hasLength(2));
  });

  testWidgets('the pickers of Material', (WidgetTester tester) async {
    L10n.choice = LanguageChoice.id;
    late BuildContext context;
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('id'),
      supportedLocales: const <Locale>[Locale('en'), Locale('id')],
      localizationsDelegates: kAppLocalizations,
      home: Builder(builder: (BuildContext c) {
        context = c;
        return const Scaffold();
      }),
    ));
    showDatePicker(
        context: context,
        initialDate: DateTime(2026, 12, 28),
        firstDate: DateTime(2026),
        lastDate: DateTime(2028));
    await tester.pumpAndSettle();
    for (final String text in <String>['Pilih tanggal', 'Sen, 28 Des', 'Desember 2026', 'Batal', 'Oke']) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    // Typed, the day comes first.
    await tester.tap(find.byTooltip('Beralih ke ketik'));
    await tester.pumpAndSettle();
    expect(find.text('28/12/2026'), findsOneWidget);
    await tester.tap(find.text('Batal'));
    await tester.pumpAndSettle();
    final MaterialLocalizations m = MaterialLocalizations.of(context);
    expect(m.parseCompactDate('05/01/2027'), DateTime(2027, 1, 5));
    expect(m.parseCompactDate('01/13/2027'), isNull);
    expect(m.openAppDrawerTooltip, 'Buka menu navigasi');
    expect(m.firstDayOfWeekIndex, 0);

    showTimePicker(context: context, initialTime: const TimeOfDay(hour: 14, minute: 5));
    await tester.pumpAndSettle();
    expect(find.text('Pilih jam'), findsOneWidget);
    expect(find.text('PM'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
