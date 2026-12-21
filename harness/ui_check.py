#!/usr/bin/env python3
"""UI-/Mobile-Check für den TYPO3-LXC (Playwright, Chromium).

Prüft Frontend und Backend-Login bei 320–430 px auf horizontales Scrollen,
misst Input-Schriftgrößen (iOS-Auto-Zoom) und führt einen echten Admin-Login
durch. Zugangsdaten kommen aus der Umgebung:
    TYPO3_URL=http://<ip>:8080 TYPO3_ADMIN_PW=... python3 harness/ui_check.py
"""
import json
import os
import sys
from playwright.sync_api import sync_playwright

BASE = os.environ.get("TYPO3_URL", "http://10.120.1.204:8080").rstrip("/")
ADMIN_USER = os.environ.get("TYPO3_ADMIN_USER", "admin")
ADMIN_PW = os.environ.get("TYPO3_ADMIN_PW", "")
WIDTHS = [320, 360, 375, 390, 414, 430]

METRICS_JS = r"""
() => {
  const vw = window.innerWidth;
  const doc = document.documentElement;
  const body = document.body;
  const visibleInputs = [];
  for (const el of document.querySelectorAll('input, select, textarea')) {
    const r = el.getBoundingClientRect();
    const cs = getComputedStyle(el);
    const type = (el.getAttribute('type') || '').toLowerCase();
    if (r.width > 0 && r.height > 0 && cs.visibility !== 'hidden' && cs.display !== 'none' && type !== 'hidden') {
      visibleInputs.push({tag: el.tagName.toLowerCase(), id: el.id || '', type, fontSize: parseFloat(cs.fontSize)});
    }
  }
  const offenders = [];
  for (const el of document.querySelectorAll('body *')) {
    const cs = getComputedStyle(el);
    if (cs.display === 'none' || cs.visibility === 'hidden') continue;
    const r = el.getBoundingClientRect();
    if (r.width > 0 && (r.right > vw + 0.5 || r.left < -0.5)) {
      // Ignoriere Elemente in gewollten horizontalen Scrollern
      let p = el.parentElement, inScroller = false;
      while (p && p !== document.body) {
        const pcs = getComputedStyle(p);
        if (['auto', 'scroll'].includes(pcs.overflowX)) { inScroller = true; break; }
        p = p.parentElement;
      }
      if (!inScroller) offenders.push({tag: el.tagName.toLowerCase(), id: el.id || '', cls: String(el.className || '').slice(0, 60), right: Math.round(r.right), left: Math.round(r.left)});
    }
  }
  window.scrollTo(200, 0);
  return {
    vw,
    docScrollWidth: doc.scrollWidth,
    bodyScrollWidth: body.scrollWidth,
    scrollXAfter: window.scrollX,
    htmlOverflowX: getComputedStyle(doc).overflowX,
    bodyOverscrollX: getComputedStyle(body).overscrollBehaviorX,
    inputs: visibleInputs,
    offenders: offenders.slice(0, 8),
  };
}
"""

def check_page(page, url, label):
    page.goto(url, wait_until="domcontentloaded", timeout=30000)
    page.wait_for_timeout(600)
    m = page.evaluate(METRICS_JS)
    problems = []
    if m["docScrollWidth"] > m["vw"]:
        problems.append(f"documentElement.scrollWidth {m['docScrollWidth']} > {m['vw']}")
    if m["bodyScrollWidth"] > m["vw"]:
        problems.append(f"body.scrollWidth {m['bodyScrollWidth']} > {m['vw']}")
    if m["scrollXAfter"] != 0:
        problems.append(f"scrollX nach scrollTo(200,0) = {m['scrollXAfter']}")
    if m["offenders"]:
        problems.append(f"Überläufer: {m['offenders']}")
    small_inputs = [i for i in m["inputs"] if i["fontSize"] < 16]
    return {"label": label, "url": url, "problems": problems, "metrics": m, "small_inputs": small_inputs}

def main():
    results = []
    failed = False
    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True)
        for w in WIDTHS:
            ctx = browser.new_context(
                viewport={"width": w, "height": 800},
                is_mobile=True,
                has_touch=True,
                device_scale_factor=3,
                user_agent="Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148",
            )
            page = ctx.new_page()
            for url, label in [(f"{BASE}/", f"frontend@{w}"), (f"{BASE}/typo3/", f"backend-login@{w}")]:
                r = check_page(page, url, label)
                results.append(r)
                if r["problems"]:
                    failed = True
                if w in (320, 390):
                    page.screenshot(path=f"/tmp/typo3-{label.replace('@', '-')}.png", full_page=False)
            ctx.close()

        # Echter Login (Desktop-Kontext)
        ctx = browser.new_context(viewport={"width": 1280, "height": 900})
        page = ctx.new_page()
        login_ok = False
        login_info = {}
        try:
            page.goto(f"{BASE}/typo3/", wait_until="networkidle", timeout=30000)
            page.fill("#t3-username", ADMIN_USER)
            page.fill("#t3-password", ADMIN_PW)
            page.click("#t3-login-submit")
            page.wait_for_url("**/typo3/module/**", timeout=20000)
            page.wait_for_timeout(1500)
            url_after = page.url
            title_after = page.title()
            has_login_form = page.locator("#t3-username").count() > 0 and page.locator("#t3-username").is_visible()
            body_text = page.inner_text("body")[:400]
            login_ok = not has_login_form
            login_info = {"url_after": url_after, "title": title_after, "still_login_form": has_login_form, "body_head": body_text}
            page.screenshot(path="/tmp/typo3-backend-dashboard.png", full_page=False)
        except Exception as e:  # noqa: BLE001
            login_info = {"error": str(e)}
            login_ok = False
        ctx.close()
        browser.close()

    if not login_ok:
        failed = True

    # Kompakte Ausgabe
    for r in results:
        m = r["metrics"]
        status = "OK" if not r["problems"] else "FAIL"
        print(f"[{status}] {r['label']}: vw={m['vw']} doc={m['docScrollWidth']} body={m['bodyScrollWidth']} scrollX={m['scrollXAfter']} "
              f"inputs={[(i['tag'], i['type'], i['fontSize']) for i in m['inputs']]} "
              f"overflowX={m['htmlOverflowX']} overscrollX={m['bodyOverscrollX']}")
        if r["small_inputs"]:
            print(f"       Hinweis (Upstream-CSS, iOS-Zoom): Inputs < 16px: {r['small_inputs']}")
        if r["problems"]:
            print(f"       Probleme: {r['problems']}")
    print(json.dumps({"login_ok": login_ok, "login": login_info}, ensure_ascii=False, indent=2))
    return 1 if failed else 0

if __name__ == "__main__":
    sys.exit(main())
