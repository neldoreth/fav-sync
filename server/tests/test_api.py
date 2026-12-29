import pytest
from fastapi.testclient import TestClient

from app import main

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
