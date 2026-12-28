#!/usr/bin/env python3
"""
Scraper y extractor asíncrono de jav.guru para KyouCodeJ v2.0 (Guru Backend).
Características:
- 100% asíncrono con httpx.AsyncClient + connection pooling
- Respaldo automático anti-Cloudflare con curl_cffi (TLS impersonation Chrome)
- Caché TTL en memoria para listados, fichas, taxonomías y streams resueltos (~10 min)
- Extracción de títulos relacionados, enlaces de filtro y capturas
- Resolución de servidores (.m3u8 / .mp4) con variantes de calidad HLS y subtítulos
"""

from __future__ import annotations

import asyncio
import base64
import codecs
import json
import random
import re
import string
import sys
import time
from dataclasses import dataclass, asdict, field
from typing import Any
from urllib.parse import quote_plus, urlparse, parse_qs, urljoin

import httpx
from bs4 import BeautifulSoup

try:
    from curl_cffi import requests as curl_requests
except Exception:
    curl_requests = None

BASE = "https://jav.guru"
LIST_URL = BASE + "/page/{page}/"
SEARCH_URL = BASE + "/?s={query}"
SEARCH_PAGE_URL = BASE + "/page/{page}/?s={query}"

UA = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
)

HEADERS = {
    "User-Agent": UA,
    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8",
    "Accept-Language": "en-US,en;q=0.9,es;q=0.8",
    "Accept-Encoding": "gzip, deflate",
    "Connection": "keep-alive",
    "Upgrade-Insecure-Requests": "1",
}

CODE_RE = re.compile(r"\[([A-Za-z0-9\-_]{2,25})\]")
RAW_CODE_RE = re.compile(r"^([A-Za-z]{2,8})[\s\-_]?(\d{2,6}[A-Za-z]?)$")
POST_ID_RE = re.compile(r"jav\.guru/(\d+)/")
NUM_RE = re.compile(r"[\d,]+")


# ---------------------------------------------------------------------------
# Simple TTL Cache
# ---------------------------------------------------------------------------
class TTLCache:
    def __init__(self, ttl_seconds: int = 300, max_size: int = 500):
        self.ttl = ttl_seconds
        self.max_size = max_size
        self._store: dict[str, tuple[float, Any]] = {}

    def get(self, key: str) -> Any | None:
        entry = self._store.get(key)
        if not entry:
            return None
        ts, val = entry
        if time.time() - ts > self.ttl:
            self._store.pop(key, None)
            return None
        return val

    def set(self, key: str, val: Any) -> None:
        if len(self._store) >= self.max_size:
            oldest = min(self._store, key=lambda k: self._store[k][0])
            self._store.pop(oldest, None)
        self._store[key] = (time.time(), val)


listing_cache = TTLCache(ttl_seconds=240, max_size=350)
detail_cache = TTLCache(ttl_seconds=600, max_size=500)
taxonomy_cache = TTLCache(ttl_seconds=1800, max_size=60)
stream_cache = TTLCache(ttl_seconds=600, max_size=300)


@dataclass
class Item:
    post_id: str
    code: str | None
    title: str
    url: str
    thumbnail: str | None
    cover_url: str | None = None
    tags: list[str] = field(default_factory=list)
    views: int | None = None
    likes: int | None = None
    comments: int | None = None
    date: str | None = None
    actress: list[str] = field(default_factory=list)
    maker: str | None = None
    label: str | None = None
    series: str | None = None
    director: str | None = None
    actor: str | None = None
    category: str | None = None
    release_date: str | None = None
    runtime: str | None = None
    description: str | None = None
    screenshots: list[str] = field(default_factory=list)
    detail_meta: dict[str, str] = field(default_factory=dict)
    filter_links: dict[str, list[dict[str, str]]] = field(default_factory=dict)
    streams: list[dict[str, str]] = field(default_factory=list)
    external_links: list[dict[str, str]] = field(default_factory=list)
    related: list[dict[str, Any]] = field(default_factory=list)


