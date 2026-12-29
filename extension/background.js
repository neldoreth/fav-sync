// Extensión FavSync: manda el árbol de marcadores a la app y aplica las órdenes que recibe.
const api = globalThis.browser ?? globalThis.chrome;
const isFirefox = api.runtime.getURL("").startsWith("moz-extension:");
const MENU_TITLE = "Menú de marcadores";
const URL_APP = "ws://127.0.0.1:47613";

let socket = null;
let applying = false;
let seq = 0;
let pendingCreated = {};
let debounce = null;
let queue = Promise.resolve();

const enqueue = (task) => (queue = queue.then(task).catch((e) => console.error("FavSync", e)));
const setState = (state) => api.storage.local.set({ state });
const send = (message) => {
  if (socket?.readyState === WebSocket.OPEN) socket.send(JSON.stringify(message));
};

async function connect() {
  if (socket && socket.readyState <= WebSocket.OPEN) return;
  const { code } = await api.storage.local.get("code");
  if (!code) return setState({ text: "Falta el código del perfil" });
  if (socket && socket.readyState <= WebSocket.OPEN) return;
  const current = new WebSocket(URL_APP);
  socket = current;
  seq = 0;
  pendingCreated = {};
  current.onopen = () => send({ type: "hello", code });
  current.onclose = () => {
    if (socket === current) {
      socket = null;
      setState({ text: "Sin conexión con la app FavSync" });
    }
  };
  current.onmessage = (event) => {
    const message = JSON.parse(event.data);
    if (message.type === "welcome") setState({ text: `Conectado: ${message.profile} → ${message.group}` });
    else if (message.type === "error") setState({ text: message.error });
    else if (message.type === "refresh") enqueue(snapshot);
    else if (message.type === "ops") enqueue(() => apply(message));
  };
}

// ---------- Lectura ----------

async function roots() {
  const [tree] = await api.bookmarks.getTree();
  const found = { toolbar: [], other: [] };
  if (isFirefox) {
    const byId = Object.fromEntries(tree.children.map((n) => [n.id, n]));
    found.toolbar = [byId["toolbar_____"]];
    found.other = [byId["unfiled_____"]];
    found.menu = [byId["menu________"]];
  } else {
    // Chrome puede tener dos barras (cuenta y local); la primera sincronizada recibe lo nuevo.
    const ordered = [...tree.children].sort((a, b) => Number(b.syncing === true) - Number(a.syncing === true));
    for (const node of ordered) {
      const type = node.folderType ?? { 1: "bookmarks-bar", 2: "other" }[node.id];
      if (type === "bookmarks-bar") found.toolbar.push(node);
      if (type === "other") found.other.push(node);
    }
    const menu = found.other.flatMap((r) => r.children ?? []).find((n) => !n.url && n.title === MENU_TITLE);
    found.menu = menu ? [menu] : [];
  }
  return found;
}

const usable = (node) => node.type !== "separator" && !node.url?.startsWith("place:");

function convert(node) {
  const item = { id: node.id, title: node.title ?? "" };
  if (node.url) item.url = node.url;
  else item.children = (node.children ?? []).filter(usable).map(convert);
  return item;
}

async function snapshot() {
  if (socket?.readyState !== WebSocket.OPEN) return;
  const found = await roots();
  const menuIds = new Set(isFirefox ? [] : found.menu.map((n) => n.id));
  const tree = {};
  for (const [key, nodes] of Object.entries(found)) {
    tree[key] = nodes
      .flatMap((r) => r.children ?? [])
      .filter((n) => usable(n) && !menuIds.has(n.id))
      .map(convert);
  }
  send({ type: "snapshot", tree, created: pendingCreated, ack: seq });
  pendingCreated = {};
}

// ---------- Escritura ----------

async function apply({ ops, seq: number }) {
  applying = true;
  seq = number;
  const made = {};
  let done = 0;
  try {
    const found = await roots();
    const resolve = async (ref) => {
      const kind = ref.slice(0, 1);
      const value = ref.slice(2);
      if (kind === "L") return value;
      if (kind === "N") return made[value];
      if (value === "menu" && !found.menu?.length) {
        found.menu = [await api.bookmarks.create({ parentId: found.other[0].id, title: MENU_TITLE })];
      }
      return found[value][0].id;
    };
    // Posición justo detrás de `after` (o al principio).
    const indexAfter = async (parentId, after, movingId) => {
      if (!after) return 0;
      const afterId = await resolve(after);
      const children = await api.bookmarks.getChildren(parentId);
      const at = children.findIndex((n) => n.id === afterId);
      if (at < 0) return children.length;
      // Firefox cuenta la posición después de sacar el elemento; Chrome, antes.
      const from = children.findIndex((n) => n.id === movingId);
      return isFirefox && from >= 0 && from < at ? at : at + 1;
    };

    for (const op of ops) {
      try {
        if (op.op === "create") {
          const parentId = await resolve(op.parent);
          const details = { parentId, title: op.title, index: await indexAfter(parentId, op.after) };
          if (op.url != null) details.url = op.url;
          else if (isFirefox) details.type = "folder";
          made[op.ref.slice(2)] = (await api.bookmarks.create(details)).id;
        } else if (op.op === "move") {
          const id = await resolve(op.ref);
          const parentId = await resolve(op.parent);
          await api.bookmarks.move(id, { parentId, index: await indexAfter(parentId, op.after, id) });
        } else if (op.op === "update") {
          const changes = { title: op.title };
          if (op.url != null) changes.url = op.url;
          await api.bookmarks.update(await resolve(op.ref), changes);
        } else if (op.op === "remove") {
          // `remove` falla en carpetas con contenido: nunca se borra de más.
          await api.bookmarks.remove(await resolve(op.ref));
        }
        done++;
      } catch (error) {
        console.warn("FavSync: orden no aplicada", op, error.message);
      }
    }
  } finally {
    applying = false;
  }
  Object.assign(pendingCreated, made);
  // Si no se ha podido aplicar nada no se insiste, para no entrar en bucle.
  if (done > 0) await snapshot();
}

// ---------- Eventos ----------

function changed() {
  if (applying) return;
  clearTimeout(debounce);
  debounce = setTimeout(() => enqueue(snapshot), 500);
  connect();
}

for (const event of ["onCreated", "onRemoved", "onChanged", "onMoved", "onChildrenReordered"]) {
  api.bookmarks[event]?.addListener(changed);
}
api.storage.onChanged.addListener((changes) => {
  if (!changes.code) return;
  socket?.close();
  socket = null;
  connect();
});
api.runtime.onMessage.addListener((message) => {
  if (message === "connect") connect();
});
api.runtime.onStartup.addListener(connect);
api.runtime.onInstalled.addListener(connect);
api.alarms.create("favsync", { periodInMinutes: 0.5 });
api.alarms.onAlarm.addListener(connect);
// El tráfico periódico mantiene vivo el service worker mientras la app está abierta.
setInterval(() => send({ type: "ping" }), 20000);
connect();
