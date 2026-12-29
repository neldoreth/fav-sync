"use strict";
const ROOTS = { toolbar: "Barra de marcadores", other: "Otros marcadores", menu: "Menú de marcadores" };
const $ = (id) => document.getElementById(id);
const closed = new Set();
let groups = [];
let current = null;
let data = null;
let configured = true;

async function api(path, method = "GET", body) {
  const response = await fetch(`/api/${path}`, {
    method,
    headers: body ? { "Content-Type": "application/json" } : {},
    body: body ? JSON.stringify(body) : undefined,
  });
  if (!response.ok) {
    const detail = (await response.json().catch(() => ({}))).detail;
    const error = new Error(typeof detail === "string" ? detail : `Error ${response.status}`);
    error.status = response.status;
    throw error;
  }
  return response.json();
}

async function showLogin() {
  configured = (await api("status")).configured;
  $("main").hidden = true;
  $("login").hidden = false;
  $("login-help").textContent = configured ? "" : "Primera vez: crea tu usuario y contraseña.";
  $("login-button").textContent = configured ? "Entrar" : "Crear usuario";
}

async function load() {
  try {
    groups = await api("groups");
    if (!groups.some((g) => g.id === current)) current = groups[0]?.id ?? null;
    data = current ? await api(`groups/${current}`) : null;
    $("login").hidden = true;
    $("main").hidden = false;
    render();
  } catch (error) {
    if (error.status === 401) await showLogin();
    else $("error").textContent = error.message;
  }
}

// Recarga si la app o otra pestaña han cambiado algo.
async function poll() {
  if ($("main").hidden || $("editor").open || document.hidden) return;
  try {
    const revisions = await api("revisions");
    const changed = Object.keys(revisions).length !== groups.length
      || groups.some((g) => revisions[g.id] !== g.rev);
    if (changed) await load();
    $("error").textContent = "";
  } catch (error) {
    if (error.status === 401) await showLogin();
  }
}

async function act(path, method, body) {
  $("error").textContent = "";
  try {
    await api(path, method, body);
  } catch (error) {
    $("error").textContent = error.message;
  }
  await load();
}

function element(tag, properties = {}, ...children) {
  const node = Object.assign(document.createElement(tag), properties);
  node.append(...children);
  return node;
}

const button = (label, title, onclick) => element("button", { type: "button", textContent: label, title, onclick });

function matches(item, query) {
  return `${item.title} ${item.url ?? ""}`.toLowerCase().includes(query)
    || (item.children ?? []).some((child) => matches(child, query));
}

function row(item, parent, position, query) {
  const folder = item.url === undefined || item.url === null;
  const name = element("span", { className: "name" });
  const open = query || !closed.has(item.id);
  if (folder) {
    name.textContent = `${open ? "▾" : "▸"} 📁 ${item.title}`;
    name.onclick = () => {
      closed.has(item.id) ? closed.delete(item.id) : closed.add(item.id);
      render();
    };
  } else {
    // Solo se enlazan direcciones web: nunca `javascript:` ni similares.
    const safe = /^(https?|ftp):/i.test(item.url);
    const label = item.title || item.url;
    name.append(safe
      ? element("a", { href: item.url, textContent: label, target: "_blank", rel: "noreferrer noopener" })
      : element("span", { textContent: label }));
    name.append(element("small", { textContent: item.url.slice(0, 120) }));
  }
  const base = `groups/${current}/nodes/${encodeURIComponent(item.id)}`;
  const actions = element("span", { className: "actions" });
  if (folder) {
    actions.append(
      button("＋", "Añadir marcador aquí", () => edit(null, item.id, false)),
      button("📁", "Añadir carpeta aquí", () => edit(null, item.id, true)),
    );
  }
  actions.append(
    button("↑", "Subir", () => act(base, "PATCH", { index: position - 1 })),
    button("↓", "Bajar", () => act(base, "PATCH", { index: position + 1 })),
    button("✎", "Editar", () => edit(item, parent, folder)),
    button("✕", "Borrar", () => {
      const what = folder ? `la carpeta «${item.title}» y todo su contenido` : `«${item.title || item.url}»`;
      if (confirm(`¿Borrar ${what} en todos los navegadores?`)) act(base, "DELETE");
    }),
  );
  const li = element("li", {}, element("div", { className: folder ? "row folder" : "row" }, name, actions));
  if (folder && open) li.append(list(item.children ?? [], item.id, query));
  return li;
}

