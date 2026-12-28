import re
from contextlib import asynccontextmanager
from urllib.parse import quote, urljoin, urlparse

import httpx
from fastapi import FastAPI, Query, HTTPException, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import Response, StreamingResponse

from scraping import (
    fetcher,
    search_items,
    browse_path,
    fetch_detail_by_url,
    fetch_taxonomy_list,
    resolve_javguru_stream,
    HEADERS,
    UA,
)


@asynccontextmanager
async def lifespan(app: FastAPI):
    yield
    await fetcher.close()


app = FastAPI(title="Hououin Pi KyouCodeJ Guru API", version="2.0.0", lifespan=lifespan)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)


@app.get("/")
async def read_root():
    return {
        "message": "El Psy Kongroo - KyouCodeJ Guru API Operativa v2.0.0 (Async + curl_cffi)",
        "status": "online",
        "version": "2.0.0",
        "repo": "HououinKyoumaa/KyouJavs",
        "endpoints": [
            "/health",
            "/browse?path=/&page=1",
            "/search?q=MIDE-707&page=1",
            "/taxonomy?type=tags&q=",
            "/detail?url=...",
            "/resolve_stream?iframe_url=...",
            "/stream/m3u8?url=...&referer=...",
            "/stream/ts?url=...&referer=...",
            "/subtitle?url=...&referer=...",
            "/image?url=...",
            "/version",
        ],
    }


@app.get("/health")
async def health():
    return {"status": "ok", "service": "guru-backend", "version": "2.0.0"}


@app.get("/version")
async def get_version():
    return {
        "version": "2.0.0",
        "repo": "HououinKyoumaa/KyouJavs",
        "update_json": "https://raw.githubusercontent.com/HououinKyoumaa/KyouJavs/main/update.json",
    }


@app.get("/browse")
async def api_browse(
    path: str = Query("/", description="Ruta en jav.guru, ej. /, /category/english-subbed/, /tag/affair/"),
    page: int = Query(1, ge=1),
    period: str = Query("today", description="Para /most-watched-rank/: today, week, month, alltime"),
):
    return await browse_path(path=path, page=page, period=period)


@app.get("/recent")
async def api_recent(page: int = Query(1, ge=1)):
    return await browse_path(path="/", page=page)


@app.get("/search")
async def api_search(
    q: str = Query(..., min_length=1, description="Código o término a buscar, ej. MIDE-707"),
    page: int = Query(1, ge=1),
    details: bool = Query(False),
):
    return await search_items(q, page=page, details=details)


@app.get("/code/{code}")
async def get_by_code(code: str, details: bool = Query(True)):
    data = await search_items(code, page=1, details=details)
    results = data.get("results", [])
    if not results:
        raise HTTPException(status_code=404, detail=f"No se encontró el código {code}")
    return {
        "code": code.upper(),
        "count": len(results),
        "item": results[0],
        "results": results,
    }


@app.get("/taxonomy")
async def api_taxonomy(
    type: str = Query("tags", description="tags, full_tags, actress, actor, label, maker, series"),
    q: str = Query("", description="Filtro opcional por nombre"),
    limit: int = Query(250, ge=1, le=1000),
):
    items = await fetch_taxonomy_list(tax_type=type, search_q=q, limit=limit)
    return {
        "type": type,
        "query": q,
        "count": len(items),
        "results": items,
    }


@app.get("/detail")
async def api_detail(url: str = Query(..., min_length=3)):
    item = await fetch_detail_by_url(url)
    if not item:
        raise HTTPException(status_code=404, detail="No se pudo obtener la ficha")
    return item


@app.get("/resolve_stream")
async def api_resolve_stream(
    iframe_url: str = Query(..., min_length=5),
    post_url: str = Query("https://jav.guru/"),
):
    res = await resolve_javguru_stream(iframe_url=iframe_url, post_url=post_url)
    if res.get("ok") and res.get("stream_url"):
        s_url = res["stream_url"]
        ref = res.get("headers", {}).get("Referer", "https://jav.guru/")
        enc_ref = quote(ref, safe="")
        if res.get("stream_type") == "hls":
            res["proxy_url"] = f"/stream/m3u8?url={quote(s_url, safe='')}&referer={enc_ref}"
        else:
            res["proxy_url"] = f"/stream/ts?url={quote(s_url, safe='')}&referer={enc_ref}"

        # Add proxy_url to each quality variant
        for qv in res.get("qualities") or []:
            q_url = qv.get("url", "")
            if q_url:
                qv["proxy_url"] = f"/stream/m3u8?url={quote(q_url, safe='')}&referer={enc_ref}"

        # Add proxy_url to subtitles
        for sub in res.get("subtitles") or []:
            sub_u = sub.get("url", "")
            if sub_u:
                sub["proxy_url"] = f"/subtitle?url={quote(sub_u, safe='')}&referer={enc_ref}"

    return res