# ---------------------------------------------------------------------------
# Async HTTP Client with curl_cffi anti-Cloudflare fallback
# ---------------------------------------------------------------------------
class AsyncFetcher:
    def __init__(self) -> None:
        self._client: httpx.AsyncClient | None = None

    def get_client(self) -> httpx.AsyncClient:
        if self._client is None or self._client.is_closed:
            limits = httpx.Limits(max_keepalive_connections=25, max_connections=50)
            self._client = httpx.AsyncClient(
                headers=HEADERS,
                limits=limits,
                follow_redirects=True,
                timeout=httpx.Timeout(18.0, connect=8.0),
            )
        return self._client

    async def close(self) -> None:
        if self._client and not self._client.is_closed:
            await self._client.aclose()

    def _curl_get_sync(self, url: str, headers: dict[str, str], timeout: float, allow_redirects: bool = True):
        if curl_requests is None:
            return None
        return curl_requests.get(
            url,
            impersonate="chrome",
            headers=headers,
            timeout=timeout,
            allow_redirects=allow_redirects,
        )

    def _curl_post_sync(self, url: str, json_body: dict, headers: dict[str, str], timeout: float):
        if curl_requests is None:
            return None
        return curl_requests.post(
            url,
            json=json_body,
            impersonate="chrome",
            headers=headers,
            timeout=timeout,
        )

    async def get(
        self,
        url: str,
        *,
        headers: dict[str, str] | None = None,
        timeout: float = 18.0,
        follow_redirects: bool = True,
    ) -> tuple[int, str, str, dict[str, str]]:
        """Returns (status_code, final_url, text, response_headers)."""
        req_headers = dict(HEADERS)
        if headers:
            req_headers.update(headers)

        client = self.get_client()
        try:
            r = await client.get(
                url,
                headers=req_headers,
                timeout=timeout,
                follow_redirects=follow_redirects,
            )
            if r.status_code not in (403, 503):
                return r.status_code, str(r.url), r.text, dict(r.headers)
        except Exception as e:
            print(f"  [httpx err] {url}: {e}", file=sys.stderr)

        # Fallback to curl_cffi on 403/503 or TLS error
        if curl_requests is not None:
            try:
                cr = await asyncio.to_thread(
                    self._curl_get_sync, url, req_headers, timeout, follow_redirects
                )
                if cr is not None:
                    return cr.status_code, str(cr.url), cr.text, dict(cr.headers)
            except Exception as e:
                print(f"  [curl_cffi err] {url}: {e}", file=sys.stderr)

        return 0, url, "", {}

    async def get_bytes(
        self,
        url: str,
        *,
        headers: dict[str, str] | None = None,
        timeout: float = 20.0,
    ) -> tuple[int, bytes, dict[str, str]]:
        req_headers = dict(HEADERS)
        if headers:
            req_headers.update(headers)
        client = self.get_client()
        try:
            r = await client.get(url, headers=req_headers, timeout=timeout, follow_redirects=True)
            if r.status_code == 200:
                return r.status_code, r.content, dict(r.headers)
        except Exception:
            pass
        if curl_requests is not None:
            try:
                cr = await asyncio.to_thread(self._curl_get_sync, url, req_headers, timeout, True)
                if cr is not None:
                    return cr.status_code, cr.content, dict(cr.headers)
            except Exception:
                pass
        return 0, b"", {}

    async def post_json(
        self,
        url: str,
        payload: dict[str, Any],
        *,
        headers: dict[str, str] | None = None,
        timeout: float = 12.0,
    ) -> tuple[int, dict[str, Any]]:
        req_headers = {"User-Agent": UA, "Accept": "application/json"}
        if headers:
            req_headers.update(headers)
        client = self.get_client()
        try:
            r = await client.post(url, json=payload, headers=req_headers, timeout=timeout)
            if r.status_code == 200:
                return r.status_code, r.json()
        except Exception:
            pass
        if curl_requests is not None:
            try:
                cr = await asyncio.to_thread(self._curl_post_sync, url, payload, req_headers, timeout)
                if cr is not None and cr.status_code == 200:
                    return cr.status_code, cr.json()
            except Exception:
                pass
        return 0, {}


fetcher = AsyncFetcher()


async def get_html(url: str, timeout: float = 18.0, referer: str | None = None) -> str | None:
    hdrs = {"Referer": referer} if referer else None
    status, _, text, _ = await fetcher.get(url, headers=hdrs, timeout=timeout)
    if 200 <= status < 400 and text:
        return text
    return None


def _int_or_none(text: str) -> int | None:
    m = NUM_RE.search(text or "")
    return int(m.group().replace(",", "")) if m else None


def _url_to_path(url: str) -> str:
    if not url:
        return "/"
    if url.startswith(BASE):
        p = url[len(BASE):]
        return p if p.startswith("/") else f"/{p}"
    parsed = urlparse(url)
    return parsed.path or "/"


def _upgrade_thumb_to_cover(thumb: str | None) -> str | None:
    if not thumb:
        return None
    return re.sub(r"-\d+x\d+(\.[a-zA-Z]{3,4})$", r"\1", thumb)


def parse_stats(block) -> tuple[int | None, int | None, int | None]:
    out = {"fa-eye": None, "fa-heart": None, "fa-comment": None}
    if block is None:
        return None, None, None
    for icon in block.find_all("i"):
        classes = " ".join(icon.get("class", []))
        for key in out:
            if key in classes:
                nxt = icon.next_sibling
                out[key] = _int_or_none(str(nxt)) if nxt else None
    if all(v is None for v in out.values()):
        nums = [_int_or_none(x) for x in NUM_RE.findall(block.get_text(" "))]
        nums = [n for n in nums if n is not None]
        if len(nums) >= 3:
            return nums[0], nums[1], nums[2]
    return out["fa-eye"], out["fa-heart"], out["fa-comment"]


