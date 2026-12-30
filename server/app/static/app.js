"use strict";
const ROOTS = { toolbar: "Barra de marcadores", other: "Otros marcadores", menu: "Menú de marcadores" };
const ALL = "all";
const ICONS = {
  all: "M4 6h16M4 12h16M4 18h16",
  folder: "M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z",
  folderPlus: "M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2zM12 11v5M9.5 13.5h5",
  star: "M6 4h12v17l-6-4-6 4z",
  chevron: "M9 6l6 6-6 6",
  plus: "M12 5v14M5 12h14",
  search: "M11 4a7 7 0 1 0 0 14 7 7 0 0 0 0-14zM20 20l-4-4",
  menu: "M4 7h16M4 12h16M4 17h16",
  list: "M9 6h11M9 12h11M9 18h11M4.5 6h.01M4.5 12h.01M4.5 18h.01",
  grid: "M4 4h7v7H4zM13 4h7v7h-7zM4 13h7v7H4zM13 13h7v7h-7z",
  compact: "M4 5h16M4 9.5h16M4 14h16M4 18.5h16",
  edit: "M4 20h4L19 9l-4-4L4 16zM13.5 6.5l4 4",
  trash: "M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13",
  up: "M12 19V5M6 11l6-6 6 6",
  down: "M12 5v14M6 13l6 6 6-6",
  brokenLink: "M10 14a4 4 0 0 0 6 .5l3-3a4 4 0 0 0-5.7-5.7l-1 1M14 10a4 4 0 0 0-6-.5l-3 3a4 4 0 0 0 5.7 5.7l1-1M4 4l3 3M17 17l3 3",
  download: "M12 4v11M7 11l5 5 5-5M5 20h14",
  logout: "M14 4h4a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2h-4M10 16l-4-4 4-4M6 12h10",
};

const $ = (id) => document.getElementById(id);
let groups = [];
let group = null;
let data = null;
let configured = true;
let selected = ALL;
let view = localStorage.getItem("view") || "list";
const expanded = new Set(Object.keys(ROOTS));
let index = new Map(); // id -> { item, parent }
let dragged = null;

// ---------- Utilidades ----------

function icon(name) {
  const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  svg.setAttribute("viewBox", "0 0 24 24");
  svg.setAttribute("aria-hidden", "true");
  const path = document.createElementNS("http://www.w3.org/2000/svg", "path");
  path.setAttribute("d", ICONS[name]);
  svg.append(path);
  return svg;
}

function element(tag, properties = {}, ...children) {
  const node = Object.assign(document.createElement(tag), properties);
  node.append(...children.filter(Boolean));
  return node;
}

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

async function act(path, method, body) {
  $("error").textContent = "";
  try {
    await api(path, method, body);
  } catch (error) {
    $("error").textContent = error.message;
  }
  await load();
}

const isFolder = (item) => item.url === undefined || item.url === null;
const nodePath = (id) => `groups/${group}/nodes/${encodeURIComponent(id)}`;
const childrenOf = (id) => (id in ROOTS ? data.tree[id] ?? [] : index.get(id)?.item.children ?? []);
const nameOf = (id) => (id === ALL ? "Todos los marcadores" : ROOTS[id] ?? index.get(id)?.item.title ?? "");
const count = (items) => items.reduce((n, i) => n + (isFolder(i) ? count(i.children ?? []) : 1), 0);

function hostOf(url) {
  try {
    return new URL(url).host.replace(/^www\./, "") || url.split(":")[0];
  } catch {
    return url.slice(0, 40);
  }
}

// ---------- Carga ----------

async function showLogin() {
  configured = (await api("status")).configured;
  $("main").hidden = true;
  $("login").hidden = false;
  $("login-help").textContent = configured ? "Tus marcadores, en cualquier equipo." : "Primera vez: crea tu usuario y contraseña.";
  $("login-button").textContent = configured ? "Entrar" : "Crear usuario";
}

async function load() {
  try {
    groups = await api("groups");
    if (!groups.some((g) => g.id === group)) {
      const saved = localStorage.getItem("group");
      group = groups.some((g) => g.id === saved) ? saved : groups[0]?.id ?? null;
    }
    data = group ? await api(`groups/${group}`) : null;
    index = new Map();
    const walk = (items, parent) => items.forEach((item) => {
      index.set(item.id, { item, parent });
      if (isFolder(item)) walk(item.children ?? [], item.id);
    });
    if (data) Object.keys(ROOTS).forEach((key) => walk(data.tree[key] ?? [], key));
    if (selected !== ALL && !(selected in ROOTS) && !index.has(selected)) selected = ALL;
    $("login").hidden = true;
    $("main").hidden = false;
    render();
  } catch (error) {
    if (error.status === 401) await showLogin();
    else $("error").textContent = error.message;
  }
}

