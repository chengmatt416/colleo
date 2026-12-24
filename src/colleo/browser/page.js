// What the user or a helper did on a page, read in one browser and put back
// in the other (move.py). Runs in every frame. Passwords, card numbers and
// chosen files are never read.
({
  fields() {
    const out = [];
    const walk = (root) => {
      for (const e of root.querySelectorAll("*")) {
        if (e.shadowRoot) walk(e.shadowRoot);
        if (/^(INPUT|TEXTAREA|SELECT)$/.test(e.tagName) || (e.isContentEditable && !e.parentElement?.isContentEditable)) out.push(e);
      }
    };
    walk(document);
    return out;
  },
  scrolled() {
    return [...document.querySelectorAll("*")].filter((e) => (e.scrollTop || e.scrollLeft) && e !== document.scrollingElement);
  },
  path(e) {
    const p = [];
    for (; e && e !== document.documentElement; e = e.parentElement) p.unshift([...(e.parentElement?.children || [])].indexOf(e));
    return p;
  },
  find(p) { let e = document.documentElement; for (const i of p) e = e?.children[i]; return e; },
  secret(e) { return /^(password|file|hidden)$/.test(e.type) || /password|cc-|one-time/.test(e.autocomplete || ""); },
  read() {
    const own = (s) => { const o = {}; try { for (let i = 0; i < s.length; i++) o[s.key(i)] = s.getItem(s.key(i)); } catch {} return o; };
    let left = 0;
    const fields = this.fields().map((e) => {
      if (this.secret(e)) { if (e.type !== "hidden" && e.value) left++; return null; }
      if (e.tagName === "SELECT") return e.multiple || e.selectedIndex > 0 ? { on: [...e.options].map((o) => o.selected) } : null;
      if (e.type === "checkbox" || e.type === "radio") return e.checked === e.defaultChecked ? null : { checked: e.checked };
      if (!("value" in e)) return { html: e.innerHTML.slice(0, 200000) };
      return e.value === e.defaultValue ? null : { value: e.value };
    });
    let session = {}; try { session = own(sessionStorage); } catch {}
    const focus = this.fields().indexOf(document.activeElement);
    const video = [...document.querySelectorAll("video,audio")].map((v) => v.currentTime || 0);
    return { url: location.href, origin: location.origin, session, fields, focus, left, video, x: scrollX, y: scrollY,
      inner: this.scrolled().slice(0, 50).map((e) => [this.path(e), e.scrollLeft, e.scrollTop]) };
  },
  write(s) {
    const all = this.fields();
    let done = 0;
    if (all.length === s.fields.length) s.fields.forEach((f, i) => {
      const e = all[i];
      if (!f || this.secret(e)) return;
      if (f.on) [...e.options].forEach((o, n) => { o.selected = !!f.on[n]; });
      else if ("checked" in f) { if (e.checked !== f.checked) e.click(); done++; return; }
      else if ("html" in f) e.innerHTML = f.html;
      else {
        const kind = e.tagName === "TEXTAREA" ? HTMLTextAreaElement : HTMLInputElement;
        Object.getOwnPropertyDescriptor(kind.prototype, "value").set.call(e, f.value); // frameworks listen behind it
      }
      e.dispatchEvent(new Event("input", { bubbles: true }));
      e.dispatchEvent(new Event("change", { bubbles: true }));
      done++;
    });
    for (const [p, x, y] of s.inner) this.find(p)?.scrollTo?.({ left: x, top: y, behavior: "instant" });
    [...document.querySelectorAll("video,audio")].forEach((v, i) => { if (s.video[i]) try { v.currentTime = s.video[i]; } catch {} });
    if (s.focus >= 0 && all.length === s.fields.length) all[s.focus]?.focus({ preventScroll: true });
    scrollTo({ left: s.x, top: s.y, behavior: "instant" });
    return { done, wanted: s.fields.filter(Boolean).length };
  },
})
