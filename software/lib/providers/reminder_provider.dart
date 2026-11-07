import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/reminder.dart';
import '../models/dose_occurrence.dart';
import '../services/reminder_scheduler.dart';
import '../services/notification_service.dart';

enum DayMedicationStatus {
  none,
  completed,
  upcoming,
  missed;

  Color get indicatorColor {
    switch (this) {
      case DayMedicationStatus.none:
        return Colors.transparent;
      case DayMedicationStatus.completed:
        return const Color(0xFF2E7D32); // Deep green
      case DayMedicationStatus.upcoming:
        return const Color(0xFFF57F17); // Amber/orange
      case DayMedicationStatus.missed:
        return const Color(0xFFD32F2F); // Red
    }
  }
}

class ReminderProvider with ChangeNotifier {
  List<Reminder> _reminders = [];
  final Map<String, DoseOccurrence> _occurrences = {};
  String _lastResetDate = "Never";
  ReminderScheduler? _scheduler;
  bool _isDisposed = false;
  bool _isLoading = false;
  String? _errorMessage;

  List<Reminder> get reminders => List.unmodifiable(_reminders);
  String get lastResetDate => _lastResetDate;
  bool get isLoading => _isLoading;
  String? get errorMessage => _errorMessage;

  void setError(String? message) {
    _errorMessage = message;
    notifyListeners();
  }

  void clearError() {
    _errorMessage = null;
    notifyListeners();
  }

  ReminderProvider() {
    _loadData().then((_) {
      if (_isDisposed) return;
      _scheduler = ReminderScheduler(this);
      _scheduler?.start();
    });
  }

  @override
  void dispose() {
    _isDisposed = true;
    _scheduler?.stop();
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (!_isDisposed) {
      super.notifyListeners();
    }
  }

  Future<void> _loadData() async {
    final prefs = await SharedPreferences.getInstance();

    // 1. Load reminders
    final remindersJson = prefs.getString('reminders');
    if (remindersJson != null) {
      try {
        final List<dynamic> decoded = jsonDecode(remindersJson);
        _reminders = decoded.map((e) => Reminder.fromJson(e)).toList();
      } catch (e) {
        _reminders = [];
      }
    }

    // 2. Load dose occurrences
    final occurrencesJson = prefs.getString('dose_occurrences');
    if (occurrencesJson != null) {
      try {
        final Map<String, dynamic> decoded = jsonDecode(occurrencesJson);
        _occurrences.clear();
        decoded.forEach((key, value) {
          _occurrences[key] = DoseOccurrence.fromMap(
            Map<String, dynamic>.from(value),
          );
        });
      } catch (e) {
        _occurrences.clear();
      }
    }

    // 3. Load last reset date
    _lastResetDate =
        prefs.getString('lastResetDate') ??
        prefs.getString('last_reset_date') ??
        "Never";

    // 4. Cleanup any legacy/incorrect occurrences before start date or after end date
    cleanupInvalidOccurrences();

    // 5. Run daily reset check
    await checkDailyReset();

    _isLoading = false;
    notifyListeners();
  }

  Future<void> _saveReminders() async {
    final prefs = await SharedPreferences.getInstance();
    final jsonString = jsonEncode(_reminders.map((e) => e.toJson()).toList());
    await prefs.setString('reminders', jsonString);
  }

  Future<void> _saveOccurrences() async {
    final prefs = await SharedPreferences.getInstance();
    final map = _occurrences.map((k, v) => MapEntry(k, v.toMap()));
    await prefs.setString('dose_occurrences', jsonEncode(map));
  }

  /// Adds a new medication reminder with validation and notification scheduling.
  void addReminder(Reminder reminder) {
    if (!reminder.isValid) {
      throw ArgumentError('Invalid reminder data');
    }
    _reminders.add(reminder);
    _saveReminders();
    NotificationService().scheduleWeeklyNotification(reminder);
    notifyListeners();
  }

  /// Edits an existing reminder and reconciles its notification schedule.
  void updateReminder(Reminder updated) {
    if (!updated.isValid) {
      throw ArgumentError('Invalid reminder data');
    }
    final index = _reminders.indexWhere((r) => r.id == updated.id);
    if (index != -1) {
      NotificationService().cancelReminderNotifications(_reminders[index]);
      _reminders[index] = updated;
      cleanupInvalidOccurrences();
      _saveReminders();
      _saveOccurrences();
      NotificationService().scheduleWeeklyNotification(updated);
      notifyListeners();
    }
  }

