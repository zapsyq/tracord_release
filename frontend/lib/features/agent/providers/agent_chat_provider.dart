import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/agent_service.dart';

/// 单条聊天消息
class ChatMsg {
  final String text;
  final bool isUser;
  final Map<String, dynamic>? plan; // 行程卡片数据(来自⟦PLAN⟧JSON, 只有AI消息可能有)
  final bool pending; // AI占位消息: 已发出请求, 等服务器回复
  final String? retryQuery; // 失败消息保存原问题, 用于"点击重试"

  const ChatMsg({
    required this.text,
    required this.isUser,
    this.plan,
    this.pending = false,
    this.retryQuery,
  });

  Map<String, dynamic> toJson() => {
        'text': text,
        'isUser': isUser,
        if (plan != null) 'plan': plan,
        if (pending) 'pending': true,
        if (retryQuery != null) 'retryQuery': retryQuery,
      };
  factory ChatMsg.fromJson(Map<String, dynamic> json) => ChatMsg(
        text: json['text'] as String,
        isUser: json['isUser'] as bool,
        plan: json['plan'] is Map<String, dynamic> ? json['plan'] as Map<String, dynamic> : null,
        pending: json['pending'] == true,
        retryQuery: json['retryQuery'] as String?,
      );
}

/// 智能体会话状态, 由地图页持有(不是聊天页):
/// 返回地图页只是销毁界面, 请求和回复在后台继续跑完并落盘, 重新进入能接着看。
/// 发消息后后端返回任务编号并落盘; 退桌面/杀后台/重开 App 都会凭编号接着取结果。
class AgentChatProvider extends ChangeNotifier {
  final AgentService service;
  AgentChatProvider(this.service);

  //聊天记录按账号隔离: agent_chat_messages_<用户ID>, 换账号看不到别人的记录
  static const _storagePrefix = 'agent_chat_messages_';
  int _userId = 0;
  String get _storageKey => '$_storagePrefix$_userId';
  String get _pendingKey => 'agent_chat_pending_$_userId';

  static const _pollInterval = Duration(seconds: 1);
  // 后端结果保留 30 分钟, 客户端轮询最长也等这么久
  static const _maxWait = Duration(minutes: 30);

  static const _networkErrorText = '连接不上服务器，请检查网络后再试';
  static const _interruptedText = '上次回复中断了';
  static const _expiredText = '这条回复已失效（可能服务重启过），请重试';
  static const _timeoutText = '等太久没等到回复，请重试';
  static const _serverErrorText = '生成回复时出了点问题，请重试';

  final messages = <ChatMsg>[];
  bool _loading = false;
  bool get loading => _loading;
  bool _loaded = false;
  bool get loaded => _loaded;
  bool _loadStarted = false;
  bool _disposed = false;

  // 正在等待的一轮问答
  String? _pendingId;
  int _pendingStartedAt = 0;
  // clear() 时递增, 让还在跑的旧请求/轮询作废
  int _epoch = 0;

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
    // 恢复上次没取完的任务编号
    final pendingRaw = prefs.getString(_pendingKey);
    if (pendingRaw != null) {
      try {
        final p = json.decode(pendingRaw) as Map<String, dynamic>;
        _pendingId = p['id'] as String?;
        _pendingStartedAt = (p['startedAt'] as num?)?.toInt() ?? 0;
      } catch (_) {}
    }

    bool resume = false;
    bool needPersist = false;
    if (messages.isNotEmpty) {
      final last = messages.last;
      // 最后一条是空AI气泡: 要么接着等结果, 要么标成可重试(兼容旧版留下的永久"...")
      if (!last.isUser && last.text.isEmpty && last.plan == null) {
        if (_pendingId != null) {
          resume = true;
          _loading = true;
        } else {
          messages[messages.length - 1] = ChatMsg(
            text: _interruptedText,
            isUser: false,
            retryQuery: _queryBeforeLast(),
          );
          needPersist = true;
        }
      } else if (_pendingId != null) {
        _pendingId = null;
        _pendingStartedAt = 0;
        await prefs.remove(_pendingKey);
      }
    } else if (_pendingId != null) {
      _pendingId = null;
      _pendingStartedAt = 0;
      await prefs.remove(_pendingKey);
    }