// Recarga si la app u otra pestaña han cambiado algo.
async function poll() {
  if ($("main").hidden || $("editor").open || document.hidden || dragged) return;
  try {
    const revisions = await api("revisions");
    const changed = Object.keys(revisions).length !== groups.length || groups.some((g) => revisions[g.id] !== g.rev);
    if (changed) await load();
  } catch (error) {
    if (error.status === 401) await showLogin();
  }
}

function select(id) {
  selected = id;
  for (let at = index.get(id)?.parent; at; at = index.get(at)?.parent) expanded.add(at);
  $("search").value = "";
  $("main").classList.remove("menu-open");
  $("content").scrollTop = 0;
  render();
}

// ---------- Arrastrar y soltar ----------

function draggable(node, id) {
  node.draggable = true;
  node.addEventListener("dragstart", (event) => {
    dragged = id;
    event.dataTransfer.effectAllowed = "move";
    event.dataTransfer.setData("text/plain", index.get(id).item.url ?? index.get(id).item.title);
  });
  node.addEventListener("dragend", () => { dragged = null; });
}

function droppable(node, accepts, drop) {
  node.addEventListener("dragover", (event) => {
    if (!dragged || !accepts()) return;
    event.preventDefault();
    node.classList.add("drop");
  });
  node.addEventListener("dragleave", () => node.classList.remove("drop"));
  node.addEventListener("drop", (event) => {
    event.preventDefault();
    node.classList.remove("drop");
    const id = dragged;
    dragged = null;
    if (id) drop(id);
  });
}

/** ¿`target` es `id` o está dentro de él? */
function inside(target, id) {
  for (let at = target; at; at = index.get(at)?.parent) if (at === id) return true;
  return false;
}

const intoFolder = (node, folder) => droppable(node,
  () => !inside(folder, dragged) && index.get(dragged)?.parent !== folder,
  (id) => act(nodePath(id), "PATCH", { parent: folder }));

// ---------- Pintado ----------

function thumbnail(item) {
  if (isFolder(item)) return element("div", { className: "thumb folder" }, icon("folder"));
  const host = hostOf(item.url);
  const box = element("div", { className: "thumb" }, element("span", { textContent: (host[0] ?? "?").toUpperCase() }));
  box.style.setProperty("--hue", [...host].reduce((h, c) => (h * 31 + c.charCodeAt(0)) % 360, 7));
  if (/^https?:/i.test(item.url)) {
    const image = element("img", { alt: "", loading: "lazy", draggable: false });
    image.onerror = () => image.remove();
    image.onload = () => box.firstChild.remove();
    image.src = `/api/icon?url=${encodeURIComponent(new URL(item.url, location.href).origin)}`;
    box.append(image);
  }
  return box;
}

function actionButton(name, title, run, className = "") {
  const button = element("button", { type: "button", title, className }, icon(name));
  button.setAttribute("aria-label", title);
  button.addEventListener("click", (event) => { event.stopPropagation(); run(); });
  return button;
}

function card(id) {
  const { item, parent } = index.get(id);
  const folder = isFolder(item);
  const searching = $("search").value.trim() || selected === ALL;
  const title = item.title || (folder ? "Sin nombre" : hostOf(item.url));
  const meta = element("div", { className: "meta" });
  if (folder) {
    const total = count(item.children ?? []);
    meta.append(element("span", { textContent: `${total} ${total === 1 ? "marcador" : "marcadores"}` }));
  } else {
    meta.append(element("span", { textContent: hostOf(item.url) }));
  }
  if (searching) meta.append(element("span", { textContent: `· ${nameOf(parent)}` }));

  const siblings = childrenOf(parent);
  const position = siblings.indexOf(item);
  const actions = element("div", { className: "actions" },
    !searching && actionButton("up", "Subir", () => act(nodePath(id), "PATCH", { index: position - 1 }), "reorder"),
    !searching && actionButton("down", "Bajar", () => act(nodePath(id), "PATCH", { index: position + 1 }), "reorder"),
    actionButton("edit", "Editar", () => edit(id, parent, folder)),
    actionButton("trash", "Borrar", () => {
      const what = folder ? `la carpeta «${title}» y todo su contenido` : `«${title}»`;
      if (confirm(`¿Borrar ${what} en todos los navegadores?`)) act(nodePath(id), "DELETE");
    }, "danger"));

  const node = element("article", { className: "item", tabIndex: 0, title: item.url ?? "" },
    thumbnail(item),
    element("div", { className: "text" }, element("div", { className: "name", textContent: title }), meta),
    actions);
  const open = () => {
    if (folder) select(id);
    // Solo se abren direcciones web: nunca `javascript:` ni similares.
    else if (/^(https?|ftp):/i.test(item.url)) window.open(item.url, "_blank", "noopener,noreferrer");
    else edit(id, parent, false);
  };
  node.addEventListener("click", open);
  node.addEventListener("keydown", (event) => { if (event.key === "Enter" && event.target === node) open(); });

  draggable(node, id);
  if (folder) {
    intoFolder(node, id);
  } else if (!searching) {
    // Soltar sobre un marcador coloca delante de él.
    droppable(node, () => dragged !== id && !inside(parent, dragged), (moved) => {
      const rest = siblings.filter((s) => s.id !== moved);
      act(nodePath(moved), "PATCH", { parent, index: rest.indexOf(item) });
    });
  }
  return node;
}