def extract_pagination(soup: BeautifulSoup, current_page: int = 1) -> tuple[int, bool]:
    total_pages = current_page
    pages_span = soup.select_one(".wp-pagenavi .pages")
    if pages_span:
        m = re.search(r"of\s+([\d,]+)", pages_span.get_text(" ", strip=True), re.I)
        if m:
            val = _int_or_none(m.group(1))
            if val and val > total_pages:
                total_pages = val

    for a in soup.select(".wp-pagenavi a[href], .nav-links a[href], a.page-numbers[href]"):
        href = a.get("href", "")
        m = re.search(r"/page/(\d+)", href)
        if m:
            pnum = int(m.group(1))
            if pnum > total_pages:
                total_pages = pnum
        txt_num = _int_or_none(a.get_text(strip=True))
        if txt_num and txt_num > total_pages and "page" in " ".join(a.get("class", [])).lower():
            total_pages = txt_num

    has_more = current_page < total_pages or bool(
        soup.select_one(".wp-pagenavi a.nextpostslink, .nav-links a.next")
    )
    return total_pages, has_more


def parse_listing(html: str, rank_period: str = "today") -> tuple[list[Item], int, bool, str]:
    soup = BeautifulSoup(html, "lxml")
    items: list[Item] = []

    page_title = ""
    h1 = soup.select_one("h1.page-title, header.page-header h1, h1.entry-title")
    if h1:
        page_title = re.sub(r"\s+", " ", h1.get_text(" ", strip=True)).strip()

    for card in soup.select("div.inside-article"):
        link = card.select_one("div.imgg a[href]") or card.select_one("div.grid1 h2 a[href]")
        if not link:
            continue
        url = link["href"].split("?")[0]
        m = POST_ID_RE.search(url)
        if not m:
            continue

        title_el = card.select_one("div.grid1 h2 a")
        title = (title_el.get("title") or title_el.get_text(" ", strip=True)) if title_el else ""
        title = re.sub(r"\s+", " ", title).strip()

        img = card.select_one("div.imgg img")
        thumbnail = (img.get("src") or img.get("data-src")) if img else None

        tags = [a.get_text(strip=True) for a in card.select("div.grid3 p.tags a")]
        views, likes, comments = parse_stats(card.select_one("div.javstats"))
        date_el = card.select_one("div.date")
        code_m = CODE_RE.search(title)

        items.append(
            Item(
                post_id=m.group(1),
                code=code_m.group(1).upper() if code_m else None,
                title=title,
                url=url,
                thumbnail=thumbnail,
                cover_url=_upgrade_thumb_to_cover(thumbnail),
                tags=tags,
                views=views,
                likes=likes,
                comments=comments,
                date=date_el.get_text(strip=True) if date_el else None,
            )
        )

    if not items:
        panel_id = f"#content-{rank_period}" if rank_period in ("today", "week", "month", "alltime") else "#content-today"
        panel = soup.select_one(panel_id) or soup
        for rank_card in panel.select("article.rank-item"):
            link = rank_card.select_one("a.rank-thumb-link[href], h3.rank-title a[href]")
            if not link:
                continue
            url = link["href"].split("?")[0]
            m = POST_ID_RE.search(url)
            if not m:
                continue
            title_el = rank_card.select_one("h3.rank-title a")
            title = (link.get("title") or (title_el.get_text(" ", strip=True) if title_el else "")).strip()
            img = rank_card.select_one("img")
            thumbnail = (img.get("src") or img.get("data-src")) if img else None
            code_m = CODE_RE.search(title)
            views_el = rank_card.select_one(".rank-meta, .rank-views")
            views = _int_or_none(views_el.get_text(" ", strip=True)) if views_el else None
            badge_el = rank_card.select_one(".rank-badge")
            date_str = badge_el.get_text(strip=True) if badge_el else None

            items.append(
                Item(
                    post_id=m.group(1),
                    code=code_m.group(1).upper() if code_m else None,
                    title=title,
                    url=url,
                    thumbnail=thumbnail,
                    cover_url=_upgrade_thumb_to_cover(thumbnail),
                    views=views,
                    date=date_str,
                )
            )

    total_pages, has_more = extract_pagination(soup, 1)
    return items, total_pages, has_more, page_title


