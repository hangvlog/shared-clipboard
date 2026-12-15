"""
剪贴板同步 API

提供跨设备剪贴板同步功能，支持文本内容的实时同步和历史记录。
实时同步通过 Socket.IO 实现（事件定义在 routes/ws.py 的 clipboard_sync 事件中）。
"""
import logging
import uuid
from datetime import datetime, timedelta
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel
from sqlalchemy import Column, String, Text, DateTime, Integer, Boolean, ForeignKey, or_
from sqlalchemy.orm import Session

from src.database import db_manager, Base, User
from src.auth import get_current_user_required

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/clipboard", tags=["clipboard"])


class ClipboardItem(Base):
    """剪贴板记录表"""
    __tablename__ = "clipboard_items"

    id = Column(String(36), primary_key=True, default=lambda: str(uuid.uuid4()))
    user_id = Column(Integer, ForeignKey("users.id"), nullable=False, index=True)
    content = Column(Text, nullable=False)
    content_type = Column(String(20), default="text")  # text, image, file
    device_id = Column(String(100), nullable=False)
    device_name = Column(String(100), default="")
    created_at = Column(DateTime, default=datetime.utcnow, index=True)
    preview = Column(Text, nullable=True)  # 图片缩略图 base64
    image_url = Column(Text, nullable=True)  # COS 图片 URL（大图片）
    encrypted = Column(Boolean, default=False)  # 内容是否已加密
    content_hash = Column(String(64), nullable=True)  # 明文内容哈希（用于加密场景去重）


class AddClipboardRequest(BaseModel):
    content: str
    content_type: str = "text"
    device_id: str
    device_name: str = ""
    preview: Optional[str] = None
    image_url: Optional[str] = None
    encrypted: bool = False
    content_hash: Optional[str] = None


class ClipboardItemResponse(BaseModel):
    id: str
    content: str
    contentType: str
    deviceId: str
    deviceName: str
    createdAt: str
    preview: Optional[str] = None
    imageUrl: Optional[str] = None
    encrypted: bool = False

    class Config:
        from_attributes = True


def _escape_like(value: str) -> str:
    return value.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")


def _preview_content(content: str, keyword: str) -> str:
    if len(content) <= 240:
        return content
    if keyword:
        pos = content.lower().find(keyword.lower())
        if pos >= 200:
            start = max(0, pos - 40)
            prefix = "…" if start > 0 else ""
            return prefix + content[start : start + 220]
    return content[:240]


@router.get("/history")
async def get_clipboard_history(
    limit: int = Query(200, ge=1, le=200),
    offset: int = Query(0, ge=0),
    q: Optional[str] = Query(None, max_length=200),
    days: Optional[int] = Query(None, ge=1, le=3650),
    metadata_only: bool = False,
    current_user = Depends(get_current_user_required)
):
    """获取剪贴板历史记录（支持关键词搜索与分页）"""
    try:
        keyword = (q or "").strip()
        with db_manager.session_scope() as db:
            query = db.query(ClipboardItem).filter(
                ClipboardItem.user_id == current_user.id
            )

            if days is not None:
                since = datetime.utcnow() - timedelta(days=days)
                query = query.filter(ClipboardItem.created_at >= since)

            if keyword:
                pattern = f"%{_escape_like(keyword)}%"
                query = query.filter(
                    or_(ClipboardItem.encrypted.is_(False), ClipboardItem.encrypted.is_(None)),
                    ClipboardItem.content_type != "image",
                    ClipboardItem.content.ilike(pattern, escape="\\"),
                )

            total = query.count()
            items = query.order_by(
                ClipboardItem.created_at.desc(),
                ClipboardItem.id.desc(),
            ).offset(offset).limit(limit).all()

            return {
                "code": 1,
                "data": [
                    {
                        "id": item.id,
                        "metadataOnly": metadata_only,
                        "content": (
                            ''
                            if item.encrypted or item.content_type == 'image'
                            else _preview_content(item.content, keyword)
                        ) if metadata_only else item.content,
                        "contentType": item.content_type,
                        "deviceId": item.device_id,
                        "deviceName": item.device_name,
                        "createdAt": item.created_at.isoformat() if item.created_at else "",
                        "preview": None if metadata_only else item.preview,
                        "imageUrl": None if metadata_only else item.image_url,
                        "encrypted": item.encrypted or False,
                    }
                    for item in items
                ],
                "total": total,
                "offset": offset,
                "limit": limit,
                "hasMore": (offset + len(items)) < total,
            }
    except Exception as e:
        logger.error(f"获取剪贴板历史失败: {e}")
        raise HTTPException(status_code=500, detail=str(e))


