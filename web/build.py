#!/usr/bin/env python3
"""Builds the website into public/. See README.md."""
import html
import json
import re
import sys
from pathlib import Path

WEB = Path(__file__).resolve().parent
ROOT, OUT = WEB.parent, WEB / "public"
SITE = "https://paceleft.tynamics.com"
REPO = "https://github.com/leegeng/paceleft"

TEXT = {
    "en": dict(
        home="/", other="ko", switch="한국어", locale="en_US", skip="Skip to content",
        nav=[("/#install", "Install"), ("/#guides", "Guides"), ("/support/", "Support"), (REPO, "GitHub")],
        foot=[("/privacy/", "Privacy"), ("/support/", "Support"), (REPO, "Source code"), (REPO + "/blob/main/LICENSE", "MIT License")],
        legal="PaceLeft is an independent project. It isn't affiliated with, endorsed by or sponsored by Anthropic, OpenAI, xAI or Apple. "
              "Claude, Claude Code, Codex, ChatGPT, Grok, iPhone, Mac and iCloud are trademarks of their respective owners."),
    "ko": dict(
        home="/ko/", other="en", switch="English", locale="ko_KR", skip="본문으로 건너뛰기",
        nav=[("/ko/#install", "설치"), ("/ko/#guides", "안내"), ("/ko/support/", "지원"), (REPO, "GitHub")],
        foot=[("/ko/privacy/", "개인정보"), ("/ko/support/", "지원"), (REPO, "소스 코드"), (REPO + "/blob/main/LICENSE", "MIT 라이선스")],
        legal="PaceLeft는 독립 프로젝트이며 Anthropic, OpenAI, xAI, Apple과 제휴하거나 이들의 승인, 후원을 받지 않았습니다. "
              "Claude, Claude Code, Codex, ChatGPT, Grok, iPhone, Mac, iCloud는 각 소유자의 상표입니다."),
}


def inline(text):
    text = html.escape(text, quote=False)
    text = re.sub(r"`([^`]+)`", r"<code>\1</code>", text)
    text = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", text)
    return re.sub(r"\[([^\]]+)\]\((https?://[^)]+)\)", r'<a href="\2">\1</a>', text)


def markdown(path):
    """Only what the privacy texts use: headings, paragraphs and flat lists."""
    blocks = re.split(r"\n\s*\n", path.read_text().strip())
    out = []
    for block in blocks:
        if re.fullmatch(r"\[(한국어|English)\]\(.*\)", block):
            continue
        if m := re.match(r"(#+) (.*)", block):
            out.append(f"<h{len(m[1])}>{inline(m[2])}</h{len(m[1])}>")
        elif block.startswith("- "):
            out.append("<ul>" + "".join(f"<li>{inline(x[2:])}</li>" for x in block.splitlines()) + "</ul>")
        elif re.match(r"[\w.]+@[\w.]+$", block):
            out.append(f'<p><a href="mailto:{block}">{block}</a></p>')
        else:
            out.append(f"<p>{inline(block)}</p>")
    return '<article class="doc">' + "\n".join(out) + "</article>"


def url(lang, page):
    return ("/ko/" if lang == "ko" else "/") + (page + "/" if page else "")


def links(items):
    return "".join(f'<a href="{h}">{t}</a>' for h, t in items)