  /// Removes a reminder, cancels notifications, and removes its occurrences.
  void removeReminder(String id) {
    final toRemove = _reminders.where((r) => r.id == id).toList();
    for (var r in toRemove) {
      NotificationService().cancelReminderNotifications(r);
    }
    _reminders.removeWhere((r) => r.id == id);
    _occurrences.removeWhere((key, _) => key.startsWith('${id}_'));
    _saveReminders();
    _saveOccurrences();
    notifyListeners();
  }

  /// Identifies and safely cleans up incorrectly generated dose records before medication
  /// start date or after end date, while strictly preserving legitimate historical records
  /// (such as taken or skipped doses).
  void cleanupInvalidOccurrences() {
    final reminderMap = {for (var r in _reminders) r.id: r};
    final keysToRemove = <String>[];

    _occurrences.forEach((key, occ) {
      final reminder = reminderMap[occ.reminderId];
      if (reminder != null) {
        final parts = occ.dateString.split('-');
        if (parts.length == 3) {
          final y = int.tryParse(parts[0]);
          final m = int.tryParse(parts[1]);
          final d = int.tryParse(parts[2]);
          if (y != null && m != null && d != null) {
            final occDate = DateTime(y, m, d);
            final isBeforeStart = reminder.effectiveStartDate != null &&
                occDate.isBefore(reminder.effectiveStartDate!);
            final isAfterEnd = reminder.effectiveEndDate != null &&
                occDate.isAfter(reminder.effectiveEndDate!);

            // If before start date or after end date, and NOT legitimately taken and NOT skipped:
            // This is an invalid record -> safely clean it up!
            if ((isBeforeStart || isAfterEnd) && !occ.isTaken && !occ.isSkipped) {
              keysToRemove.add(key);
            }
          }
        }
      }
    });

    for (var k in keysToRemove) {
      _occurrences.remove(k);
    }
  }

  /// Returns or initializes a dose occurrence for a specific date.
  /// Scheduled dates add to [_occurrences], while unscheduled dates (e.g. before start date)
  /// return a transient instance so invalid dose records are never created before start date.
  DoseOccurrence getOccurrence(String reminderId, DateTime date) {
    final dateKey = DoseOccurrence.toDateKey(date);
    final key = '${reminderId}_$dateKey';
    if (_occurrences.containsKey(key)) {
      return _occurrences[key]!;
    }

    final newOcc = DoseOccurrence(reminderId: reminderId, dateString: dateKey);
    final reminder = _reminders.cast<Reminder?>().firstWhere(
      (r) => r?.id == reminderId,
      orElse: () => null,
    );

    // Only create and persist in _occurrences if eligible (scheduled on date)
    if (reminder != null && reminder.isScheduledOnDate(date)) {
      _occurrences[key] = newOcc;
    }
    return newOcc;
  }

  /// Calculates the dose status for a reminder on a given date.
  /// Dates before start date or not scheduled return [DoseStatus.notScheduled]
  /// unless an explicit legitimate user action (taken/skipped) was recorded.
  DoseStatus getDoseStatus(
    Reminder reminder,
    DateTime date, {
    DateTime? referenceNow,
  }) {
    final dateKey = DoseOccurrence.toDateKey(date);
    final key = '${reminder.id}_$dateKey';
    final occ = _occurrences[key];

    // Legitimate user recorded action (taken/skipped) is always preserved
    if (occ != null && occ.isTaken) return DoseStatus.taken;
    if (occ != null && occ.isSkipped) return DoseStatus.skipped;

    if (!reminder.isScheduledOnDate(date)) {
      return DoseStatus.notScheduled;
    }

    final activeOcc = occ ?? getOccurrence(reminder.id, date);
    return activeOcc.calculateStatus(reminder, referenceTime: referenceNow);
  }

  DateTime? getDoseTakenAt(String reminderId, DateTime date) {
    final dateKey = DoseOccurrence.toDateKey(date);
    return _occurrences['${reminderId}_$dateKey']?.takenAt;
  }

  bool getDoseSkipped(String reminderId, DateTime date) {
    final dateKey = DoseOccurrence.toDateKey(date);
    return _occurrences['${reminderId}_$dateKey']?.isSkipped ?? false;
  }