@router.post("/add")
async def add_clipboard_item(
    request: AddClipboardRequest,
    current_user = Depends(get_current_user_required)
):
    """添加剪贴板记录"""
    try:
        content_limit = 4 * 1024 * 1024 if request.content_type == 'image' else 512 * 1024
        if len(request.content.encode('utf-8')) > content_limit:
            raise HTTPException(status_code=400, detail="内容超过同步大小上限")
        if len((request.image_url or '').encode('utf-8')) > 4 * 1024 * 1024:
            raise HTTPException(status_code=400, detail="图片超过同步大小上限")
        if len((request.preview or '').encode('utf-8')) > 256 * 1024:
            raise HTTPException(status_code=400, detail="预览超过同步大小上限")

        with db_manager.session_scope() as db:
            latest = db.query(ClipboardItem).filter(
                ClipboardItem.user_id == current_user.id
            ).order_by(
                ClipboardItem.created_at.desc()
            ).first()

            is_duplicate = False
            if latest and latest.content_type == request.content_type and bool(latest.encrypted) == request.encrypted:
                if request.content_type == 'rich':
                    is_duplicate = latest.content == request.content and latest.image_url == request.image_url
                elif request.encrypted and request.content_hash:
                    is_duplicate = latest.content_hash == request.content_hash
                else:
                    is_duplicate = latest.content == request.content

            if is_duplicate:
                return {
                    "code": 1,
                    "message": "内容重复，跳过",
                    "data": {
                        "id": latest.id,
                        "content": latest.content,
                        "contentType": latest.content_type,
                        "deviceId": latest.device_id,
                        "deviceName": latest.device_name,
                        "createdAt": latest.created_at.isoformat() if latest.created_at else "",
                        "preview": latest.preview,
                        "imageUrl": latest.image_url,
                        "encrypted": latest.encrypted or False,
                    }
                }

            item = ClipboardItem(
                user_id=current_user.id,
                content=request.content,
                content_type=request.content_type,
                device_id=request.device_id,
                device_name=request.device_name,
                preview=request.preview,
                image_url=request.image_url,
                encrypted=request.encrypted,
                content_hash=request.content_hash,
            )
            db.add(item)
            db.flush()

            return {
                "code": 1,
                "message": "添加成功",
                "data": {
                    "id": item.id,
                    "content": item.content,
                    "contentType": item.content_type,
                    "deviceId": item.device_id,
                    "deviceName": item.device_name,
                    "createdAt": item.created_at.isoformat() if item.created_at else "",
                    "preview": item.preview,
                    "imageUrl": item.image_url,
                    "encrypted": item.encrypted or False,
                }
            }
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"添加剪贴板记录失败: {e}")
        raise HTTPException(status_code=500, detail=str(e))


@router.get("/sync")
async def sync_clipboard(
    since: Optional[str] = None,
    current_user = Depends(get_current_user_required)
):
    """增量同步：返回 since 之后的新记录 + 当前总数"""
    try:
        with db_manager.session_scope() as db:
            total = db.query(ClipboardItem).filter(
                ClipboardItem.user_id == current_user.id
            ).count()

            query = db.query(ClipboardItem).filter(
                ClipboardItem.user_id == current_user.id
            )

            if since:
                try:
                    since_dt = datetime.fromisoformat(since.replace('Z', '+00:00'))
                    query = query.filter(ClipboardItem.created_at > since_dt)
                except ValueError:
                    raise HTTPException(status_code=400, detail="Invalid since format, use ISO 8601")

            items = query.order_by(
                ClipboardItem.created_at.desc()
            ).limit(200).all()

            return {
                "code": 1,
                "data": {
                    "items": [
                        {
                            "id": item.id,
                            "content": item.content,
                            "contentType": item.content_type,
                            "deviceId": item.device_id,
                            "deviceName": item.device_name,
                            "createdAt": item.created_at.isoformat() if item.created_at else "",
                            "preview": item.preview,
                            "imageUrl": item.image_url,
                            "encrypted": item.encrypted or False,
                        }
                        for item in items
                    ],
                    "total": total,
                    "syncedAt": datetime.utcnow().isoformat(),
                }
            }
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"增量同步失败: {e}")
        raise HTTPException(status_code=500, detail=str(e))


@router.delete("/delete/{item_id}")
async def delete_clipboard_item(
    item_id: str,
    current_user = Depends(get_current_user_required)
):
    """删除剪贴板记录"""
    try:
        with db_manager.session_scope() as db:
            item = db.query(ClipboardItem).filter(
                ClipboardItem.id == item_id,
                ClipboardItem.user_id == current_user.id
            ).first()

            if not item:
                raise HTTPException(status_code=404, detail="记录不存在")

            db.delete(item)
            return {"code": 1, "message": "删除成功"}
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"删除剪贴板记录失败: {e}")
        raise HTTPException(status_code=500, detail=str(e))


@router.delete("/clear")
async def clear_clipboard_history(
    current_user = Depends(get_current_user_required)
):
    """清空剪贴板历史"""
    try:
        with db_manager.session_scope() as db:
            db.query(ClipboardItem).filter(
                ClipboardItem.user_id == current_user.id
            ).delete()
            return {"code": 1, "message": "清空成功"}
    except Exception as e:
        logger.error(f"清空剪贴板历史失败: {e}")
        raise HTTPException(status_code=500, detail=str(e))


@router.get("/item/{item_id}")
async def get_clipboard_item(item_id: str, current_user=Depends(get_current_user_required)):
    """Fetch one owned item on demand; desktop history does not preload images."""
    with db_manager.session_scope() as db:
        item = db.query(ClipboardItem).filter_by(id=item_id, user_id=current_user.id).first()
        if not item:
            raise HTTPException(status_code=404, detail="记录不存在")
        return {"code": 1, "data": {
            "id": item.id, "content": item.content, "contentType": item.content_type,
            "deviceId": item.device_id, "deviceName": item.device_name,
            "createdAt": item.created_at.isoformat(), "preview": item.preview,
            "imageUrl": item.image_url, "encrypted": bool(item.encrypted),
        }}
