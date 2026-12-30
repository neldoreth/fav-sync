"""Comprueba si un enlace guardado sigue respondiendo.

Solo se da por muerto lo que no admite dudas (no existe la página o el dominio). Lo demás que falla queda como
dudoso: el servidor puede no llegar a sitios que desde tu equipo sí abren (VPN, red de la oficina...).
"""

import http.client
import ipaddress
import socket
import ssl
import urllib.error
import urllib.parse
import urllib.request

OK, DEAD, DOUBTFUL, SKIPPED = "ok", "dead", "doubtful", "skipped"
TIMEOUT = 10
LOCAL_SUFFIXES = (".local", ".lan", ".home", ".internal", ".intranet", ".corp", ".localhost", ".home.arpa")
HEADERS = {
    "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) "
                  "Version/18.0 Safari/605.1.15 FavSync",
    "Accept": "text/html,application/xhtml+xml,*/*;q=0.8",
    "Accept-Language": "es,en;q=0.8",
}


def is_local(host: str) -> bool:
    try:
        return not ipaddress.ip_address(host).is_global
    except ValueError:
        return "." not in host or host.endswith(LOCAL_SUFFIXES)


def ascii_url(url: str) -> str:
    """urllib no admite tildes ni eñes: se codifican el dominio (IDNA) y el resto (%XX)."""
    parts = urllib.parse.urlsplit(url)
    netloc = parts.netloc
    if not netloc.isascii():
        netloc = parts.hostname.encode("idna").decode()
        if parts.port:
            netloc += f":{parts.port}"
    safe = "!#$%&'()*+,/:;=?@[]-._~"
    return urllib.parse.urlunsplit(
        (parts.scheme, netloc, urllib.parse.quote(parts.path, safe), urllib.parse.quote(parts.query, safe), "")
    )


def fetch(url: str) -> None:
    """Pide la página sin descargar el cuerpo; lanza excepción si no responde bien."""
    with urllib.request.urlopen(urllib.request.Request(url, headers=HEADERS), timeout=TIMEOUT):
        pass


def check(url: str) -> tuple[str, str]:
    try:
        parts = urllib.parse.urlsplit(url.strip())
        host = parts.hostname
        if parts.scheme not in ("http", "https") or not host:
            return SKIPPED, "No es una página web"
        fetch(ascii_url(url.strip()))
        return OK, ""
    except urllib.error.HTTPError as error:
        if error.code in (404, 410):
            return DEAD, f"La página no existe ({error.code})"
        # Pide sesión, rechaza robots o limita peticiones: el sitio está vivo.
        if error.code in (401, 403, 405, 406, 429, 451, 999):
            return OK, ""
        return DOUBTFUL, f"El sitio responde con un error ({error.code})"
    except urllib.error.URLError as error:
        reason = error.reason
        if isinstance(reason, socket.gaierror):
            if reason.errno == socket.EAI_NONAME and not is_local(host):
                return DEAD, "El dominio no existe"
            return DOUBTFUL, "El servidor no encuentra esa dirección"
        if isinstance(reason, ssl.SSLError):
            return DOUBTFUL, "Certificado no válido o fallo de conexión segura"
        if isinstance(reason, TimeoutError):
            return DOUBTFUL, "No responde a tiempo"
        if isinstance(reason, ConnectionRefusedError):
            return DOUBTFUL, "Conexión rechazada"
        return DOUBTFUL, "No se puede conectar"
    except TimeoutError:
        return DOUBTFUL, "No responde a tiempo"
    except (OSError, http.client.HTTPException, ValueError):
        return DOUBTFUL, "No se puede comprobar"
