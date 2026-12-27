// The same suites on a computer, with no phone, as ordinary widget tests:
//
//   TZ=Australia/Melbourne flutter test tool/ios/handset/on_host.dart \
//     --dart-define=VP_OUT=build/ios-handset/host
//
// It is here and not in integration_test/ because Flutter wants a device for
// any file there.
import '../../../integration_test/all_test.dart' as suites;

void main() => suites.main();
