"use strict";

const terminal = document.querySelector("#terminal");
const viewport = document.querySelector("#viewport");
const statusLine = document.querySelector("#status");
const scale = document.querySelector("#scale");
const buttons = Array.from(document.querySelectorAll("button[data-key]"));
const token = location.hash.slice(1);
const validToken = /^[!-~]{1,256}$/.test(token);
const auth = validToken ? "Bearer " + token : "";
const keys = new Map(Object.entries({
  ArrowLeft: "left", ArrowRight: "right", ArrowUp: "up", ArrowDown: "down",
  Enter: "enter", Escape: "esc", " ": "space", Home: "home", End: "end",
  PageUp: "pageup", PageDown: "pagedown",
}));
let frameWidth = 127;
let active = false;
let generation = 0;
let queue = [];
let sending = false;
let lastRows = [];

function status(message, state) {
  statusLine.textContent = message;
  statusLine.dataset.state = state;
}
function live(value) {
  active = value;
  if (!value) {
    generation++;
    queue = [];
  }
  for (const button of buttons) button.disabled = !value;
}

const base = [
  "#000000","#800000","#008000","#808000","#000080","#800080","#008080","#c0c0c0",
  "#808080","#ff0000","#00ff00","#ffff00","#0000ff","#ff00ff","#00ffff","#ffffff",
];
const steps = [0, 95, 135, 175, 215, 255];
const colors = Array.from({length: 256}, (_, i) => {
  if (i < 16) return base[i];
  if (i < 232) {
    const j = i - 16;
    return "rgb(" + [steps[Math.floor(j / 36)], steps[Math.floor(j / 6) % 6], steps[j % 6]].join(",") + ")";
  }
  const grey = 8 + (i - 232) * 10;
  return "rgb(" + [grey, grey, grey].join(",") + ")";
});
function resize() {
  const size = {small: 10, normal: 14, large: 18}[scale.value]
    ?? Math.max(5, Math.min(18, (viewport.clientWidth - 16) / (frameWidth * 0.63)));
  terminal.style.setProperty("--terminal-size", size + "px");
}
scale.addEventListener("change", resize);
window.addEventListener("resize", resize);
function ansi(n) {
  return Number.isInteger(n) && n >= 0 && n < 256;
}
function display(frame) {
  if (!frame || !Number.isInteger(frame.width) || frame.width < 1 || frame.width > 240
      || !Number.isInteger(frame.height) || frame.height < 1 || frame.height > 100
      || !Array.isArray(frame.rows) || frame.rows.length !== frame.height) return false;
  for (const row of frame.rows) {
    if (!Array.isArray(row) || row.length > frame.width) return false;
    let cells = 0;
    for (const run of row) {
      if (!Array.isArray(run) || run.length !== 3 || typeof run[0] !== "string"
          || /[\x00-\x1f\x7f-\x9f]/.test(run[0]) || !ansi(run[1])
          || (run[2] !== null && !ansi(run[2]))) return false;
      cells += Array.from(run[0]).length;
      if (cells > frame.width) return false;
    }
  }
  if (frameWidth !== frame.width) {
    frameWidth = frame.width;
    resize();
  }
  while (terminal.children.length > frame.height) terminal.lastElementChild.remove();
  lastRows.length = frame.height;
  frame.rows.forEach((row, i) => {
    const serialized = JSON.stringify(row);
    if (lastRows[i] === serialized && terminal.children[i]) return;
    lastRows[i] = serialized;
    let node = terminal.children[i];
    if (!node) {
      node = document.createElement("div");
      node.className = "row";
      terminal.append(node);
    }
    const fragment = document.createDocumentFragment();
    for (const [text, fg, bg] of row) {
      if (!text) continue;
      const run = document.createElement("span");
      run.className = "run";
      run.style.color = colors[fg];
      if (bg !== null) run.style.backgroundColor = colors[bg];
      const chars = Array.from(text);
      run.style.width = chars.length + "ch";
      if (/^[\x20-\x7e]+$/.test(text)) run.textContent = text;
      else for (const char of chars) {
        const cell = document.createElement("span");
        cell.className = "cell";
        cell.textContent = char;
        run.append(cell);
      }
      fragment.append(run);
    }
    node.replaceChildren(fragment);
  });
  return true;
}