def parse_detail(html: str, item: Item) -> Item:
    soup = BeautifulSoup(html, "lxml")

    if not item.title:
        h1 = soup.select_one("h1.titl, h1.entry-title, h1")
        if h1:
            item.title = re.sub(r"\s+", " ", h1.get_text(" ", strip=True)).strip()

    meta: dict[str, str] = {}
    filter_links: dict[str, list[dict[str, str]]] = {
        "category": [],
        "director": [],
        "studio": [],
        "label": [],
        "series": [],
        "tags": [],
        "actor": [],
        "actress": [],
    }

    for li in soup.select(".infoleft li, .infometa li"):
        text = li.get_text(" ", strip=True)
        if ":" not in text:
            continue
        k, v = text.split(":", 1)
        k_clean, v_clean = k.strip().lower(), v.strip()
        if v_clean:
            meta[k_clean] = v_clean

        links_in_li = []
        seen_hrefs = set()
        for a in li.select("a[href]"):
            name = a.get_text(" ", strip=True)
            href = a.get("href", "").strip()
            if name and href and href not in seen_hrefs:
                seen_hrefs.add(href)
                links_in_li.append({
                    "name": name,
                    "url": href,
                    "path": _url_to_path(href),
                })

        if links_in_li:
            if "category" in k_clean:
                filter_links["category"] = links_in_li
            elif "director" in k_clean:
                filter_links["director"] = links_in_li
            elif "studio" in k_clean or "maker" in k_clean:
                filter_links["studio"] = links_in_li
            elif "label" in k_clean:
                filter_links["label"] = links_in_li
            elif "series" in k_clean:
                filter_links["series"] = links_in_li
            elif "tag" in k_clean:
                filter_links["tags"] = links_in_li
            elif "actress" in k_clean:
                filter_links["actress"] = links_in_li
            elif "actor" in k_clean:
                filter_links["actor"] = links_in_li

    item.detail_meta = meta
    item.filter_links = filter_links

    if not item.code:
        if meta.get("code"):
            item.code = meta["code"].strip().upper()
        else:
            code_m = CODE_RE.search(item.title)
            if code_m:
                item.code = code_m.group(1).upper()

    actresses = [x["name"] for x in filter_links.get("actress", [])]
    if not actresses:
        actresses = [a.get_text(strip=True) for a in soup.select(".imageprof a") if a.get_text(strip=True)]
    if not actresses and meta.get("actress"):
        actresses = [x.strip() for x in meta["actress"].split(",") if x.strip()]
    item.actress = actresses

    item.maker = meta.get("maker") or meta.get("studio")
    item.label = meta.get("label")
    item.series = meta.get("series")
    item.director = meta.get("director")
    item.actor = meta.get("actor")
    item.category = meta.get("category")
    item.release_date = meta.get("release date") or meta.get("released date")
    item.runtime = meta.get("runtime") or meta.get("length")

    if not item.tags:
        if filter_links.get("tags"):
            item.tags = [x["name"] for x in filter_links["tags"]]
        elif meta.get("tags"):
            item.tags = [t.strip() for t in meta["tags"].split(",") if t.strip()]

    desc = soup.select_one(".texto")
    if desc:
        item.description = re.sub(r"\s+", " ", desc.get_text(" ", strip=True))[:4000]

    shots = []
    for img in soup.select(".large-screenshot img, .large-screenimg img, .screenimg img, .gallery img"):
        src = img.get("src") or img.get("data-src")
        if src and not src.startswith("data:"):
            shots.append(src)
    item.screenshots = list(dict.fromkeys(shots))
    if item.screenshots:
        item.cover_url = item.screenshots[0]
    elif item.thumbnail:
        item.cover_url = _upgrade_thumb_to_cover(item.thumbnail)
    if not item.thumbnail and item.cover_url:
        item.thumbnail = item.cover_url

    # Extract Stream Players
    streams: list[dict[str, str]] = []
    for idx, a in enumerate(soup.select("a.wp-btn-iframe__shortcode")):
        loc = a.get("data-localize", "").strip()
        name = a.get_text(" ", strip=True) or f"STREAM {idx + 1}"
        if not loc:
            continue
        m = re.search(rf"var\s+{re.escape(loc)}\s*=\s*(\{{.*?\}});", html)
        if not m:
            continue
        try:
            data = json.loads(m.group(1))
            b64 = data.get("iframe_url", "")
            if not b64:
                continue
            iframe_url = base64.b64decode(b64).decode("utf-8", errors="replace")
            streams.append({
                "id": loc,
                "name": name,
                "iframe_url": iframe_url,
            })
        except Exception:
            pass
    item.streams = streams

    # Extract External Download / Page links
    ext_links: list[dict[str, str]] = []
    posts_el = soup.select_one(".posts") or soup
    for a in posts_el.select('a[target="_blank"][rel*="nofollow"], .dlbutton a[href]'):
        href = a.get("href", "").strip()
        txt = a.get_text(" ", strip=True)
        if not href or not txt or "live cams" in txt.lower() or "mayzaent" in href.lower():
            continue
        ext_links.append({
            "name": txt,
            "url": href,
        })
    item.external_links = ext_links

    # Extract Related items embedded on the page (if present)
    related: list[dict[str, Any]] = []
    seen_rel = {item.post_id}
    for rel_el in soup.select(".yarpp-related a[href], .related-posts a[href], .crp_related a[href], .relpost-block-single[href]"):
        r_href = (rel_el.get("href") or "").split("?")[0]
        rm = POST_ID_RE.search(r_href)
        if not rm or rm.group(1) in seen_rel:
            continue
        seen_rel.add(rm.group(1))
        r_img = rel_el.select_one("img")
        r_thumb = (r_img.get("src") or r_img.get("data-src")) if r_img else None
        r_title = (rel_el.get("title") or rel_el.get_text(" ", strip=True) or (r_img.get("alt") if r_img else "") or "").strip()
        if not r_title:
            continue
        r_code_m = CODE_RE.search(r_title)
        related.append({
            "post_id": rm.group(1),
            "code": r_code_m.group(1).upper() if r_code_m else f"JAV-{rm.group(1)}",
            "title": r_title,
            "url": r_href,
            "thumbnail": r_thumb,
            "cover_url": _upgrade_thumb_to_cover(r_thumb),
        })
    item.related = related[:12]

    return item