function navItem(id, iconName, label, total, depth, hasFolders) {
  const open = element("button", { type: "button", className: "open" }, icon(iconName), element("span", { textContent: label }));
  open.addEventListener("click", () => select(id));
  const twisty = element("button", { type: "button", className: "twisty" }, hasFolders ? icon("chevron") : null);
  twisty.setAttribute("aria-label", `Desplegar ${label}`);
  twisty.disabled = !hasFolders;
  twisty.classList.toggle("expanded", expanded.has(id));
  twisty.addEventListener("click", () => {
    expanded.has(id) ? expanded.delete(id) : expanded.add(id);
    renderNav();
  });
  const row = element("div", { className: `nav-item${selected === id ? " active" : ""}` },
    twisty, open, element("small", { textContent: total }));
  row.style.paddingLeft = `${depth * 14}px`;
  if (id !== ALL) intoFolder(row, id);
  if (index.has(id)) draggable(row, id);
  return row;
}

function renderNav() {
  const nodes = [];
  const walk = (id, label, items, depth, iconName) => {
    const folders = items.filter(isFolder);
    nodes.push(navItem(id, iconName, label, count(items), depth, folders.length > 0));
    if (expanded.has(id)) folders.forEach((f) => walk(f.id, f.title || "Sin nombre", f.children ?? [], depth + 1, "folder"));
  };
  if (data) {
    const total = Object.keys(ROOTS).reduce((n, k) => n + count(data.tree[k] ?? []), 0);
    nodes.push(navItem(ALL, "all", "Todos", total, 0, false));
    nodes.push(element("div", { className: "nav-title", textContent: "Colecciones" }));
    for (const [key, label] of Object.entries(ROOTS)) {
      if (key === "menu" && !data.tree[key]?.length) continue;
      walk(key, label, data.tree[key] ?? [], 0, key === "toolbar" ? "star" : "folder");
    }
  }
  $("nav").replaceChildren(...nodes);
}

function visibleIds() {
  const query = $("search").value.trim().toLowerCase();
  if (query) {
    return [...index.values()]
      .filter(({ item }) => `${item.title} ${item.url ?? ""}`.toLowerCase().includes(query))
      .map(({ item }) => item.id);
  }
  if (selected === ALL) return [...index.values()].filter(({ item }) => !isFolder(item)).map(({ item }) => item.id);
  return childrenOf(selected).map((item) => item.id);
}

function renderItems() {
  const query = $("search").value.trim();
  $("title").textContent = !data ? "Marcadores" : query ? `Resultados de «${query}»` : nameOf(selected);
  const trail = [];
  for (let at = index.get(selected)?.parent; at && !query; at = index.get(at)?.parent) trail.unshift(at);
  $("crumbs").replaceChildren(...trail.flatMap((id) => {
    const crumb = element("button", { type: "button", textContent: nameOf(id) });
    crumb.addEventListener("click", () => select(id));
    return [crumb, element("span", { textContent: "/" })];
  }));

  const ids = data ? visibleIds() : [];
  const container = $("items");
  container.className = ids.length ? view : "";
  if (ids.length) {
    container.replaceChildren(...ids.map(card));
  } else {
    const message = !data ? "Todavía no hay grupos. Conecta la app de Mac a este servidor."
      : query ? "Ningún marcador coincide." : "Esta colección está vacía.";
    container.replaceChildren(element("div", { className: "empty" }, icon(query ? "search" : "folder"),
      element("div", { textContent: message })));
  }
}

