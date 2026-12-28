import 'package:flutter/cupertino.dart' show CupertinoLocalizations, DefaultCupertinoLocalizations;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'l10n.dart';

/// Material's own texts in Indonesian: the pickers, the menus, the tooltips of its
/// buttons. `flutter_localizations` has them all, but cannot be added here (it wants
/// another version of intl), so this has those that this app can show.

const List<LocalizationsDelegate<dynamic>> kAppLocalizations = <LocalizationsDelegate<dynamic>>[
  _Material(),
  _Cupertino(),
  DefaultMaterialLocalizations.delegate,
  DefaultWidgetsLocalizations.delegate,
  DefaultCupertinoLocalizations.delegate,
];

class _Material extends LocalizationsDelegate<MaterialLocalizations> {
  const _Material();

  @override
  bool isSupported(Locale locale) => locale.languageCode == 'id';

  @override
  Future<MaterialLocalizations> load(Locale locale) {
    Translator.indonesian; // for the names of days and months
    return SynchronousFuture<MaterialLocalizations>(const IndonesianMaterialLocalizations());
  }

  @override
  bool shouldReload(_Material old) => false;
}

/// Nothing of Cupertino is shown on Android. This is so that Flutter does not
/// complain of a language that it has nothing for.
class _Cupertino extends LocalizationsDelegate<CupertinoLocalizations> {
  const _Cupertino();

  @override
  bool isSupported(Locale locale) => locale.languageCode == 'id';

  @override
  Future<CupertinoLocalizations> load(Locale locale) =>
      DefaultCupertinoLocalizations.load(const Locale('en'));

  @override
  bool shouldReload(_Cupertino old) => false;
}

String _format(String pattern, DateTime date) => DateFormat(pattern, 'id').format(date);

class IndonesianMaterialLocalizations extends DefaultMaterialLocalizations {
  const IndonesianMaterialLocalizations();

  // ---- Dates. The week begins on Sunday, as in the calendar of the app. ------

  @override
  List<String> get narrowWeekdays => const <String>['M', 'S', 'S', 'R', 'K', 'J', 'S'];
  @override
  String formatShortDate(DateTime date) => _format('d MMM y', date);
  @override
  String formatMediumDate(DateTime date) => _format('EEE, d MMM', date);
  @override
  String formatFullDate(DateTime date) => _format('EEEE, d MMMM y', date);
  @override
  String formatMonthYear(DateTime date) => _format('MMMM y', date);
  @override
  String formatShortMonthDay(DateTime date) => _format('d MMM', date);
  @override
  String formatCompactDate(DateTime date) =>
      '${'${date.day}'.padLeft(2, '0')}/${'${date.month}'.padLeft(2, '0')}/${'${date.year}'.padLeft(4, '0')}';

  @override
  DateTime? parseCompactDate(String? inputString) {
    final List<String> parts = inputString?.split('/') ?? const <String>[];
    if (parts.length != 3) return null;
    // Day first here, and the other way round for the one that checks the rest.
    return super.parseCompactDate('${parts[1]}/${parts[0]}/${parts[2]}');
  }

  @override
  String get dateHelpText => 'hh/bb/tttt';
  @override
  String get selectYearSemanticsLabel => 'Pilih tahun';
  @override
  String get unspecifiedDate => 'Tanggal';
  @override
  String get dateInputLabel => 'Ketik tanggal';
  @override
  String get invalidDateFormatLabel => 'Format tidak sesuai.';
  @override
  String get dateOutOfRangeLabel => 'Di luar rentang.';
  @override
  String get datePickerHelpText => 'Pilih tanggal';
  @override
  String get calendarModeButtonLabel => 'Beralih ke kalender';
  @override
  String get inputDateModeButtonLabel => 'Beralih ke ketik';
  @override
  String get currentDateLabel => 'Hari ini';
  @override
  String get selectedDateLabel => 'Dipilih';
  @override
  String get nextMonthTooltip => 'Bulan berikutnya';
  @override
  String get previousMonthTooltip => 'Bulan sebelumnya';

