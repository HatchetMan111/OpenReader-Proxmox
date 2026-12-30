#!/usr/bin/env python3
"""UI-, PWA- und Offline-Check für OpenReader (Playwright/Chromium).

Prüft eine laufende Instanz:
  - Login über die echte Web-UI (/signin, E-Mail + Passwort)
  - Mobile 320/360/375/390/414/430 px + Tablet 768 + Desktop 1024/1280/1440/1920:
    kein horizontales Scrollen, keine Überläufer, Inputs (16px-Regel), Touch-Ziele
  - Bibliothek (/app) und Einstellungen (/app/settings)
  - PWA-Bausteine des Upstream: Manifest (/manifest.json), Icons 192/512/maskable,
    apple-touch-icon, viewport-fit=cover, Service Worker (Upstream: keiner)
  - Offline-Test (online-only App: Reproduktion des Browser-Fehlers, kein Cache)

Usage:
  BASE_URL=http://10.120.1.xxx:3003 ADMIN_EMAIL=admin@openreader.local ADMIN_PASSWORD=... \
    python3 harness/ui_check.py
  ... SHOTS_DIR=/tmp/or-shots python3 harness/ui_check.py
"""
from __future__ import annotations

import json
import os
import sys
import tempfile
import urllib.error
import urllib.request

from playwright.sync_api import sync_playwright

BASE = os.environ.get("BASE_URL", "http://127.0.0.1:3003").rstrip("/")
EMAIL = os.environ.get("ADMIN_EMAIL", "admin@openreader.local")
PASS = os.environ.get("ADMIN_PASSWORD", "")
SHOTS = os.environ.get("SHOTS_DIR", "")
MOBILE_WIDTHS = [320, 360, 375, 390, 414, 430]
DESKTOP_WIDTHS = [768, 1024, 1280, 1440, 1920]
HEIGHT = 900
CHROME_ARGS = ["--use-gl=swiftshader", "--enable-webgl", "--ignore-gpu-blocklist"]
if os.environ.get("CHROME_HOST_RESOLVER_RULES"):
    CHROME_ARGS.append("--host-resolver-rules=" + os.environ["CHROME_HOST_RESOLVER_RULES"])

PASSED = 0
ISSUES: list[str] = []
UPSTREAM: list[str] = []
VERBOSE = bool(os.environ.get("UI_VERBOSE"))


def ok(msg: str) -> None:
    global PASSED
    PASSED += 1
    if VERBOSE:
        print(f"  ✔ {msg}")


def issue(msg: str) -> None:
    ISSUES.append(msg)
    print(f"  ✘ {msg}")


def upstream(msg: str) -> None:
    if msg not in UPSTREAM:
        UPSTREAM.append(msg)
    if VERBOSE:
        print(f"  ℹ Upstream: {msg}")


def http_status(url: str) -> tuple[int, str]:
    try:
        req = urllib.request.Request(url)
        with urllib.request.urlopen(req, timeout=15) as resp:
            return resp.status, resp.headers.get("Content-Type", "")
    except urllib.error.HTTPError as e:
        return e.code, ""
    except Exception:
        return 0, ""


