import 'package:freebie_radar/auth_links.dart';

/// 按顺序吐出「已经到达 App」的回调链接；没有就返回 null。
class FakeAuthLinkSource implements AuthLinkSource {
  FakeAuthLinkSource([List<Uri>? links]) : _queue = [...?links];

  final List<Uri> _queue;
  int calls = 0;

  @override
  Future<Uri?> takePending() async {
    calls += 1;
    return _queue.isEmpty ? null : _queue.removeAt(0);
  }
}
