import 'package:flutter/material.dart';
import '../../../core/theme/app_theme.dart';
import '../providers/agent_chat_provider.dart';
import '../widgets/itinerary_card.dart';

class AgentChatPage extends StatefulWidget {
  final AgentChatProvider provider;
  const AgentChatPage({super.key, required this.provider});

  @override
  State<AgentChatPage> createState() => _AgentChatPageState();
}

class _AgentChatPageState extends State<AgentChatPage> {
  final _scrollCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    // 会话状态在 Provider 里, 本页只负责显示:
    // 返回地图页时页面销毁, 请求和回复仍在后台继续
    widget.provider.addListener(_onChanged);
    widget.provider.load();
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    _scrollDown();
  }

  @override
  void dispose() {
    widget.provider.removeListener(_onChanged);
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _scrollDown() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(_scrollCtrl.position.maxScrollExtent,
            duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    });
  }

  //清空聊天记录: 弹确认框, 确认后清内存+删本地存储
  Future<void> _clearChat() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: AppColors.black, width: 2),
        ),
        title: const Text('清空聊天记录',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: AppColors.black)),
        content: const Text('确定要删除所有聊天记录吗？删除后无法恢复。',
            style: TextStyle(fontSize: 14, color: AppColors.greyText)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消', style: TextStyle(color: AppColors.greyText)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除',
                style: TextStyle(color: AppColors.black, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
    if (sure == true) await widget.provider.clear();
  }

  @override
  Widget build(BuildContext context) {
    final provider = widget.provider;
    if (!provider.loaded) {
      return const Scaffold(body: Center(child: CircularProgressIndicator(color: Colors.black)));
    }
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _HeaderBar(onClearChat: _clearChat),
            Expanded(
              child: _ChatList(
                messages: provider.messages,
                scrollCtrl: _scrollCtrl,
                loading: provider.loading,
                onRetry: provider.retry,
              ),
            ),
            _InputBar(loading: provider.loading, onSend: provider.send),
          ],
        ),
      ),
    );
  }
}

class _HeaderBar extends StatelessWidget {
  final VoidCallback onClearChat;
  const _HeaderBar({required this.onClearChat});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: const BoxDecoration(
        color: AppColors.white,
        border: Border(bottom: BorderSide(color: AppColors.black, width: 2)),
      ),
      child: Row(
        children: [
          GestureDetector(
            onTap: () => Navigator.of(context).pop(),
            child: const Icon(Icons.arrow_back, color: AppColors.black),
          ),
          const SizedBox(width: 16),
          const Text('迹录',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: AppColors.black)),
          const Spacer(),
          // 清空聊天记录(扫把)
          GestureDetector(
            onTap: onClearChat,
            child: const Icon(Icons.cleaning_services_outlined, size: 22, color: AppColors.black),
          ),
        ],
      ),
    );
  }
}

class _ChatList extends StatelessWidget {
  final List<ChatMsg> messages;
  final ScrollController scrollCtrl;
  final bool loading;
  final Future<void> Function(ChatMsg msg) onRetry;
  const _ChatList({
    required this.messages,
    required this.scrollCtrl,
    required this.loading,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      controller: scrollCtrl,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      itemCount: messages.length,
      itemBuilder: (_, i) {
        final msg = messages[i];
        // 只有最后一条、且当前没在等待时才显示"点击重试"
        final canRetry = !loading && i == messages.length - 1 && msg.retryQuery != null;
        return _Bubble(msg: msg, onRetry: canRetry ? () => onRetry(msg) : null);
      },
    );
  }
}

class _Bubble extends StatelessWidget {
  final ChatMsg msg;
  final VoidCallback? onRetry;
  const _Bubble({required this.msg, this.onRetry});

  @override
  Widget build(BuildContext context) {
    // 带行程数据的AI消息: 渲染成整行占满的时间轴卡片, 不套普通气泡
    if (msg.plan != null) {
      return Container(
        margin: const EdgeInsets.only(bottom: 12),
        child: ItineraryCard(plan: msg.plan!),
      );
    }
    return Align(
      alignment: msg.isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        constraints: const BoxConstraints(maxWidth: 300),
        decoration: BoxDecoration(
          color: msg.isUser ? AppColors.black : AppColors.white,
          border: Border.all(color: AppColors.black, width: 2),
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(16),
            topRight: const Radius.circular(16),
            bottomLeft: msg.isUser ? const Radius.circular(16) : const Radius.circular(4),
            bottomRight: msg.isUser ? const Radius.circular(4) : const Radius.circular(16),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              msg.text.isEmpty ? '...' : msg.text,
              style: TextStyle(
                fontSize: 16,
                color: msg.isUser ? AppColors.white : AppColors.black,
              ),
            ),
            if (onRetry != null)
              GestureDetector(
                onTap: onRetry,
                behavior: HitTestBehavior.opaque,
                child: const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text(
                    '点击重试',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: AppColors.black,
                      decoration: TextDecoration.underline,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _InputBar extends StatefulWidget {
  final bool loading;
  final Future<void> Function(String text) onSend;
  const _InputBar({required this.loading, required this.onSend});

  @override
  State<_InputBar> createState() => _InputBarState();
}

class _InputBarState extends State<_InputBar> {
  final _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _send() {
    final text = _ctrl.text.trim();
    if (text.isEmpty) return;
    _ctrl.clear();
    widget.onSend(text);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: const BoxDecoration(
        color: AppColors.white,
        border: Border(top: BorderSide(color: AppColors.black, width: 2)),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _ctrl,
              style: const TextStyle(fontSize: 14, color: AppColors.black),
              decoration: const InputDecoration(
                hintText: '输入消息...',
                filled: true,
                fillColor: AppColors.greyLight,
                contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(8)),
                  borderSide: BorderSide(color: AppColors.greyMedium, width: 1.5),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(8)),
                  borderSide: BorderSide(color: AppColors.greyMedium, width: 1.5),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(8)),
                  borderSide: BorderSide(color: AppColors.black, width: 1.5),
                ),
                hintStyle: TextStyle(color: AppColors.greyMedium, fontSize: 14),
              ),
              onSubmitted: (_) => _send(),
            ),
          ),
          const SizedBox(width: 12),
          GestureDetector(
            onTap: widget.loading ? null : _send,
            child: Container(
              width: 40,
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AppColors.black,
                shape: BoxShape.circle,
                boxShadow: const [BoxShadow(color: Color(0x0A000000), offset: Offset(0, 1), blurRadius: 8)],
              ),
              child: widget.loading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.white),
                    )
                  : const Icon(Icons.send, color: AppColors.white, size: 18),
            ),
          ),
        ],
      ),
    );
  }
}