@app.get("/subtitle")
async def proxy_subtitle(
    url: str = Query(...),
    referer: str = Query("https://jav.guru/"),
):
    parsed_ref = urlparse(referer)
    origin = f"{parsed_ref.scheme}://{parsed_ref.netloc}" if parsed_ref.netloc else "https://jav.guru"
    status, _, text, _ = await fetcher.get(
        url,
        headers={"User-Agent": UA, "Referer": referer, "Origin": origin},
        timeout=15.0,
    )
    if status != 200 or not text:
        raise HTTPException(status_code=502, detail="No se pudo obtener el subtítulo")
    return Response(content=text, media_type="text/vtt; charset=utf-8")


@app.get("/stream/m3u8")
async def proxy_m3u8(
    url: str = Query(...),
    referer: str = Query("https://jav.guru/"),
    prefix: str = Query("/guru", description="Prefijo de ruta en Tailscale o vacío en LAN"),
):
    try:
        parsed_ref = urlparse(referer)
        origin = f"{parsed_ref.scheme}://{parsed_ref.netloc}" if parsed_ref.netloc else "https://jav.guru"
        headers = {
            "User-Agent": UA,
            "Referer": referer,
            "Origin": origin,
        }
        status, final_url, content, _ = await fetcher.get(url, headers=headers, timeout=20.0)
        if status != 200:
            raise HTTPException(status_code=502, detail=f"Error obteniendo m3u8 ({status})")

        if "#EXTM3U" not in content:
            raise HTTPException(status_code=502, detail="Respuesta no es un playlist HLS válido")

        base_url = final_url
        clean_prefix = prefix.rstrip("/")
        enc_ref = quote(referer, safe="")
        enc_pref = quote(clean_prefix, safe="")

        lines = []
        for line in content.splitlines():
            line_str = line.strip()
            if not line_str:
                lines.append(line)
                continue
            if line_str.startswith("#"):
                if 'URI="' in line_str:
                    def repl_uri(m):
                        full_u = urljoin(base_url, m.group(1))
                        ep = f"{clean_prefix}/stream/m3u8" if ".m3u8" in full_u else f"{clean_prefix}/stream/ts"
                        return f'URI="{ep}?url={quote(full_u, safe="")}&referer={enc_ref}&prefix={enc_pref}"'
                    lines.append(re.sub(r'URI="([^"]+)"', repl_uri, line_str))
                else:
                    lines.append(line)
            else:
                full_u = urljoin(base_url, line_str)
                ep = f"{clean_prefix}/stream/m3u8" if ".m3u8" in full_u else f"{clean_prefix}/stream/ts"
                lines.append(f"{ep}?url={quote(full_u, safe='')}&referer={enc_ref}&prefix={enc_pref}")

        return Response(
            content="\n".join(lines),
            media_type="application/vnd.apple.mpegurl",
            headers={"Cache-Control": "no-cache"},
        )
    except HTTPException:
        raise
    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))


@app.get("/stream/ts")
async def proxy_ts(
    request: Request,
    url: str = Query(...),
    referer: str = Query("https://jav.guru/"),
):
    try:
        parsed_ref = urlparse(referer)
        origin = f"{parsed_ref.scheme}://{parsed_ref.netloc}" if parsed_ref.netloc else "https://jav.guru"
        headers = {
            "User-Agent": UA,
            "Referer": referer,
            "Origin": origin,
        }
        if "range" in request.headers:
            headers["Range"] = request.headers["range"]

        client = httpx.AsyncClient(headers=headers, timeout=25.0, follow_redirects=True)
        req = client.build_request("GET", url)
        r = await client.send(req, stream=True)

        async def iter_chunks():
            try:
                async for chunk in r.aiter_bytes(chunk_size=65536):
                    yield chunk
            finally:
                await r.aclose()
                await client.aclose()

        resp_headers = {}
        for h in ("content-range", "accept-ranges", "content-length"):
            if h in r.headers:
                resp_headers[h] = r.headers[h]

        return StreamingResponse(
            iter_chunks(),
            status_code=r.status_code,
            media_type=r.headers.get("content-type", "video/mp2t"),
            headers=resp_headers,
        )
    except Exception as e:
        raise HTTPException(status_code=502, detail=str(e))


@app.get("/image")
async def proxy_image(
    url: str = Query(..., min_length=5),
    download: bool = Query(False),
    filename: str = Query("cover.jpg"),
):
    try:
        headers = {
            "User-Agent": HEADERS["User-Agent"],
            "Referer": "https://jav.guru/",
            "Accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
        }
        status, content, r_hdrs = await fetcher.get_bytes(url, headers=headers, timeout=20.0)
        if status != 200 or not content:
            raise HTTPException(status_code=502, detail="No se pudo obtener la imagen")
        content_type = r_hdrs.get("content-type") or r_hdrs.get("Content-Type") or "image/jpeg"
        resp_headers = {"Cache-Control": "public, max-age=86400"}
        if download:
            safe_name = re.sub(r"[^A-Za-z0-9._\-]", "_", filename)
            resp_headers["Content-Disposition"] = f'attachment; filename="{safe_name}"'
        return Response(
            content=content,
            media_type=content_type,
            headers=resp_headers,
        )
    except HTTPException:
        raise
    except Exception as e:
        raise HTTPException(status_code=502, detail=str(e))
