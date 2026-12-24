/// What runs in a page, in a world of its own that the page cannot reach.
/// `facts` is the same as FACTS_OF in browser/colleo.patch: one safety check
/// judges both engines (tests/test_browser_webkit.py compares them).
let pageScript = ##"""
(() => {
  if (globalThis.colleo) return;
  const numbers = new WeakMap(), els = new Map();
  let next = 1;
  const cut = (v, n) => String(v || "").replace(/\s+/g, " ").trim().slice(0, n);
  const inside = (n) => n.shadowRoot ? n.shadowRoot.childNodes
    : n.tagName === "SLOT" && n.assignedNodes().length ? n.assignedNodes() : n.childNodes;
  const seen = (e) => !e.checkVisibility || e.checkVisibility({ visibilityProperty: true });
  const typed = (e) => /^(INPUT|TEXTAREA|SELECT)$/.test(e.tagName);
  const facts = (given) => {
  let el = given;
  if (!el) {
    el = document.activeElement;
    while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
    if (!el) return { tag: "" };
  }
  const cut = (v, n) => String(v || "").replace(/\s+/g, " ").trim().slice(0, n);
  const typed = (e) => /^(INPUT|TEXTAREA|SELECT)$/.test(e.tagName);
  const hit = typed(el) ? el : el.closest("button,a,summary,[role=button],[role=link],[role=menuitem]") || el;
  const tag = hit.tagName.toLowerCase();
  const type = tag === "input" || tag === "button" ? String(hit.type || "").toLowerCase() : tag;
  const dialog = el.closest("dialog,[role=dialog],[role=alertdialog],[aria-modal=true]");
  const form = hit.form || el.closest("form");
  const fields = form ? Array.from(form.elements).filter((f) => typed(f) && !/^(hidden|submit|button|image|reset)$/.test(f.type)) : [];
  const send = form && Array.from(form.elements).find((f) => /^(submit|image)$/.test(f.type));
  const words = (e) => cut(e.getAttribute("aria-label") || (e.tagName === "INPUT" ? e.value : e.innerText) || e.title || e.getAttribute("alt"), 120);
  return {
    tag, type, role: cut(hit.getAttribute("role"), 40),
    name: typed(hit) && !/^(submit|button|image|reset)$/.test(type) ? "" : words(hit),
    title: cut(hit.getAttribute("title"), 120), label: cut(hit.labels && hit.labels[0] && hit.labels[0].innerText, 120),
    placeholder: cut(hit.getAttribute("placeholder"), 120), id: cut(hit.id, 80), class: cut(hit.getAttribute("class"), 120),
    autocomplete: cut(hit.getAttribute("autocomplete"), 60), href: tag === "a" ? cut(hit.href, 500) : "",
    editable: !!hit.isContentEditable, inframe: tag === "iframe",
    dialog: dialog ? cut(dialog.innerText, 300) : "",
    form: form ? {
      method: String(form.getAttribute("method") || "").toLowerCase(), fields: fields.length,
      search: form.getAttribute("role") === "search" || !!form.closest("[role=search],search") || fields.some((f) => f.type === "search"),
      password: fields.some((f) => f.type === "password"), send: send ? words(send) : "",
      submits: /^(submit|image)$/.test(type),
    } : null,
  };
};

  function role(e) {
    const given = e.getAttribute("role");
    if (given && /^(button|link|checkbox|radio|switch|tab|menuitem|menuitemcheckbox|menuitemradio|option|textbox|searchbox|combobox|slider|spinbutton|treeitem)$/.test(given)) return given;
    switch (e.tagName) {
      case "A": return e.hasAttribute("href") ? "link" : "";
      case "BUTTON": case "SUMMARY": return "button";
      case "TEXTAREA": return "textbox";
      case "SELECT": return "combobox";
      case "INPUT": return { hidden: "", checkbox: "checkbox", radio: "radio", range: "slider", search: "searchbox",
        submit: "button", button: "button", reset: "button", image: "button", file: "file" }[e.type] ?? "textbox";
    }
    if (e.isContentEditable && !(e.parentElement && e.parentElement.isContentEditable)) return "textbox";
    if (e.hasAttribute("onclick") || (e.tabIndex >= 0 && e.hasAttribute("tabindex"))) return "clickable";
    return "";
  }
  function name(e) {
    const by = (e.getAttribute("aria-labelledby") || "").split(/\s+/).map((i) => i && e.getRootNode().getElementById?.(i)?.innerText).filter(Boolean).join(" ");
    const around = e.labels && e.labels[0];
    const label = around && (around.contains(e) ? Array.from(around.childNodes, (n) => n.nodeType === 3 ? n.data : n.contains(e) ? "" : n.innerText || "").join(" ").trim() : around.innerText);
    const picture = e.querySelector?.("img[alt],svg[aria-label]");
    return cut(by || e.getAttribute("aria-label") || label || (typed(e) ? (/^(submit|button|reset)$/.test(e.type) ? e.value : "") : e.isContentEditable ? "" : e.innerText)
      || e.getAttribute("alt") || e.title || e.placeholder || (picture && (picture.getAttribute("alt") || picture.getAttribute("aria-label"))) || "", 120);
  }
  function number(e) {
    let n = numbers.get(e);
    if (!n) { n = next++; numbers.set(e, n); els.set(n, new WeakRef(e)); }
    return n;
  }
  function line(e, r, prefix) {
    const more = [];
    if (e.type === "checkbox" || e.type === "radio") more.push("checked=" + e.checked);
    else if (e.hasAttribute("aria-checked")) more.push("checked=" + e.getAttribute("aria-checked"));
    if (e.getAttribute("aria-selected") === "true") more.push("selected");
    if (e.hasAttribute("aria-expanded")) more.push("expanded=" + e.getAttribute("aria-expanded"));
    if (e.disabled || e.getAttribute("aria-disabled") === "true") more.push("disabled");
    if (e.tagName === "INPUT" && r === "textbox" && e.type !== "text") more.push("type=" + e.type);
    more.push("ref=" + prefix + "e" + number(e));
    let out = `${r} ${JSON.stringify(name(e))} [${more.join(", ")}]`;
    if (e.tagName === "SELECT") {
      out += ": " + JSON.stringify(cut(e.selectedOptions[0]?.label, 60)) + " of " + Array.from(e.options).slice(0, 15).map((o) => cut(o.label, 40)).join(" | ") + (e.options.length > 15 ? " | ..." : "");
    } else if ((typed(e) || e.isContentEditable) && e.type !== "password" && !/^(checkbox|radio|submit|button|reset|image|file)$/.test(e.type)) {
      const v = cut(e.isContentEditable ? e.innerText : e.value, 200);
      if (v) out += ": " + JSON.stringify(v);
    }
    return out;
  }
  function look(prefix) {
    const lines = [];
    const walk = (n) => {
      if (n.nodeType !== 1 || lines.length >= 400 || /^(SCRIPT|STYLE|NOSCRIPT|TEMPLATE|HEAD)$/.test(n.tagName)) return;
      if (!seen(n) && getComputedStyle(n).display !== "contents") {
        // A styled box often hides the real one behind its label.
        if (!(n.type === "checkbox" || n.type === "radio") || !n.labels?.length || !seen(n.labels[0])) {
          if (getComputedStyle(n).display === "none") return;
        } else lines.push(line(n, n.type, prefix));
      } else {
        const r = role(n);
        if (r) lines.push(line(n, r, prefix));
      }
      for (const k of inside(n)) walk(k);
    };
    if (document.documentElement) walk(document.documentElement);
    return lines;
  }
  function text() {
    const all = document.body ? document.body.innerText : "";
    const parts = [all];
    const into = (n) => {
      for (const e of n.querySelectorAll("*")) if (e.shadowRoot && seen(e)) {
        for (const k of e.shadowRoot.children) if (!/^(STYLE|SCRIPT|LINK|TEMPLATE)$/.test(k.tagName)) parts.push(k.innerText || "");
        into(e.shadowRoot);
      }
    };
    into(document);
    return parts.join("\n").replace(/[ \t]+/g, " ").replace(/\n\s*\n\s*/g, "\n").trim();
  }
  const get = (n) => {
    const e = els.get(n)?.deref();
    if (!e || !e.isConnected) throw new Error("that element is gone. Look again");
    return e;
  };
  const tell = (e, ...types) => types.forEach((t) => e.dispatchEvent(new Event(t, { bubbles: true, composed: true })));
  function write(e, value) {
    e.focus({ preventScroll: true });
    if (e.isContentEditable) {
      const all = document.createRange();
      all.selectNodeContents(e);
      getSelection().removeAllRanges();
      getSelection().addRange(all);
      value ? document.execCommand("insertText", false, value) : document.execCommand("delete");
      return;
    }
    if (!/^(INPUT|TEXTAREA)$/.test(e.tagName)) throw new Error("nothing can be written there");
    if (e.disabled || e.readOnly) throw new Error("that field is locked");
    // The page's own setter is bypassed, or frameworks do not notice the change.
    Object.getOwnPropertyDescriptor(e.tagName === "INPUT" ? HTMLInputElement.prototype : HTMLTextAreaElement.prototype, "value").set.call(e, value);
    e.dispatchEvent(new InputEvent("input", { bubbles: true, composed: true, inputType: "insertText", data: value }));
    tell(e, "change");
    if (e.value !== value) throw new Error("the field did not accept that text" + (e.type === "date" ? " (a date is written 2027-01-31)" : ""));
  }
  function click(e) {
    if (e.disabled || e.getAttribute("aria-disabled") === "true") throw new Error("that control is disabled");
    e.scrollIntoView({ block: "center", inline: "nearest", behavior: "instant" });
    const box = Array.from(e.getClientRects()).find((r) => r.width && r.height) || e.getBoundingClientRect();
    const x = box.x + box.width / 2, y = box.y + box.height / 2;
    let top = document.elementFromPoint(x, y);
    while (top?.shadowRoot?.elementFromPoint(x, y) && top.shadowRoot.elementFromPoint(x, y) !== top) top = top.shadowRoot.elementFromPoint(x, y);
    const near = (a, b) => { for (let n = a; n; n = n.parentNode || n.host) if (n === b) return true; return false; };
    if (top && box.width && !near(top, e) && !near(e, top) && !Array.from(e.labels || []).some((l) => near(top, l))) {
      throw new Error("something lies over it: " + cut(top.innerText || top.getAttribute("aria-label") || top.tagName, 100));
    }
    const at = { bubbles: true, cancelable: true, composed: true, view: window, clientX: x, clientY: y, button: 0, detail: 1 };
    e.dispatchEvent(new PointerEvent("pointerdown", { ...at, buttons: 1, isPrimary: true, pointerType: "mouse" }));
    if (e.dispatchEvent(new MouseEvent("mousedown", { ...at, buttons: 1 }))) e.focus({ preventScroll: true });
    e.dispatchEvent(new PointerEvent("pointerup", { ...at, isPrimary: true, pointerType: "mouse" }));
    e.dispatchEvent(new MouseEvent("mouseup", at));
    e.click();
  }
  function check(e, want) {
    const now = () => "checked" in e ? e.checked : e.getAttribute("aria-checked") === "true";
    if (now() !== want) e.click();
    if (now() !== want) throw new Error("it did not change");
  }
  function choose(e, wanted) {
    if (e.tagName !== "SELECT") throw new Error("that is not a list. Click it instead");
    const all = Array.from(e.options), w = cut(wanted, 200).toLowerCase();
    const o = all.find((o) => cut(o.label, 200).toLowerCase() === w) || all.find((o) => o.value.toLowerCase() === w);
    if (!o || o.disabled) throw new Error("no such option. There are: " + all.slice(0, 30).map((o) => cut(o.label, 40)).join(" | "));
    e.focus({ preventScroll: true });
    o.selected = true;
    tell(e, "input", "change");
  }
  function press(keys) {
    const parts = keys.split("+"), last = parts.pop();
    const mods = parts.map((p) => p.toLowerCase());
    const has = (...m) => mods.some((x) => m.includes(x));
    const key = { return: "Enter", enter: "Enter", esc: "Escape", escape: "Escape", space: " ", tab: "Tab", backspace: "Backspace", delete: "Delete",
      up: "ArrowUp", down: "ArrowDown", left: "ArrowLeft", right: "ArrowRight", pageup: "PageUp", pagedown: "PageDown", home: "Home", end: "End" }[last.toLowerCase()] || last;
    let e = document.activeElement || document.body;
    while (e.shadowRoot?.activeElement) e = e.shadowRoot.activeElement;
    const code = { " ": "Space" }[key] || (/^[a-z]$/i.test(key) ? "Key" + key.toUpperCase() : /^\d$/.test(key) ? "Digit" + key : key);
    const legacy = { Enter: 13, Escape: 27, " ": 32, Tab: 9, Backspace: 8, Delete: 46, ArrowUp: 38, ArrowDown: 40, ArrowLeft: 37, ArrowRight: 39, PageUp: 33, PageDown: 34, End: 35, Home: 36 }[key] || key.toUpperCase().charCodeAt(0);
    const o = { key, code, keyCode: legacy, which: legacy, bubbles: true, cancelable: true, composed: true,
      shiftKey: has("shift"), altKey: has("alt", "option"), ctrlKey: has("control", "ctrl"), metaKey: has("cmd", "command", "meta") };
    let go = e.dispatchEvent(new KeyboardEvent("keydown", o));
    if (go && (key.length === 1 || key === "Enter")) go = e.dispatchEvent(new KeyboardEvent("keypress", o));
    if (go) act();
    (e.isConnected ? e : document.body).dispatchEvent(new KeyboardEvent("keyup", o));

    function act() {
      const box = /^(TEXTAREA)$/.test(e.tagName) || (e.tagName === "INPUT" && !/^(checkbox|radio|submit|button|reset|image|file)$/.test(e.type));
      if (o.metaKey || o.ctrlKey || o.altKey) {
        if (key.toLowerCase() === "a" && !o.altKey) box ? e.select() : getSelection().selectAllChildren(e.isContentEditable ? e : document.body);
        return;
      }
      const insert = (t) => document.execCommand("insertText", false, t);
      if (key === "Enter") {
        if (e.tagName === "TEXTAREA") return insert("\n");
        if (e.isContentEditable) return document.execCommand("insertParagraph");
        if (box || /^(checkbox|radio)$/.test(e.type) || e.tagName === "SELECT") {
          if (!e.form) return;
          const send = Array.from(e.form.elements).find((f) => /^(submit|image)$/.test(f.type));
          if (send) return send.disabled ? undefined : send.click();
          if (Array.from(e.form.elements).filter((f) => f.tagName === "INPUT" && f.type !== "hidden").length === 1) e.form.requestSubmit();
          return;
        }
        if (e !== document.body) e.click();
      } else if (key === " ") {
        if (box || e.isContentEditable) return insert(" ");
        e === document.body ? scrollBy(0, innerHeight * 0.9) : e.click();
      } else if (key === "Tab") {
        const all = Array.from(document.querySelectorAll("a[href],button,input,select,textarea,[tabindex],[contenteditable]")).filter((x) => x.tabIndex >= 0 && !x.disabled && x.type !== "hidden" && seen(x));
        const i = all.indexOf(e);
        (all[(i + (o.shiftKey ? -1 : 1) + all.length) % all.length] || e).focus();
      } else if (key === "Backspace" || key === "Delete") document.execCommand(key === "Delete" ? "forwardDelete" : "delete");
      else if (key === "Escape") document.querySelector("dialog[open]:modal")?.close();
      else if (e.tagName === "SELECT" && /^Arrow(Up|Down)$/.test(key)) {
        const to = e.selectedIndex + (key === "ArrowDown" ? 1 : -1);
        if (to >= 0 && to < e.options.length) { e.selectedIndex = to; tell(e, "input", "change"); }
      } else if (box || e.isContentEditable) { if (key.length === 1) insert(key); }
      else {
        const far = { PageDown: innerHeight * 0.9, PageUp: -innerHeight * 0.9, End: 1e7, Home: -1e7, ArrowDown: 40, ArrowUp: -40 }[key];
        if (far) scrollBy({ top: far, behavior: "instant" });
      }
    }
  }
  function scroll(by) {
    const middle = document.elementFromPoint(innerWidth / 2, innerHeight / 2);
    const root = document.scrollingElement || document.documentElement;
    let e = root;
    if (root.scrollHeight <= root.clientHeight + 4) { // the page itself does not scroll, a part of it does
      for (let n = middle; n && n !== root; n = n.parentElement) if (n.scrollHeight > n.clientHeight + 4 && /auto|scroll/.test(getComputedStyle(n).overflowY)) { e = n; break; }
    }
    e.scrollBy({ top: by, behavior: "instant" });
    return `${Math.round(e.scrollTop)} of ${Math.max(0, e.scrollHeight - e.clientHeight)} pixels down`;
  }
  globalThis.colleo = {
    look, text, scroll, press,
    size: () => [innerWidth, innerHeight],
    facts: (n) => facts(n ? get(n) : null),
    act: (what, n, value) => { const e = get(n); ({ click, fill: write, select: choose, check: (x) => check(x, true), uncheck: (x) => check(x, false) })[what](e, value); },
  };
})();
"""##