function render() {
  $("groups").replaceChildren(...groups.map((g) => element("option", { value: g.id, textContent: `${g.name} (${g.count})` })));
  if (group) {
    $("groups").value = group;
    $("export").href = `/api/groups/${group}/export.html`;
  }
  for (const id of ["add", "add-folder", "delete-group", "dead-links"]) $(id).disabled = !data;
  for (const button of $("views").children) button.classList.toggle("active", button.dataset.view === view);
  renderNav();
  renderItems();
}

// ---------- Edición ----------

function folderOptions(exclude) {
  const options = [];
  const walk = (items, depth) => {
    for (const item of items) {
      if (!isFolder(item) || item.id === exclude) continue;
      options.push(element("option", { value: item.id, textContent: `${"\u2003".repeat(depth)}${item.title}` }));
      walk(item.children ?? [], depth + 1);
    }
  };
  for (const [key, label] of Object.entries(ROOTS)) {
    options.push(element("option", { value: key, textContent: label }));
    walk(data.tree[key] ?? [], 1);
  }
  return options;
}

function edit(id, parent, folder) {
  const dialog = $("editor");
  const form = dialog.querySelector("form");
  const item = id ? index.get(id).item : null;
  const target = group;
  $("editor-title").textContent = item ? "Editar" : folder ? "Nueva carpeta" : "Nuevo marcador";
  $("preview").replaceChildren(...(item || folder ? [thumbnail(item ?? { title: "" })] : []));
  form.elements.title.value = item?.title ?? "";
  form.elements.url.value = item?.url ?? "";
  form.elements.url.required = !folder;
  $("url-field").hidden = folder;
  form.elements.parent.replaceChildren(...folderOptions(id));
  form.elements.parent.value = parent;
  dialog.returnValue = "cancel";
  dialog.onclose = () => {
    if (dialog.returnValue !== "save") return;
    const title = form.elements.title.value;
    const url = folder ? undefined : form.elements.url.value.trim();
    const destination = form.elements.parent.value;
    if (!item) return act(`groups/${target}/nodes`, "POST", { parent: destination, title, url });
    const change = { title, url };
    if (destination !== parent) change.parent = destination;
    act(`groups/${target}/nodes/${encodeURIComponent(id)}`, "PATCH", change);
  };
  dialog.showModal();
}

// ---------- Enlaces muertos ----------

const BATCH = 16;
let linkRun = 0; // al cerrar o repetir, la búsqueda anterior se abandona
let linkGroup = null;

const checkedLinks = () => [...$("links-results").querySelectorAll("input[data-id]:checked")];

function updateDeleteButton() {
  const total = checkedLinks().length;
  $("links-delete").disabled = !total;
  $("links-delete").textContent = total ? `Borrar ${total} ${total === 1 ? "enlace" : "enlaces"}` : "Borrar";
}

function folderPath(id) {
  const trail = [];
  for (let at = index.get(id)?.parent; at; at = index.get(at)?.parent) trail.unshift(nameOf(at));
  return trail.join(" / ");
}

function linkRow({ id, title, url, folder, detail }, checked) {
  const box = element("input", { type: "checkbox", checked });
  box.dataset.id = id;
  box.dataset.url = url;
  box.addEventListener("change", updateDeleteButton);
  // Para revisarlo a mano antes de borrarlo (solo direcciones web).
  const open = element("a", { href: url, target: "_blank", rel: "noopener noreferrer", textContent: url, title: url });
  return element("li", {},
    element("label", {}, box, element("span", { className: "name", textContent: title || hostOf(url) })),
    element("div", { className: "link-info" }, open,
      element("span", { textContent: `${detail} · ${folder}` })));
}

function linkSection(title, help, rows, checked) {
  if (!rows.length) return null;
  const list = element("ul", {}, ...rows.map((row) => linkRow(row, checked)));
  const all = element("input", { type: "checkbox", checked });
  all.addEventListener("change", () => {
    for (const box of list.querySelectorAll("input")) box.checked = all.checked;
    updateDeleteButton();
  });
  return element("section", {},
    element("label", { className: "section-title" }, all, element("h3", { textContent: `${title} (${rows.length})` })),
    element("p", { textContent: help }),
    list);
}

