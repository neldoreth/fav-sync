"""Servidor de FavSync: guarda una copia de cada grupo de marcadores y sirve la web.

No fusiona nada: la app de Mac es quien combina cambios. Cada grupo lleva un número
de revisión para que la app no pise lo editado en la web.
"""

import hashlib
import hmac
import html
import json
import os
import re
import secrets
import threading
import time
import urllib.parse
import urllib.request
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Optional

from fastapi import Cookie, Depends, FastAPI, Header, HTTPException, Request, Response
from fastapi.responses import FileResponse, HTMLResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field

from . import links

DATA = Path(os.environ.get("FAVSYNC_DATA", "/data"))
STATIC = Path(__file__).parent / "static"
ROOTS = ("toolbar", "other", "menu")
ROOT_NAMES = {"toolbar": "Barra de marcadores", "other": "Otros marcadores", "menu": "Menú de marcadores"}
COOKIE = "favsync_session"

app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
lock = threading.RLock()
failures: dict[str, list[float]] = {}


def read(path: Path, default=None):
    try:
        return json.loads(path.read_text("utf-8"))
    except FileNotFoundError:
        return default


def write(path: Path, value) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temp = path.with_suffix(".tmp")
    temp.write_text(json.dumps(value, ensure_ascii=False), "utf-8")
    temp.chmod(0o600)
    temp.replace(path)


# ---------- Acceso ----------

class Credentials(BaseModel):
    user: str = Field(min_length=1, max_length=64)
    password: str = Field(min_length=8, max_length=200)


def auth_file() -> Path:
    return DATA / "auth.json"


def digest(password: str, salt: str) -> str:
    return hashlib.scrypt(password.encode(), salt=bytes.fromhex(salt), n=2**14, r=8, p=1).hex()


