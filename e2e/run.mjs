// Prueba de extremo a extremo: app + servidor + dos Chromium con la extensión.
// Requiere: ./scripts/build-app.sh, playwright instalado y un Python con server/requirements.txt.
//   PYTHON=/ruta/venv/bin/python NODE_PATH=/ruta/node_modules node e2e/run.mjs
import { spawn } from "node:child_process";
import { createRequire } from "node:module";
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";

const { chromium } = createRequire(path.join(process.env.NODE_PATH, "x.js"))("playwright");
const root = path.resolve(import.meta.dirname, "..");
const work = mkdtempSync(path.join(tmpdir(), "favsync-e2e-"));
const SERVER = "http://127.0.0.1:8799";
const processes = [];
const contexts = [];
let failed = false;

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function until(what, check, seconds = 20) {
  const end = Date.now() + seconds * 1000;
  let last;
  while (Date.now() < end) {
    try { if (await check()) return console.log("  ✓", what); } catch (e) { last = e; }
    await sleep(300);
  }
  throw new Error(`no se cumplió: ${what} ${last?.message ?? ""}`);
}

try {
  processes.push(spawn(process.env.PYTHON, ["-m", "uvicorn", "app.main:app", "--port", "8799", "--log-level", "warning"],
    { cwd: path.join(root, "server"), env: { ...process.env, FAVSYNC_DATA: path.join(work, "server"), PYTHONDONTWRITEBYTECODE: "1" }, stdio: "inherit" }));
  await until("servidor en marcha", async () => (await fetch(`${SERVER}/api/status`)).ok);
  const { token } = await (await fetch(`${SERVER}/api/setup`, { method: "POST", headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ user: "test", password: "clave-de-prueba" }) })).json();
  const api = async (p, method = "GET", body) => (await fetch(`${SERVER}/api/${p}`, { method,
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" }, body: body && JSON.stringify(body) })).json();

  const home = path.join(work, "home");
  mkdirSync(home);
  const profile = (n) => ({ id: `p${n}`, browser: "chrome", path: `/no-existe/${n}`, name: `Prueba ${n}`, code: `codigo${n}` });
  writeFileSync(path.join(home, "config.json"), JSON.stringify({ setupDone: true, paused: false, port: 47613,
    server: { url: SERVER, token }, groups: [{ id: "g1", name: "Pruebas", profiles: [profile(1), profile(2)] }] }));
  const startApp = () => {
    const app = spawn(path.join(root, "build/FavSync.app/Contents/MacOS/FavSync"), [], { env: { ...process.env, FAVSYNC_HOME: home }, stdio: "ignore" });
    processes.push(app);
    return app;
  };
  let app = startApp();
  const extension = path.join(home, "Extensiones/chromium");
  await until("la app exporta la extensión", async () => (await import("node:fs")).existsSync(path.join(extension, "manifest.json")));

  async function browser(n) {
    const context = await chromium.launchPersistentContext(path.join(work, `browser${n}`), {
      channel: "chromium", headless: true,
      args: [`--disable-extensions-except=${extension}`, `--load-extension=${extension}`],
    });
    contexts.push(context);
    const worker = context.serviceWorkers()[0] ?? (await context.waitForEvent("serviceworker"));
    return {
      context,
      run: (fn, arg) => worker.evaluate(fn, arg),
      pair: () => worker.evaluate((code) => chrome.storage.local.set({ code }), `codigo${n}`),
      // Barra y "Otros" como texto, para comparar.
      shape: () => worker.evaluate(async () => {
        const [tree] = await chrome.bookmarks.getTree();
        const out = [];
        const walk = (node, p) => (node.children ?? []).forEach((c) => { out.push(`${p}/${c.title} ${c.url ?? ""}`); walk(c, `${p}/${c.title}`); });
        for (const r of tree.children.filter((c) => ["1", "2"].includes(c.id))) walk(r, r.id);
        return out;
      }),
      find: (title) => worker.evaluate(async (t) => (await chrome.bookmarks.search({ title: t }))[0]?.id, title),
    };
  }

  const a = await browser(1);
  const b = await browser(2);
  const create = (br, parentId, title, url) => br.run((d) => chrome.bookmarks.create(d).then((n) => n.id), { parentId, title, url });
  await create(a, "1", "Solo A", "https://a.example/");
  await create(a, "1", "Común", "https://c.example/");
  await create(b, "1", "Común", "https://c.example/");
  await create(b, "2", "Solo B", "https://b.example/");
  await a.pair();
  await b.pair();
  const same = async (test) => { const [x, y] = [await a.shape(), await b.shape()]; return JSON.stringify(x) === JSON.stringify(y) && test(x); };
  await until("primera sincronización suma sin duplicar", () => same((s) => s.length === 3));

  const folder = await create(a, "1", "Carpeta", undefined);
  const inside = await create(a, folder, "Dentro", "https://d.example/");
  await until("alta de carpeta y marcador en A llega a B", () => same((s) => s.includes("1/Carpeta/Dentro https://d.example/")));

  await b.run((id) => chrome.bookmarks.update(id, { title: "Renombrado" }), await b.find("Dentro"));
  await until("cambio de nombre en B llega a A", () => same((s) => s.includes("1/Carpeta/Renombrado https://d.example/")));

  await a.run((id) => chrome.bookmarks.move(id, { parentId: "1", index: 0 }), inside);
  await until("mover en A llega a B en el mismo orden", () => same((s) => s[0] === "1/Renombrado https://d.example/"));
  await a.run(async () => {
    const [first] = await chrome.bookmarks.getChildren("1");
    await chrome.bookmarks.move(first.id, { parentId: "1", index: 3 });
  });
  await until("reordenar hacia abajo llega a B", () => same((s) => s[0] !== "1/Renombrado https://d.example/"));

  await b.run((id) => chrome.bookmarks.remove(id), await b.find("Solo A"));
  await until("borrado en B llega a A", () => same((s) => !s.some((l) => l.includes("Solo A"))));

  await until("el servidor tiene los mismos marcadores", async () => {
    const tree = (await api("groups/g1")).tree;
    return JSON.stringify(tree).includes("Renombrado") && !JSON.stringify(tree).includes("Solo A");
  });
  await api("groups/g1/nodes", "POST", { parent: "toolbar", title: "Desde la web", url: "https://w.example/" });
  await until("alta desde la web llega a los dos navegadores", () => same((s) => s.includes("1/Desde la web https://w.example/")));
  const webNode = (await api("groups/g1")).tree.toolbar.find((n) => n.title === "Desde la web");
  await api(`groups/g1/nodes/${webNode.id}`, "DELETE");
  await until("borrado desde la web llega a los dos navegadores", () => same((s) => !s.some((l) => l.includes("Desde la web"))));

  app.kill();
  await sleep(1000);
  await create(a, "1", "Con la app cerrada", "https://x.example/");
  app = startApp();
  await until("al reabrir la app se recupera lo añadido", () => same((s) => s.includes("1/Con la app cerrada https://x.example/")), 60);

  await sleep(2000);
  const before = (await api("groups/g1")).rev;
  await sleep(7000);
  if ((await api("groups/g1")).rev !== before) throw new Error("el servidor sigue cambiando sin motivo (bucle)");
  console.log("  ✓ en reposo no hay bucles");

  for (let i = 0; i < 20; i++) await create(a, "1", `m${i}`, `https://m${i}.example/`);
  await until("20 altas seguidas", () => same((s) => s.filter((l) => /\/m\d+ /.test(l)).length === 20));
  const total = (await b.shape()).length;
  await a.run(async () => { for (const n of await chrome.bookmarks.getChildren("1")) await chrome.bookmarks.removeTree(n.id); });
  await sleep(5000);
  if ((await b.shape()).length !== total) throw new Error("un borrado masivo se ha propagado sin confirmar");
  console.log("  ✓ un borrado masivo queda retenido");
  console.log("TODO CORRECTO");
} catch (error) {
  failed = true;
  console.error("FALLO:", error.message);
} finally {
  for (const c of contexts) await c.close().catch(() => {});
  processes.forEach((p) => p.kill());
  rmSync(work, { recursive: true, force: true });
  process.exit(failed ? 1 : 0);
}
