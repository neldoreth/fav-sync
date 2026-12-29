const api = globalThis.browser ?? globalThis.chrome;
const field = document.getElementById("code");
const label = document.getElementById("state");

api.storage.local.get(["code", "state"]).then(({ code, state }) => {
  field.value = code ?? "";
  label.textContent = state?.text ?? "Sin configurar";
});
api.storage.onChanged.addListener((changes) => {
  if (changes.state) label.textContent = changes.state.newValue.text;
});
document.getElementById("save").addEventListener("click", async () => {
  await api.storage.local.set({ code: field.value.trim() });
  api.runtime.sendMessage("connect").catch(() => {});
});
api.runtime.sendMessage("connect").catch(() => {});