def token_hash(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


def open_session(auth: dict, response: Response) -> dict:
    token = secrets.token_urlsafe(32)
    auth["sessions"] = (auth.get("sessions", []) + [token_hash(token)])[-30:]
    write(auth_file(), auth)
    response.set_cookie(COOKIE, token, httponly=True, samesite="strict", max_age=90 * 86400)
    return {"token": token}


def require_session(
    authorization: Optional[str] = Header(None), favsync_session: Optional[str] = Cookie(None)
) -> str:
    token = authorization[7:] if authorization and authorization.startswith("Bearer ") else favsync_session
    auth = read(auth_file(), {})
    if not token or token_hash(token) not in auth.get("sessions", []):
        raise HTTPException(401)
    return token


@app.get("/api/status")
def status():
    return {"configured": auth_file().exists()}


@app.post("/api/setup")
def setup(body: Credentials, response: Response):
    with lock:
        if auth_file().exists():
            raise HTTPException(403, "Ya hay un usuario")
        salt = secrets.token_hex(16)
        return open_session({"user": body.user, "salt": salt, "hash": digest(body.password, salt)}, response)


@app.post("/api/login")
def login(body: Credentials, request: Request, response: Response):
    who = request.client.host if request.client else "?"
    with lock:
        recent = [t for t in failures.get(who, []) if time.time() - t < 300]
        if len(recent) >= 8:
            raise HTTPException(429, "Demasiados intentos; espera unos minutos")
        auth = read(auth_file())
        if not auth or not (
            hmac.compare_digest(auth["user"].encode(), body.user.encode())
            and hmac.compare_digest(auth["hash"], digest(body.password, auth["salt"]))
        ):
            failures[who] = recent + [time.time()]
            raise HTTPException(401)
        failures.pop(who, None)
        return open_session(auth, response)


@app.post("/api/logout")
def logout(response: Response, token: str = Depends(require_session)):
    with lock:
        auth = read(auth_file())
        auth["sessions"] = [h for h in auth["sessions"] if h != token_hash(token)]
        write(auth_file(), auth)
    response.delete_cookie(COOKIE)
    return {}


# ---------- Grupos ----------

class Item(BaseModel):
    id: str = Field(min_length=1, max_length=100)
    title: str = ""
    url: Optional[str] = None
    children: Optional[list["Item"]] = None


class Group(BaseModel):
    name: str = Field(min_length=1, max_length=100)
    rev: int = 0
    tree: dict[str, list[Item]]


def group_file(group_id: str) -> Path:
    if not re.fullmatch(r"[a-z0-9-]{1,64}", group_id):
        raise HTTPException(404)
    return DATA / "groups" / f"{group_id}.json"


def load_group(group_id: str) -> dict:
    group = read(group_file(group_id))
    if group is None:
        raise HTTPException(404)
    return group


def save_group(group_id: str, group: dict) -> int:
    """Guarda la versión anterior antes de escribir la nueva."""
    path = group_file(group_id)
    old = read(path)
    if old:
        history = DATA / "history" / group_id
        write(history / f"{time.time_ns()}.json", old)
        for extra in sorted(history.glob("*.json"))[:-50]:
            extra.unlink()
    group["rev"] = (old["rev"] if old else 0) + 1
    write(path, group)
    return group["rev"]


def all_groups():
    for path in sorted((DATA / "groups").glob("*.json")):
        yield path.stem, read(path)


def count(items: list) -> int:
    return sum(1 if i.get("url") is not None else count(i.get("children") or []) for i in items)


@app.get("/api/revisions", dependencies=[Depends(require_session)])
def revisions():
    return {group_id: group["rev"] for group_id, group in all_groups()}


@app.get("/api/groups", dependencies=[Depends(require_session)])
def groups():
    return [
        {"id": group_id, "name": g["name"], "rev": g["rev"], "count": sum(count(v) for v in g["tree"].values())}
        for group_id, g in all_groups()
    ]


@app.get("/api/groups/{group_id}", dependencies=[Depends(require_session)])
def get_group(group_id: str):
    return load_group(group_id)


@app.put("/api/groups/{group_id}", dependencies=[Depends(require_session)])
def put_group(group_id: str, body: Group):
    with lock:
        current = read(group_file(group_id))
        if body.rev != (current["rev"] if current else 0):
            raise HTTPException(409, "Hay cambios más nuevos")
        tree = {k: [i.model_dump(exclude_none=True) for i in body.tree.get(k, [])] for k in ROOTS}
        return {"rev": save_group(group_id, {"name": body.name, "tree": tree})}


@app.delete("/api/groups/{group_id}", dependencies=[Depends(require_session)])
def delete_group(group_id: str):
    with lock:
        group = load_group(group_id)
        write(DATA / "history" / group_id / f"{time.time_ns()}.json", group)
        group_file(group_id).unlink()
    return {}


# ---------- Edición desde la web ----------

class NewNode(BaseModel):
    parent: str
    title: str = Field(max_length=2000)
    url: Optional[str] = Field(None, max_length=20000)


class NodeChange(BaseModel):
    title: Optional[str] = Field(None, max_length=2000)
    url: Optional[str] = Field(None, max_length=20000)
    parent: Optional[str] = None
    index: Optional[int] = None


def find(tree: dict, node_id: str):
    """Devuelve (lista que lo contiene, posición) o None."""
    stack = [tree.setdefault(k, []) for k in ROOTS]
    while stack:
        items = stack.pop()
        for position, item in enumerate(items):
            if item["id"] == node_id:
                return items, position
            if item.get("url") is None:
                stack.append(item.setdefault("children", []))
    return None


def folder_children(tree: dict, parent: str) -> list:
    if parent in ROOTS:
        return tree.setdefault(parent, [])
    found = find(tree, parent)
    if not found or found[0][found[1]].get("url") is not None:
        raise HTTPException(400, "La carpeta no existe")
    return found[0][found[1]].setdefault("children", [])


def locate(tree: dict, node_id: str):
    found = find(tree, node_id)
    if not found:
        raise HTTPException(404)
    return found


@app.post("/api/groups/{group_id}/nodes", dependencies=[Depends(require_session)])
def add_node(group_id: str, body: NewNode):
    with lock:
        group = load_group(group_id)
        node = {"id": str(uuid.uuid4()), "title": body.title}
        if body.url:
            node["url"] = body.url.strip()
        else:
            node["children"] = []
        folder_children(group["tree"], body.parent).append(node)
        return {"id": node["id"], "rev": save_group(group_id, group)}


@app.patch("/api/groups/{group_id}/nodes/{node_id}", dependencies=[Depends(require_session)])
def change_node(group_id: str, node_id: str, body: NodeChange):
    with lock:
        group = load_group(group_id)
        items, position = locate(group["tree"], node_id)
        node = items[position]
        if body.title is not None:
            node["title"] = body.title
        if body.url and node.get("url") is not None:
            node["url"] = body.url.strip()
        if body.parent is not None or body.index is not None:
            items.pop(position)
            if body.parent is None:
                target = items
            else:
                # Se busca ya sin el nodo: así no puede meterse dentro de sí mismo.
                target = folder_children(group["tree"], body.parent)
            index = len(target) if body.index is None else max(0, min(body.index, len(target)))
            target.insert(index, node)
        return {"rev": save_group(group_id, group)}


@app.delete("/api/groups/{group_id}/nodes/{node_id}", dependencies=[Depends(require_session)])
def delete_node(group_id: str, node_id: str):
    with lock:
        group = load_group(group_id)
        items, position = locate(group["tree"], node_id)
        items.pop(position)
        return {"rev": save_group(group_id, group)}


# ---------- Enlaces muertos ----------

LINK_BATCH = 16


class LinkBatch(BaseModel):
    ids: list[str] = Field(max_length=LINK_BATCH)


class Link(BaseModel):
    id: str
    url: str


class Links(BaseModel):
    links: list[Link] = Field(max_length=10000)


@app.post("/api/groups/{group_id}/check-links", dependencies=[Depends(require_session)])
def check_links(group_id: str, body: LinkBatch):
    """La web pide los enlaces por tandas. Solo se comprueban direcciones que están en los marcadores."""
    tree = load_group(group_id)["tree"]
    urls = {}
    for node_id in body.ids:
        found = find(tree, node_id)
        if found and (url := found[0][found[1]].get("url")) is not None:
            urls[node_id] = url
    with ThreadPoolExecutor(max_workers=LINK_BATCH) as pool:
        results = pool.map(links.check, urls.values())
        return {node_id: {"url": urls[node_id], "state": state, "detail": detail}
                for node_id, (state, detail) in zip(urls, results)}


@app.post("/api/groups/{group_id}/delete-links", dependencies=[Depends(require_session)])
def delete_links(group_id: str, body: Links):
    """Borra varios marcadores en una sola revisión (así no se vacía el historial)."""
    with lock:
        group = load_group(group_id)
        deleted = 0
        for link in body.links:
            found = find(group["tree"], link.id)
            # Si mientras tanto ha cambiado de dirección, ya no es el enlace que se comprobó.
            if found and found[0][found[1]].get("url") == link.url:
                found[0].pop(found[1])
                deleted += 1
        rev = save_group(group_id, group) if deleted else group["rev"]
        return {"deleted": deleted, "rev": rev}


def netscape(items: list) -> str:
    out = []
    for item in items:
        title = html.escape(item.get("title", ""))
        if item.get("url") is not None:
            out.append(f'<DT><A HREF="{html.escape(item["url"])}">{title}</A>\n')
        else:
            out.append(f"<DT><H3>{title}</H3>\n<DL><p>\n{netscape(item.get('children') or [])}</DL><p>\n")
    return "".join(out)


@app.get("/api/groups/{group_id}/export.html", dependencies=[Depends(require_session)])
def export(group_id: str):
    group = load_group(group_id)
    body = "".join(
        f"<DT><H3>{ROOT_NAMES[k]}</H3>\n<DL><p>\n{netscape(group['tree'].get(k, []))}</DL><p>\n" for k in ROOTS
    )
    document = f'<!DOCTYPE NETSCAPE-Bookmark-file-1>\n<META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">\n<H1>Bookmarks</H1>\n<DL><p>\n{body}</DL><p>\n'
    return HTMLResponse(document, headers={"Content-Disposition": 'attachment; filename="marcadores.html"'})


# ---------- Iconos de los sitios ----------

ICON_MAX = 300_000
ICON_RETRY = 86400


def origin_of(url: str) -> Optional[str]:
    try:
        parts = urllib.parse.urlsplit(url)
    except ValueError:
        return None
    if parts.scheme not in ("http", "https") or not parts.hostname:
        return None
    return f"{parts.scheme}://{parts.netloc.rsplit('@', 1)[-1]}"


def bookmarked_origins() -> set:
    found = set()
    stack = [items for _, group in all_groups() for items in group["tree"].values()]
    while stack:
        for item in stack.pop():
            if item.get("url") is None:
                stack.append(item.get("children") or [])
            elif origin := origin_of(item["url"]):
                found.add(origin)
    return found


def image_type(data: bytes) -> Optional[str]:
    """Solo formatos de mapa de bits, reconocidos por su contenido."""
    for magic, kind in (
        (b"\x89PNG", "image/png"), (b"\x00\x00\x01\x00", "image/x-icon"), (b"\xff\xd8\xff", "image/jpeg"),
        (b"GIF8", "image/gif"),
    ):
        if data.startswith(magic):
            return kind
    return "image/webp" if data[:4] == b"RIFF" and data[8:12] == b"WEBP" else None


def download(url: str) -> tuple[bytes, str]:
    request = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 (FavSync)"})
    with urllib.request.urlopen(request, timeout=4) as response:
        return response.read(ICON_MAX + 1), response.geturl()


def find_icon(origin: str) -> Optional[bytes]:
    """El icono que declare la portada y, si no, /favicon.ico."""
    candidates = []
    try:
        page, base = download(origin + "/")
        for tag in re.findall(r"<link\b[^>]*>", page.decode("utf-8", "replace"), re.I):
            rel = re.search(r"""\brel\s*=\s*["']?([^"'>]+)""", tag, re.I)
            href = re.search(r"""\bhref\s*=\s*["']?([^"' >]+)""", tag, re.I)
            if rel and href and "icon" in rel.group(1).lower():
                candidates.append(urllib.parse.urljoin(base, html.unescape(href.group(1))))
    except Exception:  # sitio caído, certificado propio, etc.
        pass
    # Los iconos grandes (apple-touch-icon) se ven mejor.
    candidates.sort(key=lambda c: "apple" not in c.lower())
    for candidate in candidates[:4] + [origin + "/favicon.ico"]:
        if not candidate.startswith(("http://", "https://")):
            continue
        try:
            data, _ = download(candidate)
        except Exception:
            continue
        if len(data) <= ICON_MAX and image_type(data):
            return data
    return None


@app.get("/api/icon", dependencies=[Depends(require_session)])
def icon(url: str):
    origin = origin_of(url)
    # Solo sitios que ya están en los marcadores: no sirve para pedir cualquier dirección.
    if not origin or origin not in bookmarked_origins():
        raise HTTPException(404)
    path = DATA / "icons" / hashlib.sha256(origin.encode()).hexdigest()
    if not path.exists() or (path.stat().st_size == 0 and time.time() - path.stat().st_mtime > ICON_RETRY):
        data = find_icon(origin) or b""
        path.parent.mkdir(parents=True, exist_ok=True)
        temp = path.with_suffix(f".{threading.get_ident()}")
        temp.write_bytes(data)
        temp.replace(path)
    data = path.read_bytes()
    if not data:
        raise HTTPException(404)
    return Response(data, media_type=image_type(data), headers={"Cache-Control": "private, max-age=604800"})


# ---------- Web ----------

@app.middleware("http")
async def security_headers(request: Request, call_next):
    response = await call_next(request)
    response.headers["Content-Security-Policy"] = "default-src 'self'; frame-ancestors 'none'"
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Referrer-Policy"] = "no-referrer"
    response.headers.setdefault("Cache-Control", "no-store")
    return response


@app.get("/")
def index():
    return FileResponse(STATIC / "index.html")


app.mount("/static", StaticFiles(directory=STATIC), name="static")
