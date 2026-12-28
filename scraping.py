#!/usr/bin/env python3
"""
Scraper de jav.guru (listados + fichas opcionales).

Instalación:
    pip install requests beautifulsoup4 lxml

Uso básico (2 páginas, JSONL):
    python javguru_scraper.py --pages 2 --out javguru.jsonl

Uso con fichas completas y CSV:
    python javguru_scraper.py --pages 5 --details --format csv --out jav.guru.csv

Notas:
  * El sitio va detrás de Cloudflare + W3 Total Cache. Si te come con 403,
    instala `pip install curl_cffi` y ejecuta con --engine curl.
  * El listado tiene ~5789 páginas. Usa --pages / --start-page para acotar.
"""

from __future__ import annotations

import argparse
import csv
import json
import random
import re
import sys
import time
from dataclasses import dataclass, asdict, field
from pathlib import Path
from typing import Iterable

import requests
from bs4 import BeautifulSoup
from requests.adapters import HTTPAdapter
from urllib3.util.retry import Retry

BASE = "https://jav.guru"
LIST_URL = BASE + "/page/{page}/"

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
    "Sec-Fetch-Dest": "document",
    "Sec-Fetch-Mode": "navigate",
    "Sec-Fetch-Site": "none",
}

CODE_RE = re.compile(r"^\[([A-Za-z0-9\-_]{2,20})\]")
POST_ID_RE = re.compile(r"jav\.guru/(\d+)/")
NUM_RE = re.compile(r"[\d,]+")


# --------------------------------------------------------------------------- #
# Estructuras
# --------------------------------------------------------------------------- #
@dataclass
class Item:
    post_id: str
    code: str | None
    title: str
    url: str
    thumbnail: str | None
    tags: list[str] = field(default_factory=list)
    views: int | None = None
    likes: int | None = None
    comments: int | None = None
    date: str | None = None
    # campos de ficha (solo con --details)
    actress: list[str] = field(default_factory=list)
    maker: str | None = None
    label: str | None = None
    series: str | None = None
    release_date: str | None = None
    runtime: str | None = None
    description: str | None = None
    screenshots: list[str] = field(default_factory=list)
    detail_meta: dict[str, str] = field(default_factory=dict)


# --------------------------------------------------------------------------- #
# HTTP
# --------------------------------------------------------------------------- #
def build_session(proxy: str | None = None) -> requests.Session:
    s = requests.Session()
    s.headers.update(HEADERS)
    retry = Retry(
        total=4,
        backoff_factor=1.2,
        status_forcelist=(429, 500, 502, 503, 504, 520, 522, 524),
        allowed_methods=("GET",),
        respect_retry_after_header=True,
    )
    adapter = HTTPAdapter(max_retries=retry, pool_connections=8, pool_maxsize=8)
    s.mount("https://", adapter)
    s.mount("http://", adapter)
    if proxy:
        s.proxies = {"http": proxy, "https": proxy}
    return s


def get_html(session, url: str, timeout: int = 30) -> str | None:
    try:
        r = session.get(url, timeout=timeout)
        if r.status_code == 403:
            print(f"  [403] {url} — probablemente Cloudflare. Prueba --engine curl", file=sys.stderr)
            return None
        r.raise_for_status()
        if "charset" not in r.headers.get("Content-Type", ""):
            r.encoding = "utf-8"
        return r.text
    except requests.RequestException as e:
        print(f"  [error] {url}: {e}", file=sys.stderr)
        return None


# --------------------------------------------------------------------------- #
# Parseo
# --------------------------------------------------------------------------- #
def _int_or_none(text: str) -> int | None:
    m = NUM_RE.search(text or "")
    return int(m.group().replace(",", "")) if m else None


def parse_stats(block) -> tuple[int | None, int | None, int | None]:
    """Los contadores van precedidos de iconos fa-eye / fa-heart / fa-comment."""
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


def parse_listing(html: str) -> list[Item]:
    soup = BeautifulSoup(html, "lxml")
    items: list[Item] = []

    for card in soup.select("div.row div.inside-article"):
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
        thumbnail = None
        if img:
            thumbnail = img.get("src") or img.get("data-src")

        tags = [a.get_text(strip=True) for a in card.select("div.grid3 p.tags a")]
        views, likes, comments = parse_stats(card.select_one("div.javstats"))
        date_el = card.select_one("div.date")
        code_m = CODE_RE.match(title)

        items.append(
            Item(
                post_id=m.group(1),
                code=code_m.group(1).upper() if code_m else None,
                title=title,
                url=url,
                thumbnail=thumbnail,
                tags=tags,
                views=views,
                likes=likes,
                comments=comments,
                date=date_el.get_text(strip=True) if date_el else None,
            )
        )
    return items