  String? getDoseSkipReason(String reminderId, DateTime date) {
    final dateKey = DoseOccurrence.toDateKey(date);
    return _occurrences['${reminderId}_$dateKey']?.skipReason;
  }

  /// Explicitly confirms intake for a dose on a given date (default today).
  void confirmIntake(String id, {DateTime? date}) {
    final targetDate = date ?? DateTime.now();
    final index = _reminders.indexWhere((r) => r.id == id);
    if (index != -1) {
      final occ = getOccurrence(id, targetDate);
      final dateKey = DoseOccurrence.toDateKey(targetDate);
      final key = '${id}_$dateKey';
      final now = DateTime.now();
      occ.isTaken = true;
      occ.takenAt = now;
      occ.isExplicitlyMissed = false;
      occ.isSkipped = false;
      occ.skipReason = null;
      occ.isSnoozed = false;
      occ.snoozedUntil = null;
      _occurrences[key] = occ;

      // Update today's cache on reminder model
      final todayKey = DoseOccurrence.toDateKey(now);
      if (occ.dateString == todayKey) {
        _reminders[index].isTakenToday = true;
        _reminders[index].isMissedToday = false;
        _reminders[index].lastTakenAt = now;
      }

      _saveOccurrences();
      _saveReminders();
      notifyListeners();
    }
  }

  /// Explicitly records skipping a dose on a given date (with optional reason).
  void skipDose(String id, {DateTime? date, String? reason}) {
    final targetDate = date ?? DateTime.now();
    final index = _reminders.indexWhere((r) => r.id == id);
    if (index != -1) {
      final occ = getOccurrence(id, targetDate);
      final dateKey = DoseOccurrence.toDateKey(targetDate);
      final key = '${id}_$dateKey';
      occ.isSkipped = true;
      occ.skipReason = reason;
      occ.isTaken = false;
      occ.isExplicitlyMissed = false;
      occ.isSnoozed = false;
      occ.snoozedUntil = null;
      _occurrences[key] = occ;

      final todayKey = DoseOccurrence.toDateKey(DateTime.now());
      if (occ.dateString == todayKey) {
        _reminders[index].isTakenToday = false;
        _reminders[index].isMissedToday = false;
      }

      _saveOccurrences();
      _saveReminders();
      notifyListeners();
    }
  }

  /// Snoozes a dose for a given date by [duration] (default 15 minutes).
  void snoozeDose(
    String id, {
    DateTime? date,
    Duration duration = const Duration(minutes: 15),
  }) {
    final targetDate = date ?? DateTime.now();
    final index = _reminders.indexWhere((r) => r.id == id);
    if (index != -1) {
      final occ = getOccurrence(id, targetDate);
      final dateKey = DoseOccurrence.toDateKey(targetDate);
      final key = '${id}_$dateKey';
      final now = DateTime.now();
      occ.isSnoozed = true;
      occ.snoozedUntil = now.add(duration);
      _occurrences[key] = occ;

      _saveOccurrences();
      notifyListeners();
    }
  }

  /// Resets a dose on a given date back to its default calculated status.
  void unmarkDose(String id, {DateTime? date}) {
    final targetDate = date ?? DateTime.now();
    final index = _reminders.indexWhere((r) => r.id == id);
    if (index != -1) {
      final occ = getOccurrence(id, targetDate);
      occ.isTaken = false;
      occ.takenAt = null;
      occ.isSkipped = false;
      occ.skipReason = null;
      occ.isExplicitlyMissed = false;

      final now = DateTime.now();
      final todayKey = DoseOccurrence.toDateKey(now);
      if (occ.dateString == todayKey) {
        _reminders[index].isTakenToday = false;
        _reminders[index].isMissedToday =
            occ.calculateStatus(_reminders[index], referenceTime: now) ==
            DoseStatus.missed;
      }

      _saveOccurrences();
      _saveReminders();
      notifyListeners();
    }
  }

  void clearAll() {
    _reminders.clear();
    _occurrences.clear();
    _saveReminders();
    _saveOccurrences();
    NotificationService().cancelAll();
    notifyListeners();
  }

  bool _isSimulatedTime = false;