    _loaded = true;
    _notify();
    if (resume) {
      unawaited(_pollJob(messages.length - 1, _queryBeforeLast()));
    } else if (needPersist) {
      unawaited(_persist());
    }
  }

  String? _queryBeforeLast() {
    if (messages.length < 2) return null;
    final prev = messages[messages.length - 2];
    return prev.isUser ? prev.text : null;
  }

  Future<void> send(String text, {bool addUserMsg = true}) async {
    if (text.isEmpty || _loading) return;
    final epoch = _epoch;
    if (addUserMsg) messages.add(ChatMsg(text: text, isUser: true));
    messages.add(const ChatMsg(text: '', isUser: false, pending: true));
    _loading = true;
    _pendingStartedAt = DateTime.now().millisecondsSinceEpoch;
    _notify();
    await _persist();

    try {
      final id = await service.startChat(text);
      if (_disposed || epoch != _epoch) return;
      _pendingId = id;
      await _persistPending();
      if (_disposed || epoch != _epoch) return;
      await _pollJob(messages.length - 1, text);
    } catch (_) {
      if (_disposed || epoch != _epoch) return;
      await _finishFailure(messages.length - 1, _networkErrorText, text);
    }
  }

  // 轮询后台任务直到出结果; 网络抖动(退后台被断网)不立刻判失败, 下一轮再试
  Future<void> _pollJob(int aiIndex, String? query) async {
    final id = _pendingId;
    if (id == null) return;
    final startedAt = _pendingStartedAt > 0
        ? _pendingStartedAt
        : DateTime.now().millisecondsSinceEpoch;
    final deadline = startedAt + _maxWait.inMilliseconds;
    while (true) {
      if (_disposed || _pendingId != id) return;
      var finished = false;
      try {
        final result = await service.fetchResult(id);
        if (_disposed || _pendingId != id) return;
        if (result.status == ChatJobStatus.done) {
          await _finishSuccess(aiIndex, result.text ?? '');
          finished = true;
        } else if (result.status == ChatJobStatus.error) {
          await _finishFailure(aiIndex, result.text ?? _serverErrorText, query);
          finished = true;
        } else if (result.status == ChatJobStatus.expired) {
          await _finishFailure(aiIndex, _expiredText, query);
          finished = true;
        }
      } on DioException {
        // 断网/后台限制联网: 继续等
      } catch (_) {
        // 其他临时异常: 继续等
      }
      if (finished) return;
      if (DateTime.now().millisecondsSinceEpoch >= deadline) {
        await _finishFailure(aiIndex, _timeoutText, query);
        return;
      }
      await Future.delayed(_pollInterval);
    }
  }

  Future<void> _finishSuccess(int aiIndex, String raw) async {
    Map<String, dynamic>? plan;
    var finalText = raw;
    if (raw.contains(_planStart)) {
      plan = _extractPlan(raw);
      finalText = plan != null ? _stripPlan(raw) : _planBrokenText;
    }
    if (aiIndex >= 0 && aiIndex < messages.length) {
      messages[aiIndex] = ChatMsg(text: finalText, isUser: false, plan: plan);
    }
    _pendingId = null;
    _pendingStartedAt = 0;
    _loading = false;
    _notify();
    await _persistPending();
    await _persist();
  }

  Future<void> _finishFailure(int aiIndex, String text, String? query) async {
    if (aiIndex >= 0 && aiIndex < messages.length) {
      messages[aiIndex] = ChatMsg(text: text, isUser: false, retryQuery: query);
    }
    _pendingId = null;
    _pendingStartedAt = 0;
    _loading = false;
    _notify();
    await _persistPending();
    await _persist();
  }

  // 重试失败的那条: 去掉失败气泡, 用原问题重发(不重复加用户气泡)
  Future<void> retry(ChatMsg msg) async {
    final q = msg.retryQuery;
    if (q == null || _loading) return;
    messages.remove(msg);
    await _persist();
    await send(q, addUserMsg: false);
  }

  //清空聊天记录: 清内存+删本地存储, 作废正在等待的任务
  Future<void> clear() async {
    _epoch++;
    _pendingId = null;
    _pendingStartedAt = 0;
    _loading = false;
    messages.clear();
    _notify();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_storageKey);
    await prefs.remove(_pendingKey);
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_storageKey, json.encode(messages.map((m) => m.toJson()).toList()));
  }

  Future<void> _persistPending() async {
    final prefs = await SharedPreferences.getInstance();
    if (_pendingId == null) {
      await prefs.remove(_pendingKey);
    } else {
      await prefs.setString(
        _pendingKey,
        json.encode({'id': _pendingId, 'startedAt': _pendingStartedAt}),
      );
    }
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