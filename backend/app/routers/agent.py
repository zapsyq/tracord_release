import asyncio

from app.core.token import AuthHandler
from fastapi import APIRouter, Depends, HTTPException
from app.config.db_config import async_session_factory
from app.crud.cities import CitiesRepository
from app.services.cities import CitiesService
from app.agent.tracord_agent import TracordAgent
from app.agent.utils.logger_handler import logger
from app.schemas.agent import ChatRequest
from app.crud.trips import TripsRepository
from app.services.trips import TripsService
from app.crud.bills import BillsRepository
from app.services.bills import BillsService
from app.crud.notes import NotesRepository
from app.services import agent_jobs

router = APIRouter(prefix="/agent", tags=["agent"])

# 保存后台任务的集合
_tasks: set[asyncio.Task] = set()


async def _run_chat(request_id: str, query: str, user_id: int) -> None:

    session = async_session_factory()

    try:
        cities_repo = CitiesRepository(session=session)
        trips_repo = TripsRepository(session=session)
        bills_repo = BillsRepository(session=session)
        notes_repo = NotesRepository(session=session)
        city_service = CitiesService(cities_repo, trips_repo, bills_repo, notes_repo)
        trip_service = TripsService(trips_repo, bills_repo, notes_repo)
        bill_service = BillsService(bills_repo, trips_repo)

        agent = TracordAgent(
            city_service=city_service,
            trip_service=trip_service,
            bill_service=bill_service,
            user_id=user_id,
        )
        parts = []
        async for chunk in agent.execute_stream(query):
            parts.append(chunk)
        agent_jobs.set_done(request_id, "".join(parts))
    except Exception as e:
        logger.error(f"[_run_chat] 任务执行异常: {e}", exc_info=True)
        agent_jobs.set_error(request_id, "抱歉，生成回复时出了点问题，请重试")
    finally:
        await session.close()


@router.post("/chat")
async def chat(
    request: ChatRequest,
    user_id: int = Depends(AuthHandler().auth_access_denpendency)
):
    request_id = agent_jobs.create_job(user_id)
    task = asyncio.create_task(_run_chat(request_id, request.query, user_id))
    _tasks.add(task)
    task.add_done_callback(_tasks.discard)
    return {"request_id": request_id}


@router.get("/chat/result/{request_id}")
async def chat_result(
    request_id: str,
    user_id: int = Depends(AuthHandler().auth_access_denpendency)
):
    job = agent_jobs.get_job(request_id, user_id)
    if job is None:
        raise HTTPException(status_code=404, detail="结果不存在或已过期")
    if job["status"] == "pending":
        return {"status": "pending"}
    if job["status"] == "error":
        return {"status": "error", "message": job["text"]}
    return {"status": "done", "text": job["text"]}