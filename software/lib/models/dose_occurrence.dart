import 'reminder.dart';

enum DoseStatus {
  upcoming,
  pending,
  taken,
  missed,
  skipped,
  snoozed,
  notScheduled;

  String get displayName {
    switch (this) {
      case DoseStatus.upcoming:
        return 'Upcoming';
      case DoseStatus.pending:
        return 'Due Now';
      case DoseStatus.taken:
        return 'Taken';
      case DoseStatus.missed:
        return 'Missed';
      case DoseStatus.skipped:
        return 'Skipped';
      case DoseStatus.snoozed:
        return 'Snoozed';
      case DoseStatus.notScheduled:
        return 'Not Scheduled';
    }
  }
}

/// Represents an individual dose instance scheduled for a specific calendar date.
class DoseOccurrence {
  final String reminderId;
  final String dateString; // YYYY-MM-DD
  bool isTaken;
  DateTime? takenAt;
  bool isExplicitlyMissed;
  bool isSkipped;
  String? skipReason;
  bool isSnoozed;
  DateTime? snoozedUntil;

  DoseOccurrence({
    required this.reminderId,
    required this.dateString,
    this.isTaken = false,
    this.takenAt,
    this.isExplicitlyMissed = false,
    this.isSkipped = false,
    this.skipReason,
    this.isSnoozed = false,
    this.snoozedUntil,
  });

  String get id => '${reminderId}_$dateString';

  static String toDateKey(DateTime dt) {
    final local = dt.toLocal();
    final year = local.year.toString().padLeft(4, '0');
    final month = local.month.toString().padLeft(2, '0');
    final day = local.day.toString().padLeft(2, '0');
    return '$year-$month-$day';
  }

  /// Calculates the dose status using current local time (or provided [referenceTime]).
  ///
  /// Status transitions:
  /// - [DoseStatus.taken]: Marked taken by user action.
  /// - [DoseStatus.skipped]: Marked skipped by user action.
  /// - [DoseStatus.notScheduled]: Dose date is before reminder start date, after end date, or not on a scheduled weekday.
  /// - [DoseStatus.snoozed]: Temporarily snoozed by user action.
  /// - [DoseStatus.missed]: If scheduled date is before today and not taken, or today past 15-min window without intake.
  /// - [DoseStatus.pending]: Today between scheduled time and scheduled time + 15 mins.
  /// - [DoseStatus.upcoming]: Scheduled in the future (future date or later today).
  DoseStatus calculateStatus(Reminder reminder, {DateTime? referenceTime}) {
    if (isTaken) {
      return DoseStatus.taken;
    }
    if (isSkipped) {
      return DoseStatus.skipped;
    }

    final now = referenceTime ?? DateTime.now();

    // Verify if this dose date is scheduled according to the reminder's schedule and bounds
    final parts = dateString.split('-');
    if (parts.length == 3) {
      final y = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      final d = int.tryParse(parts[2]);
      if (y != null && m != null && d != null) {
        final occDate = DateTime(y, m, d);
        if (!reminder.isScheduledOnDate(occDate)) {
          return DoseStatus.notScheduled;
        }
      }
    }

    if (isSnoozed && snoozedUntil != null && now.isBefore(snoozedUntil!)) {
      return DoseStatus.snoozed;
    }

    final todayKey = toDateKey(now);

    // Past date not taken -> Missed (only for eligible scheduled doses)
    if (dateString.compareTo(todayKey) < 0) {
      return DoseStatus.missed;
    }

    // Future date -> Upcoming
    if (dateString.compareTo(todayKey) > 0) {
      return DoseStatus.upcoming;
    }

    // Date is today
    final scheduledToday = DateTime(
      now.year,
      now.month,
      now.day,
      reminder.time.hour,
      reminder.time.minute,
    );

    final diffMinutes = now.difference(scheduledToday).inMinutes;

    if (diffMinutes < 0) {
      return DoseStatus.upcoming;
    } else if (diffMinutes <= 15) {
      return DoseStatus.pending;
    } else {
      return DoseStatus.missed;
    }
  }

  Map<String, dynamic> toMap() {
    return {
      'reminderId': reminderId,
      'dateString': dateString,
      'isTaken': isTaken,
      'takenAt': takenAt?.toIso8601String(),
      'isExplicitlyMissed': isExplicitlyMissed,
      'isSkipped': isSkipped,
      'skipReason': skipReason,
      'isSnoozed': isSnoozed,
      'snoozedUntil': snoozedUntil?.toIso8601String(),
    };
  }

  factory DoseOccurrence.fromMap(Map<String, dynamic> map) {
    return DoseOccurrence(
      reminderId: map['reminderId'] as String,
      dateString: map['dateString'] as String,
      isTaken: map['isTaken'] as bool? ?? false,
      takenAt: map['takenAt'] != null
          ? DateTime.tryParse(map['takenAt'] as String)
          : null,
      isExplicitlyMissed: map['isExplicitlyMissed'] as bool? ?? false,
      isSkipped: map['isSkipped'] as bool? ?? false,
      skipReason: map['skipReason'] as String?,
      isSnoozed: map['isSnoozed'] as bool? ?? false,
      snoozedUntil: map['snoozedUntil'] != null
          ? DateTime.tryParse(map['snoozedUntil'] as String)
          : null,
    );
  }
}