  // ---- Time, by 24 hours and with a dot. -------------------------------------

  @override
  TimeOfDayFormat timeOfDayFormat({bool alwaysUse24HourFormat = false}) =>
      TimeOfDayFormat.HH_dot_mm;
  @override
  String formatHour(TimeOfDay timeOfDay, {bool alwaysUse24HourFormat = false}) =>
      '${timeOfDay.hour}'.padLeft(2, '0');
  @override
  String formatTimeOfDay(TimeOfDay timeOfDay, {bool alwaysUse24HourFormat = false}) =>
      '${formatHour(timeOfDay)}.${formatMinute(timeOfDay)}';
  @override
  String get timePickerDialHelpText => 'Pilih jam';
  @override
  String get timePickerInputHelpText => 'Ketik jam';
  @override
  String get timePickerHourLabel => 'Jam';
  @override
  String get timePickerMinuteLabel => 'Menit';
  @override
  String get invalidTimeLabel => 'Ketik jam yang benar';
  @override
  String get dialModeButtonLabel => 'Beralih ke putar';
  @override
  String get inputTimeModeButtonLabel => 'Beralih ke ketik';
  @override
  String get timePickerHourModeAnnouncement => 'Pilih jam';
  @override
  String get timePickerMinuteModeAnnouncement => 'Pilih menit';

  // ---- Buttons, tooltips and what a screen reader says. ----------------------

  @override
  String get okButtonLabel => 'Oke';
  @override
  String get cancelButtonLabel => 'Batal';
  @override
  String get closeButtonLabel => 'Tutup';
  @override
  String get continueButtonLabel => 'Lanjutkan';
  @override
  String get saveButtonLabel => 'Simpan';
  @override
  String get copyButtonLabel => 'Salin';
  @override
  String get cutButtonLabel => 'Potong';
  @override
  String get pasteButtonLabel => 'Tempel';
  @override
  String get selectAllButtonLabel => 'Pilih semua';
  @override
  String get scanTextButtonLabel => 'Pindai teks';
  @override
  String get lookUpButtonLabel => 'Cari arti';
  @override
  String get searchWebButtonLabel => 'Cari di web';
  @override
  String get shareButtonLabel => 'Bagikan';
  @override
  String get openAppDrawerTooltip => 'Buka menu navigasi';
  @override
  String get backButtonTooltip => 'Kembali';
  @override
  String get closeButtonTooltip => 'Tutup';
  @override
  String get clearButtonTooltip => 'Hapus teks';
  @override
  String get deleteButtonTooltip => 'Hapus';
  @override
  String get moreButtonTooltip => 'Lainnya';
  @override
  String get showMenuTooltip => 'Tampilkan menu';
  @override
  String get drawerLabel => 'Menu navigasi';
  @override
  String get popupMenuLabel => 'Menu pop-up';
  @override
  String get dialogLabel => 'Dialog';
  @override
  String get alertDialogLabel => 'Peringatan';
  @override
  String get searchFieldLabel => 'Cari';
  @override
  String get scrimLabel => 'Latar';
  @override
  String get bottomSheetLabel => 'Lembar bawah';
  @override
  String scrimOnTapHint(String modalRouteContentName) => 'Tutup $modalRouteContentName';
  @override
  String get modalBarrierDismissLabel => 'Tutup';
  @override
  String get menuDismissLabel => 'Tutup menu';
  @override
  String get refreshIndicatorSemanticLabel => 'Segarkan';
  @override
  String tabLabel({required int tabIndex, required int tabCount}) => 'Tab $tabIndex dari $tabCount';
  @override
  String remainingTextFieldCharacterCount(int remaining) =>
      remaining == 0 ? 'Tidak ada sisa karakter' : 'Sisa $remaining karakter';
  @override
  String get expandedIconTapHint => 'Ciutkan';
  @override
  String get collapsedIconTapHint => 'Luaskan';
  @override
  String get expandedHint => 'Diciutkan';
  @override
  String get collapsedHint => 'Diluaskan';
}