AUDIT_JS = r"""
() => {
  const de = document.documentElement, body = document.body;
  const winW = window.innerWidth;
  const overflow = Math.max(de.scrollWidth, body.scrollWidth) - winW;
  const sx0 = window.scrollX;
  window.scrollTo(200, 0);
  const scrolledX = window.scrollX;
  window.scrollTo(sx0, window.scrollY);
  const visible = el => {
    const r = el.getBoundingClientRect();
    if (r.width <= 0 || r.height <= 0) return false;
    const s = getComputedStyle(el);
    return s.display !== 'none' && s.visibility !== 'hidden' && s.opacity !== '0';
  };
  const clippedByAncestor = el => {
    for (let p = el.parentElement; p && p !== body && p !== de; p = p.parentElement) {
      const s = getComputedStyle(p);
      if (['auto', 'scroll', 'hidden', 'clip'].includes(s.overflowX)) return true;
      if (s.clipPath && s.clipPath !== 'none') return true;
    }
    return false;
  };
  const overflowers = [];
  for (const el of document.querySelectorAll('body *')) {
    if (!visible(el)) continue;
    const r = el.getBoundingClientRect();
    if ((r.right > winW + 1 || r.left < -1) && !clippedByAncestor(el)) {
      overflowers.push(el.tagName.toLowerCase() + '.' + String(el.className || '').slice(0, 40) + ' right=' + Math.round(r.right));
    }
  }
  const inputs = [...document.querySelectorAll('input, select, textarea')].filter(visible).map(el => ({
    name: el.name || el.id || el.type || '',
    fs: parseFloat(getComputedStyle(el).fontSize) || 0,
  }));
  const targets = [...document.querySelectorAll('button, a[href], input, select, textarea')]
    .filter(visible)
    .map(el => ({ tag: el.tagName.toLowerCase(), name: el.name || el.id || (el.innerText || '').trim().slice(0, 20), h: Math.round(el.getBoundingClientRect().height) }));
  const smallTargets = targets.filter(t => t.h < 40);
  return {
    overflow, scrolledX,
    overflowX: getComputedStyle(de).overflowX,
    overflowers: overflowers.slice(0, 10),
    inputs, smallTargets: smallTargets.slice(0, 12), smallCount: smallTargets.length,
    bodyText: body.innerText.slice(0, 300),
  };
}
"""


def make_ctx(browser, width: int, mobile: bool, storage_state: str | None):
    kwargs = dict(viewport={"width": width, "height": HEIGHT}, locale="en-US")
    if mobile:
        kwargs.update(is_mobile=True, has_touch=True, device_scale_factor=3)
    if storage_state:
        kwargs["storage_state"] = storage_state
    return browser.new_context(**kwargs)


def accept_consent(page) -> None:
    """Privacy-Consent-Dialog (erster Login) akzeptieren, falls vorhanden."""
    dlg = page.query_selector("dialog[open]")
    if dlg and "Privacy" in (dlg.inner_text() or ""):
        cb = dlg.query_selector('[data-testid="privacy-agree-checkbox"], #privacy-agree')
        if cb:
            cb.click()
            page.wait_for_timeout(300)
        cont = dlg.query_selector('[data-testid="privacy-continue-button"], button:has-text("Continue")')
        if cont:
            cont.click()
            page.wait_for_timeout(800)


def decline_analytics(page) -> None:
    """Cookie-Banner: nur essenzielle Cookies (keine Analytics), falls sichtbar."""
    btn = page.query_selector('button:has-text("Decline Non-Essential")')
    if btn:
        btn.click()
        page.wait_for_timeout(400)


def shot(page, name: str) -> None:
    if not SHOTS:
        return
    os.makedirs(SHOTS, exist_ok=True)
    page.screenshot(path=os.path.join(SHOTS, name), full_page=False)


def login_via_ui(browser, state_path: str) -> None:
    ctx = browser.new_context(viewport={"width": 1280, "height": HEIGHT}, locale="en-US")
    page = ctx.new_page()
    page.goto(BASE + "/signin", wait_until="domcontentloaded", timeout=30000)
    page.wait_for_selector('input[type="email"]', timeout=20000)
    page.fill('input[type="email"]', EMAIL)
    page.fill('input[type="password"]', PASS)
    page.click('button[type="submit"]')
    try:
        page.wait_for_url("**/app**", timeout=25000)
    except Exception:
        body = page.inner_text("body")[:200].replace("\n", " | ")
        raise SystemExit(f"Login über UI fehlgeschlagen (URL={page.url}): {body!r}")
    page.wait_for_timeout(2500)
    accept_consent(page)
    ctx.storage_state(path=state_path)
    ctx.close()
    pass  # Login zählt als bestanden; das eigentliche Ergebnis prüft der Aufrufer