  /// Idempotent daily maintenance process.
  ///
  /// - Compares local calendar date against last reset date.
  /// - Preserves taken doses permanently in history.
  /// - Seals untaken past doses as missed.
  /// - Updates today's cached status on each reminder.
  /// - Updates last reset date in SharedPreferences and memory.
  Future<void> checkDailyReset({DateTime? referenceNow}) async {
    if (referenceNow != null) {
      _isSimulatedTime = true;
    } else if (_isSimulatedTime) {
      // In simulated time (unit testing), do not let background timer overwrite simulation
      return;
    }

    final now = referenceNow ?? DateTime.now();
    final todayStr = DoseOccurrence.toDateKey(now);

    final prefs = await SharedPreferences.getInstance();
    final storedReset =
        prefs.getString('lastResetDate') ?? prefs.getString('last_reset_date');

    if (storedReset != todayStr) {
      // Reconcile past days up to 7 days back
      for (var r in _reminders) {
        for (int i = 1; i <= 7; i++) {
          final pastDate = now.subtract(Duration(days: i));
          if (r.isScheduledOnDate(pastDate)) {
            final occ = getOccurrence(r.id, pastDate);
            if (!occ.isTaken && !occ.isSkipped) {
              occ.isExplicitlyMissed = true;
            }
          }
        }

        // Sync today's cached flags from today's occurrence
        if (r.isScheduledOnDate(now)) {
          final todayOcc = getOccurrence(r.id, now);
          r.isTakenToday = todayOcc.isTaken;
          r.isMissedToday =
              todayOcc.calculateStatus(r, referenceTime: now) ==
              DoseStatus.missed;
        } else {
          r.isTakenToday = false;
          r.isMissedToday = false;
        }
      }

      _lastResetDate = todayStr;
      await prefs.setString('lastResetDate', todayStr);
      await prefs.setString('last_reset_date', todayStr);
      await _saveOccurrences();
      await _saveReminders();
      notifyListeners();
    } else {
      // Sync memory cache
      _lastResetDate = todayStr;
      for (var r in _reminders) {
        if (r.isScheduledOnDate(now)) {
          final todayOcc = getOccurrence(r.id, now);
          r.isTakenToday = todayOcc.isTaken;
          r.isMissedToday =
              todayOcc.calculateStatus(r, referenceTime: now) ==
              DoseStatus.missed;
        } else {
          r.isTakenToday = false;
          r.isMissedToday = false;
        }
      }
      notifyListeners();
    }
  }

  /// Checks for any scheduled doses that crossed the 15-minute missed threshold.
  void updateMissedStatuses({DateTime? referenceNow}) {
    final now = referenceNow ?? DateTime.now();
    bool changed = false;

    for (var r in _reminders) {
      if (r.isScheduledOnDate(now)) {
        final occ = getOccurrence(r.id, now);
        if (!occ.isTaken &&
            !occ.isSkipped &&
            occ.calculateStatus(r, referenceTime: now) == DoseStatus.missed) {
          if (!r.isMissedToday) {
            r.isMissedToday = true;
            changed = true;
          }
        }
      }
    }

    if (changed) {
      _saveReminders();
      _saveOccurrences();
      notifyListeners();
    }
  }

  // --- UI Helpers & Calendar Integration ---

  /// Returns all reminders scheduled for a specific calendar date, sorted chronologically.
  ///
  /// - Future dates and current day evaluate active reminder schedule (`isScheduledOnDate`).
  /// - Past dates also preserve reminders if legitimate historical dose activity exists (`isTaken` or `isSkipped`),
  ///   even if the recurring schedule was subsequently edited.
  /// - Incorrect dose records before start date or after end date are filtered out.
  List<Reminder> getRemindersForDate(DateTime date) {
    final dateKey = DoseOccurrence.toDateKey(date);
    final todayKey = DoseOccurrence.toDateKey(DateTime.now());
    final isPast = dateKey.compareTo(todayKey) < 0;

    final list = _reminders.where((r) {
      if (r.isScheduledOnDate(date)) {
        return true;
      }
      if (isPast) {
        final d = date.toLocal();
        final targetDate = DateTime(d.year, d.month, d.day);
        final isBeforeStart = r.effectiveStartDate != null &&
            targetDate.isBefore(r.effectiveStartDate!);
        final isAfterEnd = r.effectiveEndDate != null &&
            targetDate.isAfter(r.effectiveEndDate!);

        final occKey = '${r.id}_$dateKey';
        final occ = _occurrences[occKey];
        if (occ != null) {
          if (occ.isTaken || occ.isSkipped) {
            return true;
          }
          if (occ.isExplicitlyMissed && !isBeforeStart && !isAfterEnd) {
            return true;
          }
        }
      }
      return false;
    }).toList();

    list.sort((a, b) {
      if (a.time.hour != b.time.hour) {
        return a.time.hour.compareTo(b.time.hour);
      }
      return a.time.minute.compareTo(b.time.minute);
    });
    return list;
  }

  List<Reminder> getTodayReminders({DateTime? referenceDate}) {
    return getRemindersForDate(referenceDate ?? DateTime.now());
  }

  int getTotalCountForDate(DateTime date) => getRemindersForDate(date).length;

  int getTakenCountForDate(DateTime date, {DateTime? referenceNow}) {
    return getRemindersForDate(date).where((r) {
      return getDoseStatus(r, date, referenceNow: referenceNow) ==
          DoseStatus.taken;
    }).length;
  }

  int getPendingCountForDate(DateTime date, {DateTime? referenceNow}) {
    return getRemindersForDate(date).where((r) {
      return getDoseStatus(r, date, referenceNow: referenceNow) ==
          DoseStatus.pending;
    }).length;
  }

  int getUpcomingCountForDate(DateTime date, {DateTime? referenceNow}) {
    return getRemindersForDate(date).where((r) {
      final s = getDoseStatus(r, date, referenceNow: referenceNow);
      return s == DoseStatus.upcoming ||
          s == DoseStatus.pending ||
          s == DoseStatus.snoozed;
    }).length;
  }

  int getMissedCountForDate(DateTime date, {DateTime? referenceNow}) {
    return getRemindersForDate(date).where((r) {
      return getDoseStatus(r, date, referenceNow: referenceNow) ==
          DoseStatus.missed;
    }).length;
  }

  int getSkippedCountForDate(DateTime date, {DateTime? referenceNow}) {
    return getRemindersForDate(date).where((r) {
      return getDoseStatus(r, date, referenceNow: referenceNow) ==
          DoseStatus.skipped;
    }).length;
  }

  int getCompletedCountForDate(DateTime date, {DateTime? referenceNow}) {
    return getRemindersForDate(date).where((r) {
      final s = getDoseStatus(r, date, referenceNow: referenceNow);
      return s == DoseStatus.taken || s == DoseStatus.skipped;
    }).length;
  }

  int getDueNowCountForDate(DateTime date, {DateTime? referenceNow}) {
    return getRemindersForDate(date).where((r) {
      return getDoseStatus(r, date, referenceNow: referenceNow) ==
          DoseStatus.pending;
    }).length;
  }

  /// Calculates the day status applying the required status precedence:
  /// 1. If any dose is missed -> Red ([DayMedicationStatus.missed])
  /// 2. Else if any dose is upcoming/pending/snoozed -> Yellow/Amber ([DayMedicationStatus.upcoming])
  /// 3. Else if ALL scheduled doses are completed (taken or skipped) -> Green ([DayMedicationStatus.completed])
  /// 4. If no doses scheduled or all unscheduled -> [DayMedicationStatus.none]
  DayMedicationStatus getDayStatus(DateTime date, {DateTime? referenceNow}) {
    final list = getRemindersForDate(date);
    if (list.isEmpty) return DayMedicationStatus.none;

    int missedCount = 0;
    int upcomingOrPendingCount = 0;
    int completedCount = 0;
    int scheduledCount = 0;

    for (final r in list) {
      final status = getDoseStatus(r, date, referenceNow: referenceNow);
      if (status == DoseStatus.notScheduled) {
        continue;
      }
      scheduledCount++;
      if (status == DoseStatus.missed) {
        missedCount++;
      } else if (status == DoseStatus.upcoming ||
          status == DoseStatus.pending ||
          status == DoseStatus.snoozed) {
        upcomingOrPendingCount++;
      } else if (status == DoseStatus.taken || status == DoseStatus.skipped) {
        completedCount++;
      }
    }

    if (scheduledCount == 0) return DayMedicationStatus.none;
    if (missedCount > 0) return DayMedicationStatus.missed;
    if (upcomingOrPendingCount > 0) return DayMedicationStatus.upcoming;
    if (completedCount == scheduledCount && completedCount > 0) {
      return DayMedicationStatus.completed;
    }

    return DayMedicationStatus.none;
  }