def render(lang, page, title, description, body, index=True):
    t = TEXT[lang]
    here, there = url(lang, page), url(t["other"], page)
    e = lambda s: html.escape(s, quote=True)
    head = f'<meta name="robots" content="noindex">' if not index else f"""<link rel="canonical" href="{SITE}{here}">
<link rel="alternate" hreflang="en" href="{SITE}{url("en", page)}">
<link rel="alternate" hreflang="ko" href="{SITE}{url("ko", page)}">
<link rel="alternate" hreflang="x-default" href="{SITE}{url("en", page)}">
<meta property="og:type" content="website">
<meta property="og:site_name" content="PaceLeft">
<meta property="og:title" content="{e(title)}">
<meta property="og:description" content="{e(description)}">
<meta property="og:url" content="{SITE}{here}">
<meta property="og:locale" content="{t["locale"]}">
<meta property="og:image" content="{SITE}/assets/og-{lang}.png">
<meta property="og:image:width" content="1200">
<meta property="og:image:height" content="630">
<meta name="twitter:card" content="summary_large_image">"""
    if page == "":
        data = {"@context": "https://schema.org", "@type": "SoftwareApplication", "name": "PaceLeft", "description": description,
                "url": SITE + here, "applicationCategory": "DeveloperApplication", "operatingSystem": "macOS 14, iOS 17", "inLanguage": lang,
                "license": REPO + "/blob/main/LICENSE", "sameAs": REPO, "offers": {"@type": "Offer", "price": "0", "priceCurrency": "USD"}}
        head += f'\n<script type="application/ld+json">{json.dumps(data, ensure_ascii=False)}</script>'
    script = '\n<script src="/assets/pace.js" defer></script>' if 'id="pace"' in body else ""
    return f"""<!doctype html>
<html lang="{lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>{e(title)}</title>
<meta name="description" content="{e(description)}">
{head}
<meta name="theme-color" content="#f2f4f7" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#141820" media="(prefers-color-scheme: dark)">
<link rel="icon" type="image/png" href="/assets/favicon-64.png">
<link rel="apple-touch-icon" href="/assets/apple-touch-icon.png">
<link rel="stylesheet" href="/assets/style.css">{script}
</head>
<body>
<a class="skip" href="#main">{t["skip"]}</a>
<header class="top"><div class="wrap">
<a class="brand" href="{t["home"]}"><img src="/assets/icon-192.png" alt="" width="30" height="30">PaceLeft</a>
<nav>{links(t["nav"])}<a class="lang" href="{there}" hreflang="{t["other"]}" lang="{t["other"]}">{t["switch"]}</a></nav>
</div></header>
<main id="main">
{body.strip()}
</main>
<footer class="foot"><div class="wrap">
<nav>{links(t["foot"])}<a href="mailto:tynamics.team@gmail.com">tynamics.team@gmail.com</a></nav>
<p>{t["legal"]}</p>
</div></footer>
</body>
</html>
"""


def load(path):
    title, description, body = path.read_text().split("\n", 2)
    return title.removeprefix("title: "), description.removeprefix("description: "), body


def main():
    pages = {lang: {} for lang in TEXT}
    for lang in TEXT:
        base = WEB / "content" / lang
        for path in base.rglob("*.html"):
            name = path.relative_to(base).with_suffix("").as_posix()
            pages[lang]["" if name == "index" else name] = load(path)
    pages["en"]["privacy"] = ("Privacy: PaceLeft", "What PaceLeft stores on your Mac and iPhone, what goes to your own iCloud, and what it never reads.",
                              markdown(ROOT / "PRIVACY.md"))
    pages["ko"]["privacy"] = ("개인정보: PaceLeft", "PaceLeft가 Mac과 iPhone에 저장하는 것, 내 iCloud로 가는 것, 읽지 않는 것을 설명합니다.",
                              markdown(ROOT / "docs/ko/privacy.md"))
    if missing := set(pages["en"]) ^ set(pages["ko"]):
        sys.exit(f"Only in one language: {sorted(missing)}")

    for old in OUT.rglob("*.html"):
        old.unlink()
    written = {}
    for lang, group in pages.items():
        for page, (title, description, body) in group.items():
            written[url(lang, page)] = render(lang, page, title, description, body)
    for address, text in written.items():
        target = OUT / address.lstrip("/") / "index.html"
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)
    for lang, title, body in (("en", "Page not found", "This page doesn't exist."), ("ko", "페이지를 찾을 수 없습니다", "주소가 바뀌었거나 없는 페이지입니다.")):
        target = OUT / url(lang, "").lstrip("/") / "404.html"
        target.write_text(render(lang, "", f"{title}: PaceLeft", body,
                                 f'<article class="doc"><h1>{title}</h1><p>{body}</p><p><a href="{TEXT[lang]["home"]}">PaceLeft</a></p></article>', index=False))

    entries = "".join(
        f"<url><loc>{SITE}{url(lang, page)}</loc>"
        + "".join(f'<xhtml:link rel="alternate" hreflang="{l}" href="{SITE}{url(l, page)}"/>' for l in TEXT)
        + "</url>\n" for page in sorted(pages["en"]) for lang in TEXT)
    (OUT / "sitemap.xml").write_text('<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" '
                                     f'xmlns:xhtml="http://www.w3.org/1999/xhtml">\n{entries}</urlset>\n')
    (OUT / "robots.txt").write_text(f"User-agent: *\nAllow: /\n\nSitemap: {SITE}/sitemap.xml\n")

    errors = []
    for address, text in written.items():
        for ref in re.findall(r'(?:href|src|srcset)="(/[^"]*)"', text):
            path, _, anchor = ref.partition("#")
            if path in written:
                if anchor and f'id="{anchor}"' not in written[path]:
                    errors.append(f"{address}: no #{anchor} in {path}")
            elif not (OUT / path.lstrip("/")).is_file():
                errors.append(f"{address}: {ref} not found")
    if errors:
        sys.exit("\n".join(errors))
    print(f"{len(written)} pages")


main()
