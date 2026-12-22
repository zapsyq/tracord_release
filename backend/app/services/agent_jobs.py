"""智能体聊天后台任务存储

发送消息时创建任务拿到 request_id, 后台计算;
App 退桌面后再次返回, 凭 request_id 取计算结果。
结果保留 30 分钟后清理; 服务重启则任务丢失(前端按过期处理, 提示重试)。
"""
import time
import uuid

JOB_TTL_SECONDS = 30 * 60  # 结果保留 30 分钟

_jobs: dict[str, dict] = {}


# 清理过期任务
def _cleanup() -> None:
    now = time.time()
    expired = [k for k, v in _jobs.items() if now - v["created"] > JOB_TTL_SECONDS]
    for k in expired:
        _jobs.pop(k, None)


# 创建新任务
def create_job(user_id: int) -> str:
    _cleanup()
    request_id = uuid.uuid4().hex
    _jobs[request_id] = {
        "user_id": user_id,
        "status": "pending",
        "text": "",
        "created": time.time(),
    }
    return request_id


# 获取任务
def get_job(request_id: str, user_id: int) -> dict | None:
    _cleanup()
    job = _jobs.get(request_id)
    if job is None or job["user_id"] != user_id:
        return None
    return job

# 后台保存任务结果
def set_done(request_id: str, text: str) -> None:
    job = _jobs.get(request_id)
    if job is not None:
        job["status"] = "done"
        job["text"] = text

# 后台保存任务结果错误
def set_error(request_id: str, message: str) -> None:
    job = _jobs.get(request_id)
    if job is not None:
        job["status"] = "error"
        job["text"] = message