  /// Returns individual dose statuses for all scheduled doses on [date] in chronological order.
  /// Excludes doses that are not scheduled on this date.
  List<DoseStatus> getDoseStatusesForDate(
    DateTime date, {
    DateTime? referenceNow,
  }) {
    final list = getRemindersForDate(date);
    return list
        .map((r) => getDoseStatus(r, date, referenceNow: referenceNow))
        .where((s) => s != DoseStatus.notScheduled)
        .toList();
  }

  /// Calculates medication adherence percentage (0.0 to 100.0) across a date range.
  ///
  /// Only eligible scheduled doses (on or after medication start date, on or before
  /// end date, and on scheduled days) are included in the calculation.
  /// Unscheduled dates and dates before medication initiation are strictly excluded
  /// and do NOT reduce adherence.
  ///
  /// Completed doses include taken doses and skipped doses.
  double calculateAdherence({
    DateTime? startDate,
    DateTime? endDate,
    String? reminderId,
    DateTime? referenceNow,
  }) {
    final now = referenceNow ?? DateTime.now();
    final end = endDate ?? now;
    final start = startDate ?? end.subtract(const Duration(days: 30));

    final normStart = DateTime(start.year, start.month, start.day);
    final normEnd = DateTime(end.year, end.month, end.day);

    if (normStart.isAfter(normEnd)) return 100.0;

    int totalEligible = 0;
    int completedCount = 0;

    final targetReminders = reminderId != null
        ? _reminders.where((r) => r.id == reminderId).toList()
        : _reminders;

    if (targetReminders.isEmpty) return 100.0;

    final todayKey = DoseOccurrence.toDateKey(now);

    for (var date = normStart;
        !date.isAfter(normEnd);
        date = date.add(const Duration(days: 1))) {
      final dateKey = DoseOccurrence.toDateKey(date);
      // Only evaluate doses up to today (do not penalize future days)
      if (dateKey.compareTo(todayKey) > 0) continue;

      for (final r in targetReminders) {
        if (r.isScheduledOnDate(date)) {
          final status = getDoseStatus(r, date, referenceNow: now);
          if (status != DoseStatus.notScheduled) {
            totalEligible++;
            if (status == DoseStatus.taken || status == DoseStatus.skipped) {
              completedCount++;
            }
          }
        }
      }
    }

    if (totalEligible == 0) return 100.0;
    return (completedCount / totalEligible) * 100.0;
  }

  double getAdherenceRate({
    DateTime? startDate,
    DateTime? endDate,
    String? reminderId,
    DateTime? referenceNow,
  }) {
    return calculateAdherence(
      startDate: startDate,
      endDate: endDate,
      reminderId: reminderId,
      referenceNow: referenceNow,
    ) / 100.0;
  }

  int getTodayTotalCount({DateTime? referenceDate}) =>
      getTotalCountForDate(referenceDate ?? DateTime.now());

  int getTodayTakenCount({DateTime? referenceDate}) =>
      getTakenCountForDate(referenceDate ?? DateTime.now());

  int getTodayPendingCount({DateTime? referenceDate}) =>
      getUpcomingCountForDate(referenceDate ?? DateTime.now());

  int getTodayMissedCount({DateTime? referenceDate}) =>
      getMissedCountForDate(referenceDate ?? DateTime.now());

  Map<int, List<Reminder>> getRemindersGroupedByDay() {
    Map<int, List<Reminder>> grouped = {
      0: [],
      1: [],
      2: [],
      3: [],
      4: [],
      5: [],
      6: [],
    };

    for (var r in _reminders) {
      if (r.isOneTime && r.oneTimeDate != null) {
        final dayIndex = r.oneTimeDate!.weekday - 1;
        if (grouped.containsKey(dayIndex)) {
          grouped[dayIndex]!.add(r);
        }
      } else {
        for (var dayIndex in r.selectedDays) {
          if (grouped.containsKey(dayIndex)) {
            grouped[dayIndex]!.add(r);
          }
        }
      }
    }

    for (int i = 0; i < 7; i++) {
      grouped[i]!.sort((a, b) {
        final aMinutes = a.time.hour * 60 + a.time.minute;
        final bMinutes = b.time.hour * 60 + b.time.minute;
        return aMinutes.compareTo(bMinutes);
      });
    }

    return grouped;
  }
}