async function findDeadLinks() {
  const run = ++linkRun;
  linkGroup = group;
  // Foto de los datos: la web puede recargarse mientras dura la búsqueda.
  const links = new Map([...index.values()]
    .filter(({ item }) => !isFolder(item) && /^https?:/i.test(item.url))
    .map(({ item }) => [item.id, { id: item.id, title: item.title, url: item.url, folder: folderPath(item.id) }]));
  const ids = [...links.keys()];
  const found = { dead: [], doubtful: [] };
  const progress = $("links-progress");
  Object.assign(progress, { hidden: !ids.length, max: ids.length, value: 0 });
  $("links-results").replaceChildren();
  $("links-error").textContent = "";
  updateDeleteButton();
  $("links").showModal();

  let done = 0;
  try {
    for (; done < ids.length; done += BATCH) {
      $("links-status").textContent = `Comprobando ${done} de ${ids.length}…`;
      const results = await api(`groups/${linkGroup}/check-links`, "POST", { ids: ids.slice(done, done + BATCH) });
      if (run !== linkRun) return;
      for (const [id, { state, detail }] of Object.entries(results)) {
        found[state]?.push({ ...links.get(id), detail });
      }
      progress.value = done + BATCH;
    }
  } catch (error) {
    if (run !== linkRun) return;
    $("links-error").textContent = `La comprobación se ha interrumpido: ${error.message}`;
  }

  progress.hidden = true;
  const checked = Math.min(done, ids.length);
  const problems = found.dead.length + found.doubtful.length;
  $("links-status").textContent = `${checked} ${checked === 1 ? "enlace comprobado" : "enlaces comprobados"}. `
    + (problems ? "Lo que borres desaparece de todos los navegadores; si son muchos, la app pedirá confirmación."
      : "No se ha encontrado ninguno muerto.");
  $("links-results").replaceChildren(...[
    linkSection("Muertos", "La página o el dominio ya no existen.", found.dead, true),
    linkSection("Dudosos", "El servidor no ha podido abrirlos, pero puede que a ti sí te funcionen (red local, VPN, "
      + "caída temporal). Ábrelos antes de marcarlos.", found.doubtful, false),
  ].filter(Boolean));
  updateDeleteButton();
}

async function deleteDeadLinks() {
  const boxes = checkedLinks();
  const what = boxes.length === 1 ? "este enlace" : `estos ${boxes.length} enlaces`;
  if (!confirm(`¿Borrar ${what} en todos los navegadores?`)) return;
  $("links-delete").disabled = true;
  $("links-error").textContent = "";
  try {
    const links = boxes.map((box) => ({ id: box.dataset.id, url: box.dataset.url }));
    const { deleted } = await api(`groups/${linkGroup}/delete-links`, "POST", { links });
    for (const box of boxes) box.closest("li").remove();
    for (const section of $("links-results").querySelectorAll("section")) {
      const left = section.querySelectorAll("li").length;
      if (!left) section.remove();
      else section.querySelector("h3").textContent = section.querySelector("h3").textContent.replace(/\d+/, left);
    }
    $("links-status").textContent = `${deleted} ${deleted === 1 ? "enlace borrado" : "enlaces borrados"}.`;
    await load();
  } catch (error) {
    $("links-error").textContent = error.message;
  }
  updateDeleteButton();
}

// ---------- Eventos ----------

$("dead-links").addEventListener("click", () => {
  $("main").classList.remove("menu-open");
  findDeadLinks();
});
$("links-close").addEventListener("click", () => $("links").close());
$("links").addEventListener("close", () => { linkRun++; });
$("links-delete").addEventListener("click", deleteDeadLinks);

for (const node of document.querySelectorAll("[data-icon]")) node.prepend(icon(node.dataset.icon));
const current = () => (selected === ALL ? "toolbar" : selected);
$("add").addEventListener("click", () => edit(null, current(), false));
$("add-folder").addEventListener("click", () => edit(null, current(), true));
$("search").addEventListener("input", renderItems);
$("menu").addEventListener("click", () => $("main").classList.add("menu-open"));
$("shade").addEventListener("click", () => $("main").classList.remove("menu-open"));
$("views").addEventListener("click", (event) => {
  const button = event.target.closest("button");
  if (!button) return;
  view = button.dataset.view;
  localStorage.setItem("view", view);
  render();
});
$("groups").addEventListener("change", () => {
  group = $("groups").value;
  localStorage.setItem("group", group);
  selected = ALL;
  load();
});
document.addEventListener("keydown", (event) => {
  if (event.key === "/" && !$("main").hidden && !$("editor").open && !$("links").open && !/INPUT|SELECT/.test(document.activeElement.tagName)) {
    event.preventDefault();
    $("search").focus();
  }
});
$("login").querySelector("form").addEventListener("submit", async (event) => {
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
$("delete-group").addEventListener("click", () => {
  if (confirm("¿Borrar este grupo del servidor? Si la app de Mac aún lo tiene, volverá a subirlo.")) {
    act(`groups/${group}`, "DELETE");
  }
});
setInterval(poll, 5000);
load();