def check_layout(page, label: str, mobile: bool) -> None:
    a = page.evaluate(AUDIT_JS)
    if a["overflow"] > 1:
        issue(f"{label}: horizontaler Overflow {a['overflow']}px – {a['overflowers'][:3]}")
    else:
        ok(f"{label}: kein horizontaler Overflow")
    if a["scrolledX"] != 0:
        issue(f"{label}: Seite lässt sich horizontal schieben (scrollX={a['scrolledX']})")
    else:
        ok(f"{label}: scrollX bleibt 0")
    if a["overflowers"]:
        issue(f"{label}: Überläufer – {a['overflowers'][:3]}")
    else:
        ok(f"{label}: keine Überläufer")
    if mobile:
        bad_fs = [i for i in a["inputs"] if i["fs"] < 16]
        for i in bad_fs:
            upstream(f"{label}: Input '{i['name']}' hat {i['fs']:.0f}px (<16px, iOS-Auto-Zoom)")
        if a["inputs"] and not bad_fs:
            ok(f"{label}: alle Inputs ≥16px")
        for t in a["smallTargets"][:6]:
            upstream(f"{label}: Touch-Ziel '{t['name'] or t['tag']}' {t['h']}px hoch (<40px)")
        if a["smallCount"] == 0:
            ok(f"{label}: alle Touch-Ziele ≥40px")
    print(f"    {label}: Text={a['bodyText'][:90]!r}")


def check_pwa(page) -> None:
    href = page.evaluate("() => { const l = document.querySelector('link[rel=\"manifest\"]'); return l ? l.getAttribute('href') : null; }")
    if not href:
        issue("PWA: kein <link rel=manifest>")
        return
    ok(f"PWA: Manifest-Link vorhanden ({href})")
    man_url = href if href.startswith("http") else BASE + ("" if href.startswith("/") else "/") + href
    st, ct = http_status(man_url)
    if st != 200:
        issue(f"PWA: Manifest {man_url} → HTTP {st}")
        return
    ok(f"PWA: Manifest HTTP 200 ({ct})")
    with urllib.request.urlopen(man_url, timeout=15) as r:
        man = json.loads(r.read().decode())
    for key in ("name", "short_name", "start_url", "display", "theme_color", "background_color"):
        if not man.get(key):
            upstream(f"PWA: Manifest-Feld '{key}' fehlt (Upstream-Manifest)")
        else:
            ok(f"PWA: Manifest {key}={man.get(key)!r}")
    if man.get("display") != "standalone":
        issue(f"PWA: display={man.get('display')!r} (erwartet 'standalone')")
    else:
        ok("PWA: display=standalone")
    icons = man.get("icons") or []
    sizes = " ".join(str(i.get("sizes", "")) + ":" + str(i.get("purpose", "any")) for i in icons)
    for need in ("192x192", "512x512"):
        if need not in sizes:
            issue(f"PWA: Icon {need} fehlt im Manifest ({sizes})")
        else:
            ok(f"PWA: Icon {need} im Manifest")
    if "maskable" not in sizes:
        upstream(f"PWA: kein maskable Icon im Manifest ({sizes})")
    else:
        ok("PWA: maskable Icon im Manifest")
    for ic in icons[:6]:
        src = ic.get("src", "")
        url = src if src.startswith("http") else BASE + src
        st, _ = http_status(url)
        if st != 200:
            issue(f"PWA: Icon {src} → HTTP {st}")
        else:
            ok(f"PWA: Icon {src} → 200")
        try:
            dim = page.evaluate("""(u) => new Promise(res => { const im = new Image(); im.onload = () => res(im.naturalWidth + 'x' + im.naturalHeight); im.onerror = () => res('error'); im.src = u; })""", url)
            if dim != ic.get("sizes", ""):
                upstream(f"PWA: Icon {src} naturalSize {dim} ≠ Manifest {ic.get('sizes')}")
            else:
                ok(f"PWA: Icon {src} Größe {dim}")
        except Exception:
            pass
    # apple-touch-icon + viewport + theme-color
    meta = page.evaluate("""() => ({
      ati: (document.querySelector('link[rel="apple-touch-icon"]') || {}).href || null,
      viewport: (document.querySelector('meta[name="viewport"]') || {}).content || '',
      theme: (document.querySelector('meta[name="theme-color"]') || {}).content || '',
      appleCapable: (document.querySelector('meta[name="apple-mobile-web-app-capable"]') || {}).content || '',
      title: document.title,
    })""")
    if not meta["ati"]:
        upstream("PWA: kein apple-touch-icon")
    else:
        st, _ = http_status(meta["ati"])
        if st != 200:
            issue(f"PWA: apple-touch-icon → HTTP {st}")
        else:
            ok(f"PWA: apple-touch-icon 200 ({meta['ati']})")
        dim = page.evaluate("""() => { const l = document.querySelector('link[rel="apple-touch-icon"]');
          return new Promise(res => { const im = new Image(); im.onload = () => res(im.naturalWidth + 'x' + im.naturalHeight); im.onerror = () => res('error'); im.src = l.href; }); }""")
        if dim != "180x180":
            upstream(f"PWA: apple-touch-icon Größe {dim} (Upstream)")
        else:
            ok("PWA: apple-touch-icon 180x180")
    if "viewport-fit=cover" not in meta["viewport"]:
        upstream(f"PWA: viewport ohne viewport-fit=cover ({meta['viewport']})")
    else:
        ok("PWA: viewport-fit=cover")
    if not meta["theme"]:
        upstream("PWA: theme-color Meta fehlt (Upstream)")
    else:
        ok(f"PWA: theme-color {meta['theme']}")
    st, ct = http_status(BASE + "/sw.js")
    if st != 200:
        upstream(f"PWA: /sw.js → HTTP {st} – Upstream hat keinen Service Worker (online-only, kein Offline-Cache)")
    else:
        ok(f"PWA: /sw.js → 200 ({ct})")


