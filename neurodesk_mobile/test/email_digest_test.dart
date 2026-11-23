import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/features/tools/views/email_digest_ui.dart';

void main() {
  test('describes each recurrence in words', () {
    expect(describeEmailSchedule({'frequency': 'daily', 'run_time': '08:00', 'date_strategy': 'yesterday'}), 'Every day at 08:00 · Yesterday');
    expect(describeEmailSchedule({'frequency': 'weekdays', 'run_time': '08:00', 'date_strategy': 'last_7_days'}), 'Weekdays at 08:00 · Last 7 days');
    expect(describeEmailSchedule({'frequency': 'weekly', 'weekdays': [4, 0], 'run_time': '17:00', 'date_strategy': 'current_week'}), 'Mon, Fri at 17:00 · This week');
    expect(describeEmailSchedule({'frequency': 'monthly', 'day_of_month': 1, 'run_time': '09:00', 'date_strategy': 'previous_month'}), 'Day 1 of each month at 09:00 · Last month');
  });
}
