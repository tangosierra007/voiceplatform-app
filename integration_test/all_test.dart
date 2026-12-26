// Every suite in one build, for tool/ios/handset/run.sh.
import 'calls_test.dart' as calls;
import 'dark_test.dart' as dark;
import 'emergency_test.dart' as emergency;
import 'launcher_guard_test.dart' as launcher_guard;
import 'lists_test.dart' as lists;
import 'me_test.dart' as me;
import 'sign_in_test.dart' as sign_in;

void main() {
  // First: nothing else may run if this can fail.
  launcher_guard.main();
  sign_in.main();
  calls.main();
  emergency.main();
  lists.main();
  me.main();
  dark.main();
}
