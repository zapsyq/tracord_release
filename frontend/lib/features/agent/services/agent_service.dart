import 'package:dio/dio.dart';

enum ChatJobStatus { pending, done, error, expired }

class ChatJobResult {
  final ChatJobStatus status;
  final String? text;
  const ChatJobResult(this.status, [this.text]);
}

class AgentService {
  final Dio _dio;

  AgentService(this._dio);

  /// 发送消息: 后端立刻返回任务编号, 计算在服务器后台进行, 不依赖当前连接一直活着
  Future<String> startChat(String query) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/agent/chat',
      data: {'query': query},
    );
    return response.data!['request_id'] as String;
  }

  /// 查询后台任务结果:
  /// pending=还在算; done/error 带文本; expired=结果不存在或已过期(服务重启/超过保留时间)
  Future<ChatJobResult> fetchResult(String requestId) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/agent/chat/result/$requestId',
      );
      final data = response.data!;
      switch (data['status']) {
        case 'done':
          return ChatJobResult(ChatJobStatus.done, (data['text'] as String?) ?? '');
        case 'error':
          return ChatJobResult(ChatJobStatus.error, data['message'] as String?);
        default:
          return const ChatJobResult(ChatJobStatus.pending);
      }
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) {
        return const ChatJobResult(ChatJobStatus.expired);
      }
      rethrow;
    }
  }
}