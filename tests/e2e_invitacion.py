"""Prueba de punta a punta de la invitación real (etapa 1).

Sirve el sitio construido (dist/), abre /i/<token> en un celular virtual y responde
las llamadas a Supabase ejecutando las MISMAS funciones SQL contra un Postgres local
(con el rol anon, igual que en producción). Así se prueban juntos la página y la base.

Uso: npm run build && python3 tests/e2e_invitacion.py
"""
import json, re, subprocess, sys, time, os
from playwright.sync_api import sync_playwright

RAIZ = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
H, PT, U = os.environ.get("PGHOST", "/tmp"), os.environ.get("PGPORT", "54322"), os.environ.get("PGUSER", "postgres")
PSQL = ["psql", "-h", H, "-p", PT, "-U", U, "-d", "fiestario_e2e", "-qtA", "-v", "ON_ERROR_STOP=1"]
SB = "https://tgvqcjwyxavtjyvfqdow.supabase.co"
fallas = []

def sql(q):
    r = subprocess.run(PSQL + ["-c", q], capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError(r.stderr.strip())
    return r.stdout.strip()

def lit(v):
    if v is None: return "null"
    if isinstance(v, bool): return "true" if v else "false"
    if isinstance(v, (int, float)): return str(v)
    if isinstance(v, (list, dict)): return "'" + json.dumps(v, ensure_ascii=False).replace("'", "''") + "'::jsonb"
    return "'" + str(v).replace("'", "''") + "'"

def falso_supabase(route):
    url = route.request.url
    m = re.match(re.escape(SB) + r"/rest/v1/rpc/([a-z_]+)$", url)
    if not m:
        return route.fulfill(status=404, body="")
    fn = m.group(1)
    if not re.fullmatch(r"[a-z_]+", fn) or fn.startswith("_"):
        return route.fulfill(status=404, body="")
    args = json.loads(route.request.post_data or "{}")
    params = ", ".join(f"{k} => {lit(v)}" for k, v in args.items() if re.fullmatch(r"p_[a-z_]+", k))
    try:
        out = sql(f"set role anon; select coalesce(to_jsonb(public.{fn}({params}))::text, 'null')")
        route.fulfill(status=200, content_type="application/json", body=out.splitlines()[-1])
    except RuntimeError as e:
        msg = re.search(r"ERROR:\s+(?:P0001: )?(.+)", str(e))
        route.fulfill(status=400, content_type="application/json",
                      body=json.dumps({"message": msg.group(1).strip() if msg else str(e)}))

def check(cond, texto):
    print(("OK   " if cond else "FALLA") + " " + texto)
    if not cond: fallas.append(texto)

# Base limpia con migraciones y datos de ensayo
subprocess.run(["psql", "-h", H, "-p", PT, "-U", U, "-q", "-c", "drop database if exists fiestario_e2e",
                "-c", "create database fiestario_e2e"], capture_output=True)
for f in ["tests/supabase_stub.sql"] + sorted("supabase/migrations/" + x for x in os.listdir(os.path.join(RAIZ, "supabase/migrations"))):
    r = subprocess.run(PSQL[:-2] + ["-v", "ON_ERROR_STOP=1", "-f", os.path.join(RAIZ, f)], capture_output=True, text=True)
    if r.returncode: sys.exit(f"Error aplicando {f}: {r.stderr}")
sql("""
insert into public.paquetes(id,nombre,precio,max_invitados) values ('10000000-0000-0000-0000-000000000001','Gestión',129000,150);
insert into public.clientes(id,nombre) values ('20000000-0000-0000-0000-000000000001','Mamá Prueba');
insert into public.eventos(id,cliente_id,festejado,fecha,hora,codigo,paquete_id,permitir_envio,fecha_limite_rsvp,diseno,contenido)
  values ('30000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001','Valentina <b>XSS</b>',
          current_date+60,'19:00','pruebaaa','10000000-0000-0000-0000-000000000001',true,current_date+30,
          '{"plantilla":"paris"}',
          '{"musica":{"activa":true,"estilo":"youtube","yt":"https://youtu.be/dQw4w9WgXcQ","inicio":12},"video":{"yt":"https://www.youtube.com/watch?v=aqz-KE-bpKQ"}}');
insert into public.eventos(id,cliente_id,festejado,codigo,paquete_id,permitir_envio)
  values ('30000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-000000000001','Sin pagar','pruebabb',
          '10000000-0000-0000-0000-000000000001',false);
insert into public.familias(evento_id,nombre,cupos,token) values
  ('30000000-0000-0000-0000-000000000001','Pérez Gómez',4,'famperezzz'),
  ('30000000-0000-0000-0000-000000000001','Ruiz',2,'famruizzzz'),
  ('30000000-0000-0000-0000-000000000002','Sinpago',2,'famsinpago');
""")

srv = subprocess.Popen(["python3", "-m", "http.server", "8766", "-d", os.path.join(RAIZ, "dist")],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
time.sleep(1)
BASE = "http://localhost:8766"
try:
    with sync_playwright() as p:
        b = p.chromium.launch()
        def pagina():
            ctx = b.new_context(viewport={"width": 390, "height": 844}, is_mobile=True, has_touch=True)
            pg = ctx.new_page(); errs = []
            pg.on("pageerror", lambda e: errs.append(str(e)))
            pg.route(SB + "/**", falso_supabase)
            # el servidor de prueba no hace el respaldo SPA de Cloudflare: /i/<token> sirve index.html
            pg.route(BASE + "/i/**", lambda r: r.fulfill(path=os.path.join(RAIZ, "dist/index.html")))
            pg.route(lambda u: not u.startswith(BASE) and not u.startswith(SB), lambda r: r.abort())
            return pg, errs

        # 1. Invitación válida: se ve el nombre de la familia y no la demo
        pg, errs = pagina()
        pg.goto(BASE + "/i/famperezzz"); pg.wait_for_timeout(1500)
        cuerpo = pg.inner_text("body")
        check("Pérez Gómez" in cuerpo, "el sobre muestra el nombre de la familia")
        check(not pg.is_visible("header.top") and not pg.is_visible(".demobar"), "el invitado no ve menús de la demo")
        check(sql("select abierto is not null from public.familias where token='famperezzz'") == "t", "queda registrado que la abrió")
        pg.screenshot(path="/tmp/e2e_sobre.png")
        # abrir el sobre y confirmar: 2 adultos + 1 niño, un solo nombre
        pg.locator("#env, .env, [data-open], .seal, #seal").first.click()
        pg.wait_for_timeout(800)
        pg.locator("#rsvp").scroll_into_view_if_needed()
        check(pg.locator("#card2 b:text('XSS')").count() == 0 and "<b>XSS</b>" in pg.inner_text("#card2"), "el nombre con HTML se muestra como texto (sin XSS)")
        pg.click("#rsvp [data-go='yes']"); pg.wait_for_timeout(200)
        # ajustar a 2 adultos y 1 niño con los botones +/-
        for _ in range(6):
            if pg.locator("#rsvp [data-d='ad:-1']").count() and pg.locator("#rsvp [data-d='ad:-1']").is_enabled(): pg.click("#rsvp [data-d='ad:-1']")
        pg.click("#rsvp [data-d='ad:1']")
        if pg.locator("#rsvp [data-d='ni:1']").count(): pg.click("#rsvp [data-d='ni:1']")
        pg.click("#rsvp [data-next]"); pg.wait_for_timeout(200)
        pg.fill("#nm0", "Carlos Pérez")
        pg.click("#rsvp [data-next]"); pg.wait_for_timeout(200)
        pg.fill("#rsMsg", "¡Felices XV!")
        pg.click("#rsvp [data-send]"); pg.wait_for_timeout(1200)
        fila = sql("select estado||'|'||confirmados||'|'||adultos||'|'||ninos||'|'||asistentes::text||'|'||coalesce(mensaje,'') from public.familias where token='famperezzz'")
        check(fila.startswith("si|3|2|1|") and '"Carlos Pérez"' in fila and "Felices" in fila, f"la confirmación quedó en la base ({fila})")
        txt = pg.inner_text("#rsvp")
        check("Invitado 2" not in txt and "Invitado 3" not in txt, "el pase no muestra 'Invitado 2/3' cuando no escriben nombres")
        pg.screenshot(path="/tmp/e2e_confirmado.png", full_page=False)
        fr = pg.locator("#ytSong")
        check(fr.count() == 1 and "dQw4w9WgXcQ" in (fr.get_attribute("src") or "") and "autoplay=1" in (fr.get_attribute("src") or "") and "start=12" in (fr.get_attribute("src") or ""),
              "la canción de YouTube se carga al abrir el sobre, desde el segundo 12")
        check(pg.locator("iframe[src*='aqz-KE-bpKQ']").count() == 1, "el video de YouTube aparece dentro de la invitación (paquete Gestión)")
        check(pg.locator("#rsvp [data-story]").count() == 1, "aparece 'Compartir en mi estado que voy'")
        with pg.expect_download(timeout=15000) as dl:
            pg.click("#rsvp [data-story]")
        ruta = "/tmp/e2e_historia.png"; dl.value.save_as(ruta)
        check(os.path.getsize(ruta) > 50000, "la imagen 'Yo voy a los XV de…' se genera y descarga")
        check(not errs, f"sin errores de JavaScript {errs}")

        # 2. Recargar muestra la respuesta guardada
        pg2, errs2 = pagina()
        pg2.goto(BASE + "/i/famperezzz"); pg2.wait_for_timeout(1500)
        pg2.locator("#env").click(); pg2.wait_for_timeout(900)
        check(fams_ok := ("Carlos Pérez" in pg2.inner_text("body")), "al volver a abrir, ve su confirmación guardada")

        # 3. "No podremos ir" se guarda con el primer toque
        pg3, errs3 = pagina()
        pg3.goto(BASE + "/i/famruizzzz"); pg3.wait_for_timeout(1500)
        pg3.locator("#env, .env, [data-open], .seal, #seal").first.click(); pg3.wait_for_timeout(800)
        pg3.locator("#rsvp").scroll_into_view_if_needed()
        pg3.click("#rsvp [data-go='no']"); pg3.wait_for_timeout(1000)
        check(sql("select estado from public.familias where token='famruizzzz'") == "no", "el 'no' queda guardado sin tocar Enviar")
        check(not errs3, f"sin errores de JavaScript {errs3}")

        # 4. Enlaces inválidos o sin pago
        for tok, que in [("famsinpago", "evento sin pago"), ("noexiste22", "token que no existe")]:
            pg4, errs4 = pagina()
            pg4.goto(BASE + "/i/" + tok); pg4.wait_for_timeout(1200)
            check("no está disponible" in pg4.inner_text("body"), f"{que}: muestra 'no está disponible'")
            check("Sinpago" not in pg4.inner_text("body"), f"{que}: no muestra datos")
        pg4.screenshot(path="/tmp/e2e_no_disponible.png")

        # 5. La página de siempre (sin /i/) sigue funcionando
        pg5, errs5 = pagina()
        pg5.goto(BASE + "/#catalogo"); pg5.wait_for_timeout(1200)
        check(pg5.is_visible("header.top") and not errs5, "el catálogo sigue funcionando")
        b.close()
finally:
    srv.kill()

print("\n" + ("TODAS LAS PRUEBAS DE LA INVITACIÓN PASARON" if not fallas else f"{len(fallas)} FALLAS"))
sys.exit(1 if fallas else 0)
