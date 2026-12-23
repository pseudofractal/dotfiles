"""Free web search (Bing HTML / DuckDuckGo fallback) and page fetching."""

from __future__ import annotations

import base64
import ipaddress
import re
import socket
from urllib.parse import parse_qs, unquote, urlparse

import requests
from bs4 import BeautifulSoup

UA = (
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/125.0 Safari/537.36"
)
HEADERS = {"User-Agent": UA, "Accept-Language": "en-US,en;q=0.9"}


class WebError(RuntimeError):
    pass


def _decode_bing_url(href: str) -> str:
    if not href:
        return href
    try:
        u = urlparse(href)
        if u.netloc.endswith("bing.com") and u.path.startswith("/ck/a"):
            params = parse_qs(u.query)
            val = (params.get("u") or [""])[0]
            if val.startswith("a1"):
                payload = val[2:]
                payload += "=" * (-len(payload) % 4)
                return base64.urlsafe_b64decode(payload).decode("utf-8", errors="replace")
    except Exception:
        pass
    return href


def _search_bing(query: str, count: int, timeout: float) -> list[dict]:
    params = {"q": query, "mkt": "en-US", "setlang": "en", "cc": "US"}
    results: list[dict] = []
    # Bing RSS output is cleaner and less bot-sensitive than the HTML page.
    try:
        r = requests.get(
            "https://www.bing.com/search",
            params={**params, "format": "rss", "count": count},
            headers=HEADERS,
            timeout=timeout,
        )
        if r.status_code == 200 and r.text.lstrip().startswith("<?xml"):
            import xml.etree.ElementTree as ET
            root = ET.fromstring(r.text)
            for item in root.findall(".//item"):
                link = (item.findtext("link") or "").strip()
                title = (item.findtext("title") or "").strip()
                desc = re.sub(r"\s+", " ", (item.findtext("description") or "")).strip()
                if link.startswith(("http://", "https://")) and title:
                    results.append({"title": title, "url": link, "snippet": desc[:400]})
                if len(results) >= count:
                    break
    except Exception:
        results = []
    if results:
        return results
    r = requests.get("https://www.bing.com/search", params={**params, "count": count}, headers=HEADERS, timeout=timeout)
    r.raise_for_status()
    soup = BeautifulSoup(r.text, "html.parser")
    for block in soup.select("li.b_algo"):
        a = block.select_one("h2 a")
        if not a:
            continue
        href = _decode_bing_url(a.get("href", ""))
        if not href.startswith(("http://", "https://")):
            cite = block.select_one("cite")
            href = cite.get_text(" ", strip=True) if cite else ""
        if not href.startswith(("http://", "https://")):
            continue
        snippet_el = block.select_one(".b_caption p, .b_algoSlug, p")
        snippet = snippet_el.get_text(" ", strip=True) if snippet_el else ""
        results.append({"title": a.get_text(" ", strip=True), "url": href, "snippet": snippet[:400]})
        if len(results) >= count:
            break
    return results


def _search_ddg(query: str, count: int, timeout: float) -> list[dict]:
    r = requests.get(
        "https://html.duckduckgo.com/html/",
        params={"q": query},
        headers=HEADERS,
        timeout=timeout,
    )
    if r.status_code != 200:
        return []
    soup = BeautifulSoup(r.text, "html.parser")
    results = []
    for a in soup.select("a.result__a"):
        href = a.get("href", "")
        if "uddg=" in href:
            href = unquote(parse_qs(urlparse(href).query).get("uddg", [href])[0])
        if not href.startswith(("http://", "https://")):
            continue
        block = a.find_parent(class_=re.compile("result"))
        sn = block.select_one(".result__snippet") if block else None
        results.append(
            {
                "title": a.get_text(" ", strip=True),
                "url": href,
                "snippet": sn.get_text(" ", strip=True)[:400] if sn else "",
            }
        )
        if len(results) >= count:
            break
    return results


