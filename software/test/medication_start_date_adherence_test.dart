import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;
import 'package:medalert/models/reminder.dart';
import 'package:medalert/models/dose_occurrence.dart';
import 'package:medalert/providers/reminder_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tz.initializeTimeZones();
  tz.setLocalLocation(tz.getLocation('UTC'));

  group('Medication Start Date & Adherence Logic Tests', () {
    late ReminderProvider provider;
    final testNow = DateTime(2026, 11, 7, 10, 0); // Saturday Nov 7, 2026

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      provider = ReminderProvider();
      await provider.checkDailyReset(referenceNow: testNow);
    });

    tearDown(() {
      provider.dispose();
    });

    test('1. Medication starts today: previous dates are not scheduled and not missed', () {
      final today = DateTime(2026, 11, 7);
      final yesterday = DateTime(2026, 11, 6);
      final threeDaysAgo = DateTime(2026, 11, 4);

      final med = Reminder(
        id: 'med_today',
        name: 'Aspirin',
        dosage: '100mg',
        time: const TimeOfDay(hour: 8, minute: 0),
        isAfterFood: true,
        section: 'Morning',
        selectedDays: [0, 1, 2, 3, 4, 5, 6], // Daily
        createdAt: testNow,
        startDate: today,
      );
      provider.addReminder(med);

      // Previous dates are not scheduled
      expect(med.isScheduledOnDate(yesterday), isFalse);
      expect(med.isScheduledOnDate(threeDaysAgo), isFalse);

      // Previous dates do not appear in calendar reminders
      expect(provider.getRemindersForDate(yesterday), isEmpty);
      expect(provider.getRemindersForDate(threeDaysAgo), isEmpty);

      // Previous dates status is notScheduled, NOT missed
      expect(
        provider.getDoseStatus(med, yesterday, referenceNow: testNow),
        DoseStatus.notScheduled,
      );
      expect(
        provider.getDoseStatus(med, threeDaysAgo, referenceNow: testNow),
        DoseStatus.notScheduled,
      );

      // Day status on previous dates is none (no red indicator)
      expect(provider.getDayStatus(yesterday, referenceNow: testNow), DayMedicationStatus.none);
      expect(provider.getMissedCountForDate(yesterday, referenceNow: testNow), 0);
      expect(provider.getDoseStatusesForDate(yesterday, referenceNow: testNow), isEmpty);

      // Today (Nov 7) IS scheduled
      expect(med.isScheduledOnDate(today), isTrue);
      expect(provider.getRemindersForDate(today).map((r) => r.id), contains('med_today'));
    });

    test('2. Medication starts 5 days ago: only the last 5 days are scheduled', () {
      final startDate = DateTime(2026, 11, 2); // 5 days ago (Monday Nov 2)
      final sixDaysAgo = DateTime(2026, 11, 1); // Sunday Nov 1

      final med = Reminder(
        id: 'med_5days',
        name: 'Metformin',
        dosage: '500mg',
        time: const TimeOfDay(hour: 8, minute: 0),
        isAfterFood: true,
        section: 'Morning',
        selectedDays: [0, 1, 2, 3, 4, 5, 6], // Daily
        createdAt: startDate,
        startDate: startDate,
      );
      provider.addReminder(med);

      // Day before start date is NOT scheduled
      expect(med.isScheduledOnDate(sixDaysAgo), isFalse);
      expect(provider.getRemindersForDate(sixDaysAgo), isEmpty);
      expect(
        provider.getDoseStatus(med, sixDaysAgo, referenceNow: testNow),
        DoseStatus.notScheduled,
      );

      // Each of the last 5 days (Nov 2, 3, 4, 5, 6) IS scheduled
      for (int i = 0; i < 5; i++) {
        final d = startDate.add(Duration(days: i));
        expect(med.isScheduledOnDate(d), isTrue, reason: 'Date $d should be scheduled');
        expect(provider.getRemindersForDate(d).length, 1);
      }
    });

    test('3. Medication starts next week: no earlier dates show Missing or scheduled', () {
      final nextWeek = DateTime(2026, 11, 14); // Next Saturday

      final med = Reminder(
        id: 'med_future',
        name: 'Antibiotic Course',
        dosage: '250mg',
        time: const TimeOfDay(hour: 9, minute: 0),
        isAfterFood: false,
        section: 'Morning',
        selectedDays: [0, 1, 2, 3, 4, 5, 6],
        createdAt: testNow,
        startDate: nextWeek,
      );
      provider.addReminder(med);

      // Today and past dates are not scheduled
      expect(med.isScheduledOnDate(DateTime(2026, 11, 7)), isFalse);
      expect(med.isScheduledOnDate(DateTime(2026, 11, 6)), isFalse);
      expect(provider.getRemindersForDate(DateTime(2026, 11, 7)), isEmpty);
      expect(provider.getDayStatus(DateTime(2026, 11, 7), referenceNow: testNow), DayMedicationStatus.none);

      expect(
        provider.getDoseStatus(med, DateTime(2026, 11, 7), referenceNow: testNow),
        DoseStatus.notScheduled,
      );
      expect(
        provider.getDoseStatus(med, DateTime(2026, 11, 6), referenceNow: testNow),
        DoseStatus.notScheduled,
      );

      // Next week IS scheduled
      expect(med.isScheduledOnDate(nextWeek), isTrue);
      expect(provider.getRemindersForDate(nextWeek).length, 1);
    });

    test('4. Medication has an end date: dates after end date are not scheduled', () {
      final startDate = DateTime(2026, 11, 1);
      final endDate = DateTime(2026, 11, 5); // Ended 2 days ago

      final med = Reminder(
        id: 'med_ended',
        name: 'Steroid Taper',
        dosage: '10mg',
        time: const TimeOfDay(hour: 8, minute: 0),
        isAfterFood: true,
        section: 'Morning',
        selectedDays: [0, 1, 2, 3, 4, 5, 6],
        createdAt: startDate,
        startDate: startDate,
        endDate: endDate,
      );
      provider.addReminder(med);

      // Scheduled on or before end date
      expect(med.isScheduledOnDate(DateTime(2026, 11, 5)), isTrue);

      // Dates after end date are NOT scheduled
      final afterEnd = DateTime(2026, 11, 6);
      final afterEnd2 = DateTime(2026, 11, 7);
      expect(med.isScheduledOnDate(afterEnd), isFalse);
      expect(med.isScheduledOnDate(afterEnd2), isFalse);

      expect(provider.getRemindersForDate(afterEnd), isEmpty);
      expect(provider.getRemindersForDate(afterEnd2), isEmpty);

      expect(
        provider.getDoseStatus(med, afterEnd, referenceNow: testNow),
        DoseStatus.notScheduled,
      );
      expect(
        provider.getDoseStatus(med, afterEnd2, referenceNow: testNow),
        DoseStatus.notScheduled,
      );
    });

    test('5. Adherence calculations exclude all unscheduled dates and prior dates', () {
      // Medication started 5 days ago (Nov 2)
      final startDate = DateTime(2026, 11, 2);

      final med = Reminder(
        id: 'med_adh',
        name: 'Atorvastatin',
        dosage: '20mg',
        time: const TimeOfDay(hour: 8, minute: 0),
        isAfterFood: true,
        section: 'Morning',
        selectedDays: [0, 1, 2, 3, 4, 5, 6],
        createdAt: startDate,
        startDate: startDate,
      );
      provider.addReminder(med);

      // Mark 4 out of 5 eligible days as taken (Nov 2, 3, 4, 5 taken, Nov 6 missed)
      for (int i = 0; i < 4; i++) {
        final d = startDate.add(Duration(days: i));
        provider.confirmIntake('med_adh', date: d);
      }

      // Range covers 30 days back (Oct 8 to Nov 6)
      // Days Oct 8 to Nov 1 MUST be excluded and not penalize adherence!
      final adh = provider.calculateAdherence(
        startDate: DateTime(2026, 10, 8),
        endDate: DateTime(2026, 11, 6),
        reminderId: 'med_adh',
        referenceNow: testNow,
      );

      // 4 completed out of 5 scheduled days = 80.0%
      expect(adh, closeTo(80.0, 0.01));
      expect(provider.getAdherenceRate(
        startDate: DateTime(2026, 10, 8),
        endDate: DateTime(2026, 11, 6),
        reminderId: 'med_adh',
        referenceNow: testNow,
      ), closeTo(0.80, 0.001));

      // If all 5 were taken -> 100%
      provider.confirmIntake('med_adh', date: DateTime(2026, 11, 6));
      final adh100 = provider.calculateAdherence(
        startDate: DateTime(2026, 10, 8),
        endDate: DateTime(2026, 11, 6),
        reminderId: 'med_adh',
        referenceNow: testNow,
      );
      expect(adh100, closeTo(100.0, 0.01));
    });

    test('6. Never generates dose occurrences before medication start date', () {
      final startDate = DateTime(2026, 11, 7);
      final med = Reminder(
        id: 'med_clean',
        name: 'Omeprazole',
        dosage: '20mg',
        time: const TimeOfDay(hour: 7, minute: 30),
        isAfterFood: false,
        section: 'Morning',
        selectedDays: [0, 1, 2, 3, 4, 5, 6],
        createdAt: testNow,
        startDate: startDate,
      );
      provider.addReminder(med);

      // Querying dose status on prior dates must NOT create records
      final pastDate = DateTime(2026, 11, 3);
      final status = provider.getDoseStatus(med, pastDate, referenceNow: testNow);
      expect(status, DoseStatus.notScheduled);

      // Also getOccurrence for unscheduled dates does not persist invalid records
      final occ = provider.getOccurrence(med.id, pastDate);
      expect(occ.calculateStatus(med, referenceTime: testNow), DoseStatus.notScheduled);
    });

    test('7. Cleanup of corrupted legacy records before start date preserves taken records', () async {
      final prefs = await SharedPreferences.getInstance();

      final startDate = DateTime(2026, 11, 5);
      final med = Reminder(
        id: 'med_legacy',
        name: 'Thyroxine',
        dosage: '75mcg',
        time: const TimeOfDay(hour: 6, minute: 30),
        isAfterFood: false,
        section: 'Morning',
        selectedDays: [0, 1, 2, 3, 4, 5, 6],
        createdAt: startDate,
        startDate: startDate,
      );

      // Create simulated legacy stored occurrences:
      // - 2026-11-01: invalid phantom missed occurrence before start date (should be cleaned up)
      // - 2026-11-02: legitimate retrospective taken occurrence before start date (MUST be preserved)
      // - 2026-11-06: valid scheduled occurrence within active range (MUST be preserved)
      final storedOccurrences = {
        'med_legacy_2026-11-01': {
          'reminderId': 'med_legacy',
          'dateString': '2026-11-01',
          'isTaken': false,
          'isExplicitlyMissed': true,
        },
        'med_legacy_2026-11-02': {
          'reminderId': 'med_legacy',
          'dateString': '2026-11-02',
          'isTaken': true,
          'takenAt': DateTime(2026, 11, 2, 7, 0).toIso8601String(),
          'isExplicitlyMissed': false,
        },
        'med_legacy_2026-11-06': {
          'reminderId': 'med_legacy',
          'dateString': '2026-11-06',
          'isTaken': true,
          'takenAt': DateTime(2026, 11, 6, 6, 35).toIso8601String(),
          'isExplicitlyMissed': false,
        },
      };

      await prefs.setString('reminders', jsonEncode([med.toJson()]));
      await prefs.setString('dose_occurrences', jsonEncode(storedOccurrences));

      // Reload provider from SharedPreferences
      final freshProvider = ReminderProvider();
      await Future.delayed(const Duration(milliseconds: 50));
      await freshProvider.checkDailyReset(referenceNow: testNow);

      final loadedMed = freshProvider.reminders.firstWhere((r) => r.id == 'med_legacy');

      // Nov 1 (phantom missed) cleaned up: status is notScheduled, not missed!
      expect(
        freshProvider.getDoseStatus(loadedMed, DateTime(2026, 11, 1), referenceNow: testNow),
        DoseStatus.notScheduled,
      );

      // Nov 2 (legitimate taken retrospective record) PRESERVED!
      expect(
        freshProvider.getDoseStatus(loadedMed, DateTime(2026, 11, 2), referenceNow: testNow),
        DoseStatus.taken,
      );
      expect(
        freshProvider.getDoseTakenAt(loadedMed.id, DateTime(2026, 11, 2)),
        isNotNull,
      );

      // Nov 6 (within schedule) PRESERVED!
      expect(
        freshProvider.getDoseStatus(loadedMed, DateTime(2026, 11, 6), referenceNow: testNow),
        DoseStatus.taken,
      );

      freshProvider.dispose();
    });

    test('8. Snooze and retrospective confirmation functionality works seamlessly', () {
      final startDate = DateTime(2026, 11, 7);
      final med = Reminder(
        id: 'med_snooze',
        name: 'Eye Drops',
        dosage: '2 drops',
        time: const TimeOfDay(hour: 9, minute: 55), // 5 mins ago at 10:00 -> Due Now
        isAfterFood: true,
        section: 'Morning',
        selectedDays: [0, 1, 2, 3, 4, 5, 6],
        createdAt: testNow,
        startDate: startDate,
      );
      provider.addReminder(med);

      final today = DateTime(2026, 11, 7);

      // Dose is pending (Due Now) at 10:00
      expect(
        provider.getDoseStatus(med, today, referenceNow: testNow),
        DoseStatus.pending,
      );

      // Snooze for 15 minutes
      provider.snoozeDose('med_snooze', date: today, duration: const Duration(minutes: 15));

      // At 10:05 (during snooze window) -> Snoozed
      final duringSnooze = DateTime(2026, 11, 7, 10, 5);
      expect(
        provider.getDoseStatus(med, today, referenceNow: duringSnooze),
        DoseStatus.snoozed,
      );
      expect(DoseStatus.snoozed.displayName, 'Snoozed');

      // Day status during snooze is upcoming (amber), NOT missed
      expect(
        provider.getDayStatus(today, referenceNow: duringSnooze),
        DayMedicationStatus.upcoming,
      );

      // Retrospective intake confirmation
      provider.confirmIntake('med_snooze', date: today);
      expect(
        provider.getDoseStatus(med, today, referenceNow: duringSnooze),
        DoseStatus.taken,
      );
    });

    test('9. Date boundaries, leap years, and timezone handling normalize correctly', () {
      // Leap day start date: Feb 29, 2024
      final leapStart = DateTime(2024, 2, 29);
      final leapMed = Reminder(
        id: 'med_leap',
        name: 'Vitamin D',
        dosage: '1000IU',
        time: const TimeOfDay(hour: 12, minute: 0),
        isAfterFood: true,
        section: 'Noon',
        selectedDays: [3], // Thursday (Feb 29, 2024 was Thursday)
        createdAt: leapStart,
        startDate: leapStart,
      );

      expect(leapMed.isScheduledOnDate(DateTime(2024, 2, 29)), isTrue);
      // Feb 28, 2024 (day before) is NOT scheduled
      expect(leapMed.isScheduledOnDate(DateTime(2024, 2, 28)), isFalse);

      // Month crossover boundary: Oct 31 to Nov 1
      final oct31 = DateTime(2026, 10, 31, 23, 59, 59);
      final nov1 = DateTime(2026, 11, 1, 0, 0, 0);

      expect(DoseOccurrence.toDateKey(oct31), '2026-10-31');
      expect(DoseOccurrence.toDateKey(nov1), '2026-11-01');

      // UTC DateTime instance normalizes correctly to local calendar date
      final utcDate = DateTime.utc(2026, 11, 7, 12, 0);
      final localDate = DateTime(2026, 11, 7, 12, 0);
      expect(DoseOccurrence.toDateKey(utcDate), DoseOccurrence.toDateKey(localDate));
    });
  });
}

