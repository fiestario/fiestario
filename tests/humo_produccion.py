"""Prueba de humo contra la página publicada y la base REAL (solo lectura).

Abre la invitación de prueba en un celular virtual y revisa que cargue desde Supabase,
sin errores de JavaScript y sin los menús de la demo. No confirma nada.
Uso: SITIO=https://fiestario.fiestario.workers.dev TOKEN=u2gv8sfy4c python3 tests/humo_produccion.py
"""
import os, sys
from playwright.sync_api import sync_playwright

SITIO = os.environ.get("SITIO", "https://fiestario.fiestario.workers.dev").rstrip("/")
TOKEN = os.environ.get("TOKEN", "u2gv8sfy4c")
fallas = []
def check(c, t):
    print(("OK   " if c else "FALLA") + " " + t)
    if not c: fallas.append(t)

with sync_playwright() as p:
    b = p.chromium.launch()
    ctx = b.new_context(viewport={"width": 390, "height": 844}, is_mobile=True, has_touch=True)
    pg = ctx.new_page(); errs = []
    pg.on("pageerror", lambda e: errs.append(str(e)))
    r = pg.goto(f"{SITIO}/i/{TOKEN}", wait_until="networkidle")
    check(r is not None and r.status == 200, f"la página responde ({r.status if r else 'sin respuesta'})")
    pg.wait_for_timeout(2000)
    check(pg.is_visible("#env") and pg.inner_text("#envName").strip() != "", "el sobre carga con el nombre de la familia desde Supabase")
    check(not pg.is_visible("header.top"), "el invitado no ve los menús de la demo")
    pg.click("#env"); pg.wait_for_timeout(1500)
    check(pg.locator("#rsvp").count() == 1, "la invitación abre y muestra la confirmación")
    pg.goto(f"{SITIO}/i/noexiste22", wait_until="networkidle"); pg.wait_for_timeout(1500)
    check("no está disponible" in pg.inner_text("body"), "un enlace falso muestra 'no está disponible'")
    pg.goto(f"{SITIO}/#catalogo", wait_until="networkidle"); pg.wait_for_timeout(1000)
    check(pg.inner_text("#brandHdr").strip() == "Fiestario", "el catálogo carga con la marca Fiestario")
    check(not errs, f"sin errores de JavaScript {errs}")
    b.close()
print("\n" + ("PRODUCCIÓN OK" if not fallas else f"{len(fallas)} FALLAS"))
sys.exit(1 if fallas else 0)
