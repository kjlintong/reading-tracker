import 'package:flutter_test/flutter_test.dart';
import 'package:reading_tracker/providers.dart';
import 'package:reading_tracker/services/auto_backup.dart';
import 'package:reading_tracker/services/auto_report_service.dart';
import 'package:reading_tracker/services/auto_shelve.dart';

void main() {
  group('启动设置装载键（P1-03）', () {
    test('覆盖 search_* 与自动搁置/自动备份键，不漏装载', () {
      for (final k in [
        'search_key',
        'search_endpoint',
        'search_headers',
        AutoShelve.enabledKey,
        AutoBackup.enabledKey,
        AutoBackup.intervalKey,
      ]) {
        expect(settingKeysForLoad, contains(k), reason: '漏装载 $k');
      }
    });

    test('无重复键', () {
      expect(settingKeysForLoad.toSet().length, settingKeysForLoad.length);
    });
  });

  group('自动报告默认关闭', () {
    test('从未设置（null）默认关', () {
      expect(AutoReportPlanner.isEnabled(null), isFalse);
    });
    test("'0' 与其它值都关，只有 '1' 开", () {
      expect(AutoReportPlanner.isEnabled('0'), isFalse);
      expect(AutoReportPlanner.isEnabled('true'), isFalse);
      expect(AutoReportPlanner.isEnabled(''), isFalse);
      expect(AutoReportPlanner.isEnabled('1'), isTrue);
    });
  });
}
