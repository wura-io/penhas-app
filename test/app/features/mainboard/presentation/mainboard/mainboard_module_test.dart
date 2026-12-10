import 'package:flutter_modular/flutter_modular.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:penhas/app/features/feed/domain/usecases/feed_use_cases.dart';
import 'package:penhas/app/features/mainboard/presentation/mainboard/mainboard_module.dart';

void main() {
  test('mainboard binds only one session-observing feed instance', () {
    expect(
        MainboardModule().binds.whereType<Bind<FeedUseCases>>(), hasLength(1));
  });
}