# ---------------------------------------------------------------------------
# Stream Extraction Engine (.m3u8 / .mp4 + Quality Variants + Subtitles)
# ---------------------------------------------------------------------------
def unpack_dean_edwards(html: str) -> list[str]:
    results = []
    pattern = re.compile(
        r"eval\(function\(p,a,c,k,e,[dr]\)\{.*?\}\('(.*?)',(\d+),(\d+),'(.*?)'\.split\('\|'\)",
        re.DOTALL,
    )
    alphabet = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
    for m in pattern.finditer(html):
        p, a, _, k_str = m.group(1), int(m.group(2)), int(m.group(3)), m.group(4)
        k = k_str.split("|")

        def repl(match):
            word = match.group(0)
            try:
                if a <= 36:
                    idx = int(word, a)
                else:
                    idx = 0
                    for ch in word:
                        idx = idx * a + alphabet.index(ch)
                if 0 <= idx < len(k) and k[idx]:
                    return k[idx]
            except Exception:
                pass
            return word

        unpacked = re.sub(r"\b[0-9a-zA-Z]+\b", repl, p)
        results.append(unpacked)
    return results


def _decode_voe(html: str) -> tuple[str | None, list[dict[str, str]]]:
    m = re.search(r'<script type="application/json">\s*\[\s*"([^"]+)"\s*\]\s*</script>', html)
    if not m:
        return None, []
    try:
        raw = m.group(1)
        s1 = codecs.decode(raw, "rot_13")
        for tok in ["@$", "^^", "~@", "%?", "*~", "!!", "#&"]:
            s1 = s1.replace(tok, "")
        b1 = base64.b64decode(s1 + "=" * (-len(s1) % 4)).decode("utf-8", errors="replace")
        s2 = "".join(chr(ord(c) - 3) for c in b1)
        s3 = s2[::-1]
        b2 = base64.b64decode(s3 + "=" * (-len(s3) % 4)).decode("utf-8", errors="replace")
        data = json.loads(b2)
        url = data.get("source") or data.get("direct_access_url")
        subs: list[dict[str, str]] = []
        for cap in data.get("captions") or []:
            if isinstance(cap, dict) and cap.get("file"):
                subs.append({
                    "label": str(cap.get("label") or "Subtítulos"),
                    "url": str(cap["file"]),
                })
        return url, subs
    except Exception:
        return None, []


async def _decode_dood(html: str, final_url: str) -> str | None:
    m = re.search(r"(/pass_md5/[^'\"\s]+)", html)
    if not m:
        return None
    try:
        pass_path = m.group(1)
        parsed = urlparse(final_url)
        origin = f"{parsed.scheme}://{parsed.netloc}"
        status, _, text, _ = await fetcher.get(
            origin + pass_path,
            headers={"Referer": final_url},
            timeout=10.0,
        )
        if status == 200 and text.strip().startswith("http"):
            token = pass_path.split("/")[-1]
            rand_str = "".join(random.choices(string.ascii_letters + string.digits, k=10))
            expiry = int(time.time() * 1000)
            return f"{text.strip()}{rand_str}?token={token}&expiry={expiry}"
    except Exception:
        pass
    return None


async def _decode_vidara(final_url: str) -> tuple[str | None, list[dict[str, str]]]:
    try:
        parsed = urlparse(final_url)
        filecode = parsed.path.rstrip("/").split("/")[-1]
        if not filecode:
            return None, []
        api_url = f"{parsed.scheme}://{parsed.netloc}/api/stream"
        status, data = await fetcher.post_json(
            api_url,
            {"filecode": filecode, "device": "android", "codecs": []},
            headers={"Referer": final_url, "Origin": f"{parsed.scheme}://{parsed.netloc}"},
            timeout=12.0,
        )
        if status == 200 and isinstance(data, dict):
            subs: list[dict[str, str]] = []
            for sub in data.get("subtitles") or []:
                if isinstance(sub, dict) and sub.get("file_path"):
                    subs.append({
                        "label": str(sub.get("language") or "Subtítulos"),
                        "url": str(sub["file_path"]),
                    })
            return data.get("streaming_url"), subs
    except Exception:
        pass
    return None, []