function list(items, parent, query) {
  const ul = element("ul");
  items.forEach((item, position) => {
    if (!query || matches(item, query)) ul.append(row(item, parent, position, query));
  });
  return ul;
}

function render() {
  $("groups").replaceChildren(...groups.map((g) => {
    const tab = button(`${g.name} (${g.count})`, "", () => { current = g.id; load(); });
    tab.setAttribute("aria-current", String(g.id === current));
    return tab;
  }));
  $("toolbar").hidden = !data;
  if (!data) {
    $("tree").replaceChildren(element("p", { textContent: "Todavía no hay grupos. Conecta la app de Mac a este servidor." }));
    return;
  }
  const query = $("search").value.trim().toLowerCase();
  $("summary").textContent = `${groups.find((g) => g.id === current).count} marcadores`;
  $("export").href = `/api/groups/${current}/export.html`;
  const top = element("ul");
  for (const [key, label] of Object.entries(ROOTS)) {
    const items = data.tree[key] ?? [];
    if (key === "menu" && !items.length) continue;
    const head = element("div", { className: "row folder" },
      element("span", { className: "name", textContent: label }),
      element("span", { className: "actions" },
        button("＋", "Añadir marcador", () => edit(null, key, false)),
        button("📁", "Añadir carpeta", () => edit(null, key, true))));
    top.append(element("li", {}, head, list(items, key, query)));
  }
  $("tree").replaceChildren(top);
}

function folderOptions(exclude) {
  const options = [];
  const walk = (items, depth) => {
    for (const item of items) {
      if (item.url != null || item.id === exclude) continue;
      options.push(element("option", { value: item.id, textContent: `${"— ".repeat(depth)}${item.title}` }));
      walk(item.children ?? [], depth + 1);
    }
  };
  for (const [key, label] of Object.entries(ROOTS)) {
    options.push(element("option", { value: key, textContent: label }));
    walk(data.tree[key] ?? [], 1);
  }
  return options;
}

function edit(item, parent, folder) {
  const dialog = $("editor");
  const form = dialog.querySelector("form");
  const group = current;
  $("editor-title").textContent = item ? "Editar" : folder ? "Nueva carpeta" : "Nuevo marcador";
  form.elements.title.value = item?.title ?? "";
  form.elements.url.value = item?.url ?? "";
  form.elements.url.required = !folder;
  $("url-field").hidden = folder;
  form.elements.parent.replaceChildren(...folderOptions(item?.id));
  form.elements.parent.value = parent;
  dialog.returnValue = "cancel";
  dialog.onclose = () => {
    if (dialog.returnValue !== "save") return;
    const title = form.elements.title.value;
    const url = folder ? undefined : form.elements.url.value.trim();
    const target = form.elements.parent.value;
    if (!item) return act(`groups/${group}/nodes`, "POST", { parent: target, title, url });
    const change = { title, url };
    if (target !== parent) change.parent = target;
    act(`groups/${group}/nodes/${encodeURIComponent(item.id)}`, "PATCH", change);
  };
  dialog.showModal();
}

$("login").addEventListener("submit", async (event) => {
  event.preventDefault();
  $("login-error").textContent = "";
  const form = new FormData(event.target);
  try {
    await api(configured ? "login" : "setup", "POST", Object.fromEntries(form));
    event.target.reset();
    await load();
  } catch (error) {
    $("login-error").textContent = error.status === 401 ? "Usuario o contraseña incorrectos" : error.message;
  }
});
$("logout").addEventListener("click", async () => { await api("logout", "POST").catch(() => {}); await showLogin(); });
$("search").addEventListener("input", render);
$("delete-group").addEventListener("click", () => {
  if (confirm("¿Borrar este grupo del servidor? Si la app de Mac aún lo tiene, volverá a subirlo.")) {
    act(`groups/${current}`, "DELETE");
  }
});
setInterval(poll, 5000);
load();
