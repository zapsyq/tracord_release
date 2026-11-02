import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/agent_service.dart';

/// 单条聊天消息
class ChatMsg {
  final String text;
  final bool isUser;
  final Map<String, dynamic>? plan; // 行程卡片数据(来自⟦PLAN⟧JSON, 只有AI消息可能有)

  const ChatMsg({required this.text, required this.isUser, this.plan});

  Map<String, dynamic> toJson() =>
      {'text': text, 'isUser': isUser, if (plan != null) 'plan': plan};
  factory ChatMsg.fromJson(Map<String, dynamic> json) => ChatMsg(
        text: json['text'] as String,
        isUser: json['isUser'] as bool,
        plan: json['plan'] is Map<String, dynamic> ? json['plan'] as Map<String, dynamic> : null,
      );
}

/// 智能体会话状态, 由地图页持有(不是聊天页):
/// 返回地图页只是销毁界面, 请求和回复在后台继续跑完并落盘, 重新进入能接着看
class AgentChatProvider extends ChangeNotifier {
  final AgentService service;
  AgentChatProvider(this.service);

  //聊天记录按账号隔离: agent_chat_messages_<用户ID>, 换账号看不到别人的记录
  static const _storagePrefix = 'agent_chat_messages_';
  int _userId = 0;
  String get _storageKey => '$_storagePrefix$_userId';

  final messages = <ChatMsg>[];
  bool _loading = false;
  bool get loading => _loading;
  bool _loaded = false;
  bool get loaded => _loaded;
  bool _loadStarted = false;
  bool _disposed = false;

  Future<void> load() async {
    if (_loaded || _loadStarted) return;
    _loadStarted = true;
    final prefs = await SharedPreferences.getInstance();
    _userId = prefs.getInt('user_id') ?? 0;
    // 清理旧版固定键名的残留(不区分账号, 属于脏数据)
    await prefs.remove('agent_chat_messages');
    final raw = prefs.getString(_storageKey);
    if (raw != null) {
      try {
        final list = json.decode(raw) as List<dynamic>;
        messages.addAll(list.map((e) => ChatMsg.fromJson(e as Map<String, dynamic>)));
      } catch (_) {}
    }
    _loaded = true;
    _notify();
  }

  Future<void> send(String text) async {
    if (text.isEmpty || _loading) return;
    messages.add(ChatMsg(text: text, isUser: true));
    messages.add(const ChatMsg(text: '', isUser: false));
    _loading = true;
    _notify();
    await _persist();

    try {
      final aiIndex = messages.length - 1;
      final buffer = StringBuffer();
      await for (final chunk in service.chat(text)) {
        buffer.write(chunk);
        // 实时显示时把行程数据段藏掉(哨兵没闭合就连同后面一起藏), 只露纯文本
        messages[aiIndex] = ChatMsg(text: _stripPlan(buffer.toString()), isUser: false);
        _notify();
      }
      // 流结束: 有行程标记就解析成卡片数据; 解析失败显示固定兜底话术(后端已无保底文本)
      final raw = buffer.toString();
      Map<String, dynamic>? plan;
      var finalText = raw;
      if (raw.contains(_planStart)) {
        plan = _extractPlan(raw);
        finalText = plan != null ? _stripPlan(raw) : _planBrokenText;
      }
      messages[aiIndex] = ChatMsg(text: finalText, isUser: false, plan: plan);
      _notify();
    } catch (_) {
      messages.removeLast();
      // 不糊原始报错(DioException 一长串), 给用户一句人话
      messages.add(const ChatMsg(text: '连接不上服务器，请检查网络后再试', isUser: false));
      _notify();
    }
    _loading = false;
    _notify();
    await _persist();
  }

  //清空聊天记录: 清内存+删本地存储
  Future<void> clear() async {
    messages.clear();
    _notify();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_storageKey);
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_storageKey, json.encode(messages.map((m) => m.toJson()).toList()));
  }

  void _notify() {
    // 页面已关(甚至已退出登录)时不能再通知监听者, 但请求本身可以继续跑完
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

// ---- 行程数据(哨兵包裹的JSON)处理 ----
const _planStart = '⟦PLAN⟧';
const _planEnd = '⟦/PLAN⟧';
// 行程JSON解析失败时的兜底话术(后端已无保底文本)
const _planBrokenText = '行程已生成，但展示出了点问题，请重新询问';

/// 去掉行程数据段只留正文; 哨兵没闭合时从 ⟦PLAN⟧ 截到末尾, 避免半截JSON闪现
String _stripPlan(String raw) {
  final start = raw.indexOf(_planStart);
  if (start == -1) return raw;
  final end = raw.indexOf(_planEnd, start);
  final head = raw.substring(0, start);
  if (end == -1) return head;
  return head + _stripPlan(raw.substring(end + _planEnd.length));
}

/// 从文本里抠出行程JSON并解析; 没有/解析失败返回 null
Map<String, dynamic>? _extractPlan(String raw) {
  final start = raw.indexOf(_planStart);
  if (start == -1) return null;
  final end = raw.indexOf(_planEnd, start);
  if (end == -1) return null;
  try {
    final decoded = json.decode(raw.substring(start + _planStart.length, end));
    return decoded is Map<String, dynamic> ? decoded : null;
  } catch (_) {
    return null;
  }
}