def parse_detail(html: str, item: Item) -> Item:
    soup = BeautifulSoup(html, "lxml")

    meta: dict[str, str] = {}
    for li in soup.select(".infoleft li, .infometa li"):
        text = li.get_text(" ", strip=True)
        if ":" in text:
            k, v = text.split(":", 1)
            k, v = k.strip().lower(), v.strip()
            if v:
                meta[k] = v
    item.detail_meta = meta

    item.actress = [a.get_text(strip=True) for a in soup.select(".imageprof a")]
    item.maker = meta.get("maker") or meta.get("studio")
    item.label = meta.get("label")
    item.series = meta.get("series")
    item.release_date = meta.get("release date") or meta.get("released date")
    item.runtime = meta.get("runtime") or meta.get("length")

    desc = soup.select_one(".texto") or soup.select_one(".wp-content")
    if desc:
        item.description = re.sub(r"\s+", " ", desc.get_text(" ", strip=True))[:4000]

    shots = []
    for img in soup.select(".large-screenshot img, .large-screenimg img"):
        src = img.get("src") or img.get("data-src")
        if src:
            shots.append(src)
    item.screenshots = list(dict.fromkeys(shots))
    return item


# --------------------------------------------------------------------------- #
# Persistencia
# --------------------------------------------------------------------------- #
def load_seen(path: Path) -> set[str]:
    seen: set[str] = set()
    if not path.exists():
        return seen
    try:
        with path.open(encoding="utf-8") as fh:
            if path.suffix == ".jsonl":
                for line in fh:
                    line = line.strip()
                    if line:
                        seen.add(json.loads(line)["post_id"])
            else:
                for row in csv.DictReader(fh):
                    if row.get("post_id"):
                        seen.add(row["post_id"])
    except (json.JSONDecodeError, KeyError, csv.Error):
        pass
    return seen


class Writer:
    FIELDS = [f for f in Item.__dataclass_fields__]

    def __init__(self, path: Path, fmt: str):
        self.path, self.fmt, self._fh, self._csv = path, fmt, None, None
        new = not path.exists() or path.stat().st_size == 0
        if fmt == "csv":
            self._fh = path.open("a", newline="", encoding="utf-8")
            self._csv = csv.DictWriter(self._fh, fieldnames=self.FIELDS, extrasaction="ignore")
            if new:
                self._csv.writeheader()
        else:
            self._fh = path.open("a", encoding="utf-8")

    def write(self, item: Item) -> None:
        row = asdict(item)
        row["tags"] = ";".join(item.tags)
        row["actress"] = ";".join(item.actress)
        row["screenshots"] = ";".join(item.screenshots)
        row["detail_meta"] = json.dumps(item.detail_meta, ensure_ascii=False)
        if self.fmt == "csv":
            self._csv.writerow(row)
        else:
            self._fh.write(json.dumps(row, ensure_ascii=False) + "\n")
        self._fh.flush()

    def close(self) -> None:
        if self._fh:
            self._fh.close()


# --------------------------------------------------------------------------- #
# Main
# --------------------------------------------------------------------------- #
def run(args: argparse.Namespace) -> None:
    out = Path(args.out)
    writer = Writer(out, args.format)
    seen = load_seen(out)
    if seen:
        print(f"Reanudando: {len(seen)} entradas ya presentes en {out}")

    session = build_session(args.proxy)
    total = 0
    pages = range(args.start_page, args.start_page + args.pages)

    try:
        for page in pages:
            url = LIST_URL.format(page=page)
            print(f"[page {page}] {url}")
            html = get_html(session, url)
            if not html:
                continue

            items = parse_listing(html)
            if not items:
                print("  sin resultados — ¿fin del listado o bloqueo?")
                break

            for item in items:
                if item.post_id in seen:
                    continue
                if args.tag and not (set(args.tag) & set(item.tags)):
                    continue

                if args.details:
                    detail_html = get_html(session, item.url)
                    if detail_html:
                        item = parse_detail(detail_html, item)
                    time.sleep(random.uniform(args.delay / 2, args.delay))

                writer.write(item)
                seen.add(item.post_id)
                total += 1
                print(f"  + {item.code or item.post_id} | {item.title[:70]}")

            time.sleep(random.uniform(args.delay, args.delay * 2))
    except KeyboardInterrupt:
        print("\nInterrumpido por el usuario.")
    finally:
        writer.close()

    print(f"\nListo: {total} entradas nuevas en {out} ({len(seen)} totales)")


def cli() -> argparse.Namespace:
    p = argparse.ArgumentParser(description="Scraper de jav.guru")
    p.add_argument("--pages", type=int, default=1, help="número de páginas a recorrer")
    p.add_argument("--start-page", type=int, default=1, help="página inicial")
    p.add_argument("--out", default="jav.guru.jsonl", help="archivo de salida")
    p.add_argument("--format", choices=("jsonl", "csv"), default="jsonl")
    p.add_argument("--delay", type=float, default=1.5, help="segundos entre peticiones")
    p.add_argument("--details", action="store_true", help="entrar a cada ficha (mucho más lento)")
    p.add_argument("--tag", action="append", help="filtrar por tag, repetible: --tag creampie")
    p.add_argument("--proxy", help="proxy, ej. http://127.0.0.1:8080")
    p.add_argument("--engine", choices=("requests", "curl"), default="requests")
    return p.parse_args()


if __name__ == "__main__":
    args = cli()
    if args.engine == "curl":
        try:
            from curl_cffi import requests as creq
        except ImportError:
            sys.exit("Instala curl_cffi: pip install curl_cffi")
        # monkeypatch mínimo para imitar TLS de Chrome
        _orig = requests.Session.get

        def patched(self, url, **kw):
            return creq.get(url, impersonate="chrome", headers=self.headers, **kw)

        requests.Session.get = patched  # type: ignore[method-assign]
    run(args)