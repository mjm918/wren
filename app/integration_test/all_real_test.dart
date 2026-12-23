// Every test that runs the real app against real servers, in one app start
// (one build instead of three).
//
//   flutter test integration_test/all_real_test.dart -d macos
//
// The call test also needs the whole local server and its sign-up code
// (see real_call_test.dart); without the code it is skipped.
import 'real_ai_test.dart' as ai;
import 'real_call_test.dart' as call;
import 'real_chat_test.dart' as chat;
import 'real_files_test.dart' as files;
import 'real_search_test.dart' as search;
import 'real_share_test.dart' as share;
import 'real_docs_live_test.dart' as live;
import 'real_team_test.dart' as team;

void main() {
  chat.main();
  team.main();
  files.main();
  share.main();
  live.main();
  search.main();
  ai.main();
  call.main();
}