def search(query: str, count: int = 5, timeout: float = 15.0) -> list[dict]:
    """Free web search: Bing HTML first, DuckDuckGo HTML fallback."""
    query = (query or "").strip()
    if not query:
        raise WebError("empty query")
    errors = []
    for name, fn in (("bing", _search_bing), ("duckduckgo", _search_ddg)):
        try:
            out = fn(query, count, timeout)
            if out:
                for item in out:
                    item["provider"] = name
                return out
        except Exception as exc:
            errors.append(f"{name}: {exc}")
    if errors:
        raise WebError("search failed: " + "; ".join(errors))
    raise WebError("search returned no results")


def _check_public_url(url: str) -> None:
    u = urlparse(url)
    if u.scheme not in ("http", "https") or not u.hostname:
        raise WebError("only http(s) URLs are allowed")
    try:
        infos = socket.getaddrinfo(u.hostname, u.port or (443 if u.scheme == "https" else 80))
    except socket.gaierror as exc:
        raise WebError(f"DNS lookup failed: {exc}") from exc
    for info in infos:
        ip = ipaddress.ip_address(info[4][0])
        if ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_reserved or ip.is_multicast or ip.is_unspecified:
            raise WebError("refusing to fetch a private/local address")


def _extract_html(html_text: str) -> tuple[str, str]:
    soup = BeautifulSoup(html_text, "html.parser")
    title = soup.title.get_text(" ", strip=True) if soup.title else ""
    for tag in soup(["script", "style", "noscript", "svg", "iframe", "nav", "header", "footer", "aside", "form", "button"]):
        tag.decompose()
    main = soup.find("main") or soup.find("article") or soup.body or soup
    text = main.get_text("\n", strip=True)
    lines = [re.sub(r"\s+", " ", ln).strip() for ln in text.splitlines()]
    lines = [ln for ln in lines if ln]
    return title, "\n".join(lines)


def extract_pdf(data: bytes) -> str:
    try:
        import pymupdf  # type: ignore
    except Exception:
        pymupdf = None
    if pymupdf is not None:
        doc = pymupdf.open(stream=data, filetype="pdf")
        try:
            return "\n\n".join(page.get_text("text") for page in doc)
        finally:
            doc.close()
    # Fall back to poppler's pdftotext (available on PATH).
    import subprocess
    try:
        proc = subprocess.run(
            ["pdftotext", "-layout", "-", "-"],
            input=data,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=30,
            check=True,
        )
        return proc.stdout.decode("utf-8", errors="replace")
    except Exception as exc:
        raise WebError("PDF support unavailable (install PyMuPDF or poppler-utils)") from exc


def fetch(url: str, *, timeout: float = 15.0, max_chars: int = 12000, max_bytes: int = 5_000_000) -> dict:
    url = (url or "").strip()
    _check_public_url(url)
    try:
        r = requests.get(url, headers=HEADERS, timeout=timeout, stream=True, allow_redirects=True)
    except requests.RequestException as exc:
        raise WebError(f"fetch failed: {exc}") from exc
    try:
        chunks, total = [], 0
        for chunk in r.iter_content(65536):
            total += len(chunk)
            if total > max_bytes:
                raise WebError(f"page larger than {max_bytes} bytes")
            chunks.append(chunk)
        data = b"".join(chunks)
    finally:
        r.close()
    if r.status_code >= 400:
        raise WebError(f"HTTP {r.status_code} from {r.url}")
    ctype = (r.headers.get("content-type") or "").split(";")[0].strip().lower()
    title = ""
    if ctype == "application/pdf" or data[:4] == b"%PDF":
        text = extract_pdf(data)
    elif ctype in ("text/html", "application/xhtml+xml") or b"<html" in data[:2048].lower():
        html_text = data.decode(r.encoding or "utf-8", errors="replace")
        title, text = _extract_html(html_text)
    else:
        text = data.decode(r.encoding or "utf-8", errors="replace")
    text = text.strip()
    truncated = len(text) > max_chars
    if title and not text.startswith(title):
        text = f"{title}\n\n{text}"
    return {
        "url": r.url,
        "content_type": ctype or "text/plain",
        "title": title,
        "text": text[:max_chars],
        "truncated": truncated,
        "chars": len(text),
    }