function send(key) {
  if (!active || queue.length >= 8) return;
  queue.push(key);
  void drain();
}
async function drain() {
  if (sending) return;
  sending = true;
  try {
    while (active && queue.length) {
      const key = queue.shift();
      const id = generation;
      let response;
      try {
        response = await fetch("/api/input", {
          method: "POST",
          headers: {"Authorization": auth, "Content-Type": "text/plain;charset=UTF-8"},
          credentials: "omit", cache: "no-store", redirect: "error",
          body: key, signal: AbortSignal.timeout(3500),
        });
      } catch {
        if (id === generation) {
          queue = [];
          status("Input not confirmed. Press again to retry.", "error");
        }
        continue;
      }
      if (id !== generation) continue;
      if (!response.ok) {
        queue = [];
        status(response.status === 409 ? "Input is unavailable. Check the game and try again."
          : response.status === 429 ? "Too many inputs. Pause briefly and try again."
          : "Input rejected (" + response.status + ").", "error");
        if (response.status === 429) await delay(500);
      } else status("Connected", "ready");
    }
  } finally { sending = false; }
}
for (const button of buttons) button.addEventListener("click", () => send(button.dataset.key));
document.addEventListener("keydown", event => {
  if (!active || event.defaultPrevented || event.isComposing || event.metaKey || event.ctrlKey
      || event.altKey || event.target instanceof Element
         && event.target.closest("button, input, select, textarea, summary, a, [contenteditable]")) return;
  const key = keys.get(event.key) ?? (/^[\x21-\x7e]$/.test(event.key) ? event.key.toLowerCase() : null);
  if (!key) return;
  event.preventDefault();
  send(key);
});
const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
async function consume(stream) {
  const reader = stream.getReader();
  const decoder = new TextDecoder();
  let buffer = "";
  let eventName = "";
  let data = [];
  let seen = false;
  let dataSize = 0;
  try {
    for (;;) {
      const chunk = await reader.read();
      if (chunk.done) return seen;
      buffer += decoder.decode(chunk.value, {stream: true});
      if (buffer.length > 2_000_000) throw new Error("oversized stream buffer");
      let newline;
      while ((newline = buffer.indexOf("\n")) >= 0) {
        const line = buffer.slice(0, newline).replace(/\r$/, "");
        buffer = buffer.slice(newline + 1);
        if (!line) {
          if (eventName === "frame" && data.length) {
            let frame;
            try { frame = JSON.parse(data.join("\n")); } catch { frame = null; }
            if (display(frame) && !active) {
              live(true);
              status("Connected", "ready");
            }
            seen ||= active;
          }
          eventName = "";
          data = [];
          dataSize = 0;
        } else if (line.startsWith("event:")) eventName = line.slice(6).trim();
        else if (line.startsWith("data:")) {
          const payload = line.slice(5).replace(/^ /, "");
          dataSize += payload.length;
          if (dataSize > 1_000_000 || data.length >= 100) throw new Error("oversized frame");
          data.push(payload);
        }
      }
    }
  } finally {
    void reader.cancel().catch(() => {});
    reader.releaseLock();
  }
}
async function connect() {
  live(false);
  if (!auth) {
    status("Open the complete local link from Termcade.", "error");
    return;
  }
  let retry = 500;
  for (;;) {
    try {
      const response = await fetch("/api/frames", {
        headers: {"Authorization": auth, "Accept": "text/event-stream"},
        credentials: "omit", cache: "no-store", redirect: "error",
      });
      if (response.status === 401 || response.status === 403) {
        void response.body?.cancel();
        status("This link is no longer valid. Open a new link from Termcade.", "error");
        return;
      }
      if (!response.ok || !response.body) {
        void response.body?.cancel();
        throw new Error("stream unavailable");
      }
      if (await consume(response.body)) retry = 500;
    } catch {
      if (active) retry = 500;
    }
    live(false);
    status("Connection lost. Reconnecting…", "error");
    await delay(retry);
    retry = Math.min(5000, retry * 2);
  }
}
resize();
void connect();