def _extract_tracks_from_js(js_text: str, base_url: str) -> list[dict[str, str]]:
    subs: list[dict[str, str]] = []
    seen = set()
    for m in re.finditer(r'file\s*:\s*["\']([^"\']+\.(?:vtt|srt)[^"\']*)["\'][^}]*?label\s*:\s*["\']([^"\']+)["\']', js_text, re.I):
        raw_u, label = m.group(1), m.group(2)
        if "empty.srt" in raw_u.lower() or "upload" in label.lower():
            continue
        full_u = urljoin(base_url, raw_u)
        if full_u not in seen:
            seen.add(full_u)
            subs.append({"label": label, "url": full_u})
    return subs


async def _parse_hls_variants(m3u8_url: str, headers: dict[str, str]) -> list[dict[str, Any]]:
    """Fetches a master m3u8 and extracts manual resolution variants (1080p, 720p, 480p, etc.)."""
    variants: list[dict[str, Any]] = []
    try:
        status, final_url, content, _ = await fetcher.get(m3u8_url, headers=headers, timeout=8.0)
        if status != 200 or "#EXT-X-STREAM-INF" not in content:
            return []
        lines = [ln.strip() for ln in content.splitlines() if ln.strip()]
        for i, line in enumerate(lines):
            if line.startswith("#EXT-X-STREAM-INF") and i + 1 < len(lines):
                next_line = lines[i + 1]
                if next_line.startswith("#"):
                    continue
                res_m = re.search(r"RESOLUTION=(\d+)x(\d+)", line)
                bw_m = re.search(r"BANDWIDTH=(\d+)", line)
                height = int(res_m.group(2)) if res_m else 0
                bw = int(bw_m.group(1)) if bw_m else 0
                label = f"{height}p" if height > 0 else (f"{bw // 1000} kbps" if bw else "Alternativa")
                full_u = urljoin(final_url, next_line)
                variants.append({
                    "label": label,
                    "height": height,
                    "bandwidth": bw,
                    "url": full_u,
                })
        # Deduplicate by label & sort highest quality first
        variants.sort(key=lambda x: (x["height"], x["bandwidth"]), reverse=True)
        dedup: list[dict[str, Any]] = []
        seen_labels = set()
        for v in variants:
            if v["label"] not in seen_labels:
                seen_labels.add(v["label"])
                dedup.append(v)
        return dedup
    except Exception:
        return []


