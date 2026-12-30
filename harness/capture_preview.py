#!/usr/bin/env python3
"""Erzeugt die README-Vorschaubilder (Desktop 1440×900, Mobil 390×844) von
einer laufenden OpenReader-Instanz (eingeloggt über /signin, Bibliothek /app).

Usage:
  BASE_URL=http://10.120.1.xxx:3003 ADMIN_EMAIL=admin@openreader.local \
    ADMIN_PASSWORD=… OUT_DIR=docs python3 harness/capture_preview.py
"""
from __future__ import annotations

import os
import sys

from PIL import Image
from playwright.sync_api import sync_playwright

BASE = os.environ.get("BASE_URL", "http://127.0.0.1:3003").rstrip("/")
EMAIL = os.environ.get("ADMIN_EMAIL", "admin@openreader.local")
PASS = os.environ.get("ADMIN_PASSWORD", "")
OUT_DIR = os.environ.get("OUT_DIR", "docs")
TARGET_PATH = os.environ.get("TARGET_PATH", "/app")
PLAY = os.environ.get("PLAY", "0") == "1"


def optimize(path: str) -> None:
    im = Image.open(path).convert("RGB")
    im.save(path, "PNG", optimize=True)
    if os.path.getsize(path) > 500 * 1024:
        im.quantize(colors=256, method=Image.Quantize.MEDIANCUT).save(path, "PNG", optimize=True)
    print(f"{path}: {os.path.getsize(path) // 1024} KB")


def main() -> int:
    if not PASS:
        raise SystemExit("ADMIN_PASSWORD fehlt")
    os.makedirs(OUT_DIR, exist_ok=True)
    desktop = os.path.join(OUT_DIR, "preview.png")
    mobile = os.path.join(OUT_DIR, "preview-mobile.png")
    with sync_playwright() as pw:
        args = ["--use-gl=swiftshader", "--enable-webgl", "--ignore-gpu-blocklist"]
        if os.environ.get("CHROME_HOST_RESOLVER_RULES"):
            args.append("--host-resolver-rules=" + os.environ["CHROME_HOST_RESOLVER_RULES"])
        browser = pw.chromium.launch(args=args)
        ctx = browser.new_context(viewport={"width": 1440, "height": 900}, locale="en-US")
        page = ctx.new_page()
        page.goto(BASE + "/signin", wait_until="domcontentloaded", timeout=30000)
        page.fill('input[type="email"]', EMAIL)
        page.fill('input[type="password"]', PASS)
        page.click('button[type="submit"]')
        page.wait_for_url("**/app**", timeout=25000)
        page.wait_for_timeout(2500)
        # Privacy-Consent (erster Login) falls vorhanden
        dlg = page.query_selector("dialog[open]")
        if dlg and "Privacy" in (dlg.inner_text() or ""):
            cb = dlg.query_selector('[data-testid="privacy-agree-checkbox"], #privacy-agree')
            if cb:
                cb.click(); page.wait_for_timeout(300)
            cont = dlg.query_selector('[data-testid="privacy-continue-button"], button:has-text("Continue")')
            if cont:
                cont.click(); page.wait_for_timeout(800)
        page.wait_for_timeout(1500)
        page.goto(BASE + TARGET_PATH, wait_until="domcontentloaded", timeout=30000)
        page.wait_for_timeout(3500)
        decl = page.query_selector('button:has-text("Decline Non-Essential")')
        if decl:
            decl.click(); page.wait_for_timeout(500)
        if PLAY:
            btn = page.query_selector('button[aria-label="Play"]')
            if btn:
                btn.click()
                for _ in range(18):
                    page.wait_for_timeout(2500)
                    txt = page.inner_text("body")[-160:]
                    if "Preparing audio" not in txt and "Loading" not in txt and "Error" not in txt:
                        break
                page.wait_for_timeout(1000)
        page.evaluate("() => { window.scrollTo(0, 1); window.scrollTo(0, 0); }")
        page.wait_for_timeout(500)
        page.screenshot(path=desktop, full_page=False)
        ctx.storage_state(path="/tmp/openreader-preview-state.json")
        ctx.close()

        ctx = browser.new_context(
            viewport={"width": 390, "height": 844}, locale="en-US",
            is_mobile=True, has_touch=True, device_scale_factor=2,
            storage_state="/tmp/openreader-preview-state.json",
        )
        page = ctx.new_page()
        page.goto(BASE + TARGET_PATH, wait_until="domcontentloaded", timeout=30000)
        page.wait_for_timeout(3500)
        page.evaluate("() => { window.scrollTo(0, 1); window.scrollTo(0, 0); }")
        page.wait_for_timeout(500)
        page.screenshot(path=mobile, full_page=False)
        ctx.close()
        browser.close()
    optimize(desktop)
    optimize(mobile)
    print("Vorschaubilder erstellt:", desktop, mobile)
    return 0


if __name__ == "__main__":
    sys.exit(main())