def check_offline(browser, state_path: str) -> None:
    print("\n── Offline-Verhalten (online-only App ohne Service Worker)")
    ctx = make_ctx(browser, 1280, False, state_path)
    page = ctx.new_page()
    page.goto(BASE + "/app", wait_until="domcontentloaded", timeout=30000)
    page.wait_for_timeout(2500)
    sw = page.evaluate("() => ('serviceWorker' in navigator) ? (navigator.serviceWorker.controller ? 'active' : 'none') : 'unsupported'")
    if sw == 'active':
        upstream("Offline: Service Worker aktiv (unerwartet für Upstream)")
    ctx.set_offline(True)
    failed = False
    try:
        page.reload(wait_until="domcontentloaded", timeout=10000)
    except Exception:
        failed = True
    if failed:
        upstream("Offline: Reload schlägt erwartungsgemäß fehl (kein Service Worker/Offline-Cache im Upstream – online-only)")
    else:
        body = page.inner_text("body")[:160].replace("\n", " | ")
        upstream(f"Offline: Seite lädt ohne Netz (Browser-Cache): {body!r}")
    ctx.set_offline(False)
    ctx.close()


def main() -> int:
    if not PASS:
        raise SystemExit("ADMIN_PASSWORD fehlt (Initial-Passwort des Bootstrap-Admins)")
    print(f"UI-Check gegen {BASE} (Login: {EMAIL})")
    console_errors: list[str] = []
    with tempfile.TemporaryDirectory() as tmp:
        state_path = os.path.join(tmp, "state.json")
        with sync_playwright() as pw:
            browser = pw.chromium.launch(args=CHROME_ARGS)
            login_via_ui(browser, state_path)
            print("Login über /signin OK")

            print("\n── Desktop/Tablet (eingeloggt, /app)")
            for w in DESKTOP_WIDTHS:
                ctx = make_ctx(browser, w, False, state_path)
                page = ctx.new_page()
                page.on("console", lambda m: console_errors.append(m.text[:140]) if m.type == "error" else None)
                page.on("pageerror", lambda e: console_errors.append("pageerror: " + str(e)[:140]))
                page.on("response", lambda r: console_errors.append(f"HTTP {r.status} {r.url[:100]}") if r.status >= 400 else None)
                page.goto(BASE + "/app", wait_until="domcontentloaded", timeout=30000)
                page.wait_for_timeout(3000)
                accept_consent(page)
                decline_analytics(page)
                check_layout(page, f"Desktop {w}px /app", False)
                if w == 1440:
                    shot(page, "app-1440.png")
                    check_pwa(page)
                if w == 768:
                    shot(page, "app-768.png")
                ctx.close()

            print("\n── Mobile (eingeloggt, /app)")
            for w in MOBILE_WIDTHS:
                ctx = make_ctx(browser, w, True, state_path)
                page = ctx.new_page()
                page.goto(BASE + "/app", wait_until="domcontentloaded", timeout=30000)
                page.wait_for_timeout(2500)
                accept_consent(page)
                decline_analytics(page)
                check_layout(page, f"Mobile {w}px /app", True)
                if w == 390:
                    shot(page, "app-390.png")
                ctx.close()

            print("\n── Einstellungen (/app/settings)")
            for w, mob in ((1440, False), (390, True)):
                ctx = make_ctx(browser, w, mob, state_path)
                page = ctx.new_page()
                page.goto(BASE + "/app/settings", wait_until="domcontentloaded", timeout=30000)
                page.wait_for_timeout(2500)
                check_layout(page, f"Settings {w}px", mob)
                if w == 1440:
                    shot(page, "settings-1440.png")
                ctx.close()

            print("\n── Login-Seite (ausgeloggt, /signin)")
            for w, mob in ((1440, False), (390, True), (320, True)):
                ctx = make_ctx(browser, w, mob, None)
                page = ctx.new_page()
                page.goto(BASE + "/signin", wait_until="domcontentloaded", timeout=30000)
                page.wait_for_timeout(1800)
                check_layout(page, f"Login {w}px", mob)
                if w == 1440:
                    shot(page, "login-1440.png")
                if w == 390:
                    shot(page, "login-390.png")
                ctx.close()

            check_offline(browser, state_path)
            browser.close()

    # Erwartete Upstream-Meldungen (Vercel-Analytics o. ä.) nicht als Installer-Fehler werten.
    real_errors = []
    for e in console_errors:
        low = e.lower()
        if "_vercel" in low or "manifest" in low and "/sw.js" in low:
            upstream(f"Browser-Konsole: {e}")
        elif "404" in e and ("/apple-icon" in low or "favicon" in low):
            upstream(f"Browser-Konsole: {e}")
        else:
            real_errors.append(e)
    if real_errors:
        uniq = sorted(set(real_errors))[:6]
        issue(f"Browser-Konsole/Netzwerk: {len(real_errors)} Fehler – {uniq}")
    else:
        ok("Browser-Konsole/Netzwerk: keine unerwarteten Fehler/404")

    print("\n════════════════════════════════════════════════════════════")
    print(f"UI-CHECK: {PASSED} grün, {len(ISSUES)} Probleme, {len(UPSTREAM)} Upstream-Hinweise")
    if UPSTREAM:
        print("Upstream-Hinweise (nicht durch Installer änderbar):")
        for u in UPSTREAM:
            print(f"  ℹ {u}")
    if ISSUES:
        print("Probleme:")
        for i in ISSUES:
            print(f"  ✘ {i}")
        return 1
    print("ERGEBNIS: UI-CHECK GRÜN")
    return 0


if __name__ == "__main__":
    sys.exit(main())
