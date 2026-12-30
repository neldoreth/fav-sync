import socket
import urllib.error

import pytest
from fastapi.testclient import TestClient

from app import links, main

CREDENTIALS = {"user": "ana", "password": "una-clave-larga"}


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setattr(main, "DATA", tmp_path)
    main.failures.clear()
    return TestClient(main.app)


@pytest.fixture
def logged(client):
    token = client.post("/api/setup", json=CREDENTIALS).json()["token"]
    client.headers["Authorization"] = f"Bearer {token}"
    return client


def test_needs_session(client):
    assert client.get("/api/groups").status_code == 401
    assert client.put("/api/groups/a", json={"name": "a", "tree": {}}).status_code == 401


def test_setup_only_once_and_login(client):
    assert client.post("/api/setup", json=CREDENTIALS).status_code == 200
    assert client.post("/api/setup", json=CREDENTIALS).status_code == 403
    assert client.post("/api/login", json=CREDENTIALS).status_code == 200
    assert client.post("/api/login", json={**CREDENTIALS, "password": "incorrecta!"}).status_code == 401


def test_login_is_rate_limited(client):
    client.post("/api/setup", json=CREDENTIALS)
    for _ in range(8):
        client.post("/api/login", json={**CREDENTIALS, "password": "incorrecta!"})
    assert client.post("/api/login", json=CREDENTIALS).status_code == 429


def test_revision_conflict(logged):
    body = {"name": "Personal", "rev": 0, "tree": {"toolbar": [{"id": "1", "title": "Uno", "url": "https://1"}]}}
    assert logged.put("/api/groups/g1", json=body).json() == {"rev": 1}
    assert logged.put("/api/groups/g1", json=body).status_code == 409
    assert logged.put("/api/groups/g1", json={**body, "rev": 1}).json() == {"rev": 2}


def test_web_editing(logged):
    logged.put("/api/groups/g1", json={"name": "P", "rev": 0, "tree": {}})
    nodes = "/api/groups/g1/nodes"
    folder = logged.post(nodes, json={"parent": "toolbar", "title": "F"}).json()["id"]
    mark = logged.post(nodes, json={"parent": folder, "title": "M", "url": "https://m"}).json()["id"]
    # Una carpeta no puede meterse dentro de sí misma, y el intento no la pierde.
    assert logged.patch(f"{nodes}/{folder}", json={"parent": folder}).status_code == 400
    assert logged.patch(f"{nodes}/{mark}", json={"title": "Otro", "parent": "other"}).status_code == 200
    tree = logged.get("/api/groups/g1").json()["tree"]
    assert tree["toolbar"][0]["children"] == []
    assert tree["other"][0]["title"] == "Otro"
    assert logged.delete(f"{nodes}/{folder}").status_code == 200
    assert logged.get("/api/groups/g1").json()["tree"]["toolbar"] == []
    assert "https://m" in logged.get("/api/groups/g1/export.html").text


def test_bad_group_id(logged):
    assert logged.get("/api/groups/..%2Fauth").status_code == 404


def test_icons_only_for_bookmarked_sites(logged, monkeypatch):
    asked = []
    png = b"\x89PNG-datos"

    def fake(url):
        asked.append(url)
        if url == "https://sitio.test/":
            return b'<link rel="icon" href="/i.png">', url
        return png, url

    monkeypatch.setattr(main, "download", fake)
    tree = {"toolbar": [{"id": "1", "title": "S", "url": "https://sitio.test/pagina"}]}
    logged.put("/api/groups/g1", json={"name": "P", "rev": 0, "tree": tree})
    assert logged.get("/api/icon", params={"url": "https://otro.test/"}).status_code == 404
    assert logged.get("/api/icon", params={"url": "file:///etc/passwd"}).status_code == 404
    assert asked == []
    reply = logged.get("/api/icon", params={"url": "https://sitio.test/pagina"})
    assert reply.content == png and reply.headers["content-type"] == "image/png"
    assert "max-age" in reply.headers["cache-control"]
    logged.get("/api/icon", params={"url": "https://sitio.test/otra"})
    assert asked == ["https://sitio.test/", "https://sitio.test/i.png"]  # la segunda vez sale de la caché


def test_icon_must_be_an_image(logged, monkeypatch):
    monkeypatch.setattr(main, "download", lambda url: (b"<svg onload=alert(1)>", url))
    tree = {"toolbar": [{"id": "1", "title": "S", "url": "https://sitio.test/"}]}
    logged.put("/api/groups/g1", json={"name": "P", "rev": 0, "tree": tree})
    assert logged.get("/api/icon", params={"url": "https://sitio.test/"}).status_code == 404


@pytest.mark.parametrize("url, error, state", [
    ("https://ok.test/", None, "ok"),
    ("https://a.test/", urllib.error.HTTPError("u", 404, "", None, None), "dead"),
    ("https://a.test/", urllib.error.HTTPError("u", 403, "", None, None), "ok"),
    ("https://a.test/", urllib.error.HTTPError("u", 500, "", None, None), "doubtful"),
    ("https://no-existe.test/", urllib.error.URLError(socket.gaierror(socket.EAI_NONAME, "")), "dead"),
    ("http://nas/", urllib.error.URLError(socket.gaierror(socket.EAI_NONAME, "")), "doubtful"),
    ("https://a.test/", urllib.error.URLError(TimeoutError()), "doubtful"),
    ("javascript:alert(1)", None, "skipped"),
])
def test_link_states(monkeypatch, url, error, state):
    def fake(_):
        if error:
            raise error

    monkeypatch.setattr(links, "fetch", fake)
    assert links.check(url)[0] == state


def test_url_with_accents():
    assert links.ascii_url("https://españa.test/añ o?q=á#x") == "https://xn--espaa-rta.test/a%C3%B1%20o?q=%C3%A1"


def test_check_and_delete_dead_links(logged, monkeypatch):
    monkeypatch.setattr(links, "check", lambda url: ("dead" if "muerto" in url else "ok", ""))
    tree = {"toolbar": [{"id": "1", "title": "A", "url": "https://muerto.test/"},
                        {"id": "f", "title": "F", "children": [{"id": "2", "title": "B", "url": "https://vivo.test/"}]}]}
    logged.put("/api/groups/g1", json={"name": "P", "rev": 0, "tree": tree})
    result = logged.post("/api/groups/g1/check-links", json={"ids": ["1", "2", "f", "nada"]}).json()
    assert {k: v["state"] for k, v in result.items()} == {"1": "dead", "2": "ok"}
    body = {"links": [{"id": "1", "url": "https://muerto.test/"}, {"id": "2", "url": "https://otra.test/"},
                      {"id": "f", "url": ""}]}
    assert logged.post("/api/groups/g1/delete-links", json=body).json() == {"deleted": 1, "rev": 2}
    saved = logged.get("/api/groups/g1").json()["tree"]["toolbar"]
    assert [i["id"] for i in saved] == ["f"] and len(saved[0]["children"]) == 1