async def resolve_javguru_stream(
    iframe_url: str,
    post_url: str = "https://jav.guru/",
) -> dict[str, Any]:
    cache_key = f"stream:{iframe_url}"
    cached = stream_cache.get(cache_key)
    if cached is not None:
        return dict(cached)

    t0 = time.time()
    parsed = urlparse(iframe_url)
    qs = parse_qs(parsed.query)
    real_searcho = None

    for k, vals in qs.items():
        if len(k) == 2 and k.endswith("d") and vals:
            rtype = k[0]
            rev_token = vals[0][::-1]
            real_searcho = f"https://jav.guru/searcho/?{rtype}r={rev_token}"
            break

    if not real_searcho:
        st_s, _, txt_s, _ = await fetcher.get(iframe_url, headers={"Referer": post_url}, timeout=12.0)
        if st_s == 200:
            m_cid = re.search(r"cid:\s*'([^']+)'", txt_s)
            m_rtype = re.search(r"rtype:\s*'([^']+)'", txt_s)
            m_keys = re.search(r"keys:\s*\[([^\]]+)\]", txt_s)
            if m_cid and m_rtype and m_keys:
                soup_s = BeautifulSoup(txt_s, "lxml")
                el = soup_s.find(id=m_cid.group(1))
                if el:
                    keys = [k.strip().strip("'\"") for k in m_keys.group(1).split(",")]
                    token = "".join(el.get(k, "") for k in keys)
                    real_searcho = f"https://jav.guru/searcho/?{m_rtype.group(1)}r={token[::-1]}"

    if not real_searcho:
        return {"ok": False, "error": "No se pudo decodificar el enlace searcho"}

    _, _, _, redir_hdrs = await fetcher.get(
        real_searcho,
        headers={"Referer": iframe_url},
        timeout=12.0,
        follow_redirects=False,
    )
    embed_url = redir_hdrs.get("location") or redir_hdrs.get("Location") or real_searcho
    if embed_url.startswith("//"):
        embed_url = "https:" + embed_url

    _, final_embed_url, emb_html, _ = await fetcher.get(
        embed_url, headers={"Referer": "https://jav.guru/"}, timeout=15.0
    )
    emb_parsed = urlparse(final_embed_url)
    emb_origin = f"{emb_parsed.scheme}://{emb_parsed.netloc}"
    emb_referer = f"{emb_origin}/"

    stream_url: str | None = None
    stream_type = "hls"
    subtitles: list[dict[str, str]] = []

    # 1. Vidara
    if "vidara." in emb_parsed.netloc:
        stream_url, subtitles = await _decode_vidara(final_embed_url)

    # 2. Dean Edwards packed JS
    if not stream_url:
        for unpacked in unpack_dean_edwards(emb_html):
            unpacked_clean = unpacked.replace("\\/", "/")
            subtitles.extend(_extract_tracks_from_js(unpacked_clean, final_embed_url))
            m3u8_matches = re.findall(r'https?://[^\s"\'<>\\]+\.m3u8[^\s"\'<>\\]*', unpacked_clean)
            if m3u8_matches:
                stream_url = m3u8_matches[0]
                stream_type = "hls"
                break
            mp4_matches = re.findall(r'https?://[^\s"\'<>\\]+\.mp4[^\s"\'<>\\]*', unpacked_clean)
            if mp4_matches:
                stream_url = mp4_matches[0]
                stream_type = "mp4"
                break

    # 3. VOE
    if not stream_url:
        voe_url, voe_subs = _decode_voe(emb_html)
        if voe_url:
            stream_url = voe_url
            subtitles.extend(voe_subs)
            stream_type = "hls" if ".m3u8" in voe_url else "mp4"

    # 4. DoodStream
    if not stream_url and ("/pass_md5/" in emb_html or "dood" in emb_html.lower()):
        dood_url = await _decode_dood(emb_html, final_embed_url)
        if dood_url:
            stream_url = dood_url
            stream_type = "mp4"
            emb_referer = final_embed_url

    # 5. Generic raw fallback
    if not stream_url:
        html_clean = emb_html.replace("\\/", "/")
        m3u8_raw = re.findall(r'https?://[^\s"\'<>\\]+\.m3u8[^\s"\'<>\\]*', html_clean)
        if m3u8_raw:
            stream_url = m3u8_raw[0]
            stream_type = "hls"
        else:
            mp4_raw = [
                u for u in re.findall(r'https?://[^\s"\'<>\\]+\.mp4[^\s"\'<>\\]*', html_clean)
                if "Big_Buck_Bunny" not in u and "test-videos.co.uk" not in u
            ]
            if mp4_raw:
                stream_url = mp4_raw[0]
                stream_type = "mp4"

    headers = {
        "User-Agent": UA,
        "Referer": emb_referer,
        "Origin": emb_origin,
    }
    latency_ms = int((time.time() - t0) * 1000)

    if not stream_url:
        return {
            "ok": False,
            "embed_url": final_embed_url,
            "error": "No se encontró stream directo en este servidor",
            "latency_ms": latency_ms,
            "headers": headers,
        }

    qualities: list[dict[str, Any]] = []
    if stream_type == "hls":
        qualities = await _parse_hls_variants(stream_url, headers)

    res = {
        "ok": True,
        "embed_url": final_embed_url,
        "stream_url": stream_url,
        "stream_type": stream_type,
        "latency_ms": latency_ms,
        "headers": headers,
        "qualities": qualities,
        "subtitles": subtitles,
    }
    stream_cache.set(cache_key, res)
    return dict(res)


# ---------------------------------------------------------------------------
# High-Level Async API Functions
# ---------------------------------------------------------------------------
def normalize_query(q: str) -> list[str]:
    q_clean = q.strip()
    queries = [q_clean]
    m = RAW_CODE_RE.match(q_clean)
    if m:
        hyphenated = f"{m.group(1).upper()}-{m.group(2).upper()}"
        if hyphenated.lower() != q_clean.lower():
            queries.insert(0, hyphenated)
    return queries


async def search_items(
    query: str,
    page: int = 1,
    details: bool = False,
) -> dict[str, Any]:
    cache_key = f"search:{query.strip().lower()}:{page}:{details}"
    cached = listing_cache.get(cache_key)
    if cached is not None:
        return cached

    items: list[Item] = []
    total_pages = 1
    has_more = False

    for candidate in normalize_query(query):
        encoded = quote_plus(candidate)
        url = SEARCH_URL.format(query=encoded) if page <= 1 else SEARCH_PAGE_URL.format(page=page, query=encoded)
        html = await get_html(url)
        if html:
            items, total_pages, has_more, _ = parse_listing(html)
            if items:
                break

    q_norm = re.sub(r"[^A-Za-z0-9]", "", query).upper()
    items.sort(
        key=lambda it: 0
        if (it.code and re.sub(r"[^A-Za-z0-9]", "", it.code).upper() == q_norm)
        else 1
    )

    if details and items:
        dhtml = await get_html(items[0].url)
        if dhtml:
            items[0] = parse_detail(dhtml, items[0])

    result = {
        "query": query,
        "page": page,
        "total_pages": max(page, total_pages),
        "has_more": has_more,
        "count": len(items),
        "results": [asdict(it) for it in items],
    }
    listing_cache.set(cache_key, result)
    return result


