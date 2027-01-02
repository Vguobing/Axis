import 'package:axis_client/local_project_preview_flow.dart';
import 'package:axis_client/local_project_preview_qa_main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'unknown or failed preview requires exit and never claims revocation',
    () {
      final status = localPreviewQACompletion(
        LocalProjectPreviewOutcome.failed,
      );
      expect(status.requiresExit, isTrue);
      expect(status.message, contains('无法确认'));
      expect(status.message, contains('关闭此独立验证程序'));
      expect(status.message, isNot(contains('已经撤销')));
      expect(status.message, isNot(contains('没有保留')));
    },
  );

  test(
    'only definite completion permits another independently verified visit',
    () {
      for (final outcome in [
        LocalProjectPreviewOutcome.closed,
        LocalProjectPreviewOutcome.cancelled,
        LocalProjectPreviewOutcome.changed,
      ]) {
        final status = localPreviewQACompletion(outcome);
        expect(status.requiresExit, isFalse, reason: outcome.name);
        expect(status.message, contains('撤销已确认'), reason: outcome.name);
      }
    },
  );
}