async def browse_path(
    path: str = "/",
    page: int = 1,
    period: str = "today",
) -> dict[str, Any]:
    clean_path = _url_to_path(path).strip()
    if not clean_path.startswith("/"):
        clean_path = "/" + clean_path
    if not clean_path.endswith("/"):
        clean_path += "/"

    is_random = clean_path == "/random/"
    cache_key = f"browse:{clean_path}:{page}:{period}"
    if not is_random:
        cached = listing_cache.get(cache_key)
        if cached is not None:
            return cached

    if clean_path == "/":
        target_url = BASE + "/" if page <= 1 else LIST_URL.format(page=page)
    elif clean_path == "/most-watched-rank/" or is_random:
        target_url = BASE + clean_path
    else:
        base_clean = re.sub(r"/page/\d+/?$", "/", clean_path)
        target_url = f"{BASE}{base_clean}" if page <= 1 else f"{BASE}{base_clean}page/{page}/"

    html = await get_html(target_url)
    if not html:
        return {
            "path": clean_path,
            "page": page,
            "total_pages": page,
            "has_more": False,
            "title": "",
            "count": 0,
            "results": [],
        }

    items, total_pages, has_more, page_title = parse_listing(html, rank_period=period)
    result = {
        "path": clean_path,
        "page": page,
        "total_pages": max(page, total_pages),
        "has_more": has_more,
        "title": page_title,
        "count": len(items),
        "results": [asdict(it) for it in items],
    }
    if not is_random:
        listing_cache.set(cache_key, result)
    return result


async def fetch_detail_by_url(url: str) -> dict[str, Any] | None:
    if not url.startswith("http"):
        url = urljoin(BASE, url)
    cached = detail_cache.get(url)
    if cached is not None:
        return cached

    html = await get_html(url)
    if not html:
        return None
    m = POST_ID_RE.search(url)
    post_id = m.group(1) if m else "0"
    item = Item(post_id=post_id, code=None, title="", url=url, thumbnail=None)
    item = parse_detail(html, item)

    # If page didn't embed related posts, fetch "Más de esta actriz / estudio" automatically!
    if not item.related:
        rel_path = None
        if item.filter_links.get("actress"):
            rel_path = item.filter_links["actress"][0].get("path")
        elif item.filter_links.get("studio"):
            rel_path = item.filter_links["studio"][0].get("path")
        if rel_path:
            try:
                rel_res = await browse_path(path=rel_path, page=1)
                item.related = [
                    r for r in rel_res.get("results", [])
                    if r.get("post_id") != item.post_id
                ][:10]
            except Exception:
                pass

    res = asdict(item)
    detail_cache.set(url, res)
    return res


async def fetch_taxonomy_list(
    tax_type: str = "tags",
    search_q: str = "",
    limit: int = 250,
) -> list[dict[str, str]]:
    type_map = {
        "tags": "/jav-tags-list/",
        "full_tags": "/tags/",
        "actress": "/jav-actress-list/",
        "actor": "/jav-actors/",
        "label": "/jav-studio-list/",
        "maker": "/jav-makers-list/",
        "series": "/jav-series/",
    }
    rel_path = type_map.get(tax_type, "/jav-tags-list/")
    cached = taxonomy_cache.get(rel_path)

    if cached is None:
        html = await get_html(BASE + rel_path)
        if not html:
            return []
        soup = BeautifulSoup(html, "lxml")
        entries: list[dict[str, str]] = []
        seen = set()

        for a in soup.select('#main a[href*="jav.guru/"], #content a[href*="jav.guru/"], .inside-article a[href*="jav.guru/"]'):
            href = a.get("href", "").strip()
            if not any(seg in href for seg in ["/tag/", "/actress/", "/actor/", "/studio/", "/maker/", "/series/"]):
                continue
            if href in seen:
                continue
            seen.add(href)

            h_el = a.select_one("h2, h3, h4, strong, .tag-title")
            raw_text = re.sub(r"\s+", " ", a.get_text(" ", strip=True)).strip()
            if not raw_text:
                continue

            count_str = ""
            m_cnt = re.search(r"\(?(\d[\d,]*)\s*(?:videos?)?\)?$", raw_text, re.I)
            if m_cnt:
                count_str = m_cnt.group(1)

            if h_el and h_el.get_text(strip=True):
                name = h_el.get_text(strip=True)
            else:
                name = re.sub(r"\s*\(?(\d[\d,]*)\s*(?:videos?)?\)?$", "", raw_text, flags=re.I).strip()
                name = re.sub(r":\s*$", "", name).strip()

            if not name:
                name = raw_text

            entries.append({
                "name": name,
                "count": count_str,
                "url": href,
                "path": _url_to_path(href),
            })
        taxonomy_cache.set(rel_path, entries)
        cached = entries

    if search_q.strip():
        q_low = search_q.strip().lower()
        filtered = [e for e in cached if q_low in e["name"].lower() or q_low in e["path"].lower()]
        return filtered[:limit]

    return cached[:limit]
