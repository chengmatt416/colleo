// What websites keep in a browser besides cookies, read or written on a page
// of their own address (bridge.py). Both engines run this same text.
({
  async dump() {
    const out = { local: {}, dbs: [] };
    try { for (let i = 0; i < localStorage.length; i++) { const k = localStorage.key(i); out.local[k] = localStorage.getItem(k); } } catch {}
    const done = (r) => new Promise((ok, no) => { r.onsuccess = () => ok(r.result); r.onerror = r.onblocked = () => no(r.error); });
    // Dates and bytes survive as marked values; a key that cannot leave its browser drops its database.
    const pack = (v, deep = 0) => {
      if (v === null || ["string", "boolean"].includes(typeof v) || (typeof v === "number" && isFinite(v))) return v;
      if (deep > 40) throw 0;
      if (v === undefined) return { $: "u" };
      if (typeof v === "number") return { $: "n", v: String(v) };
      if (typeof v === "bigint") return { $: "i", v: String(v) };
      if (v instanceof Date) return { $: "d", v: v.getTime() };
      if (v instanceof ArrayBuffer || v instanceof Uint8Array) {
        const b = new Uint8Array(v); let s = ""; for (const x of b) s += String.fromCharCode(x);
        return { $: v instanceof ArrayBuffer ? "a" : "b", v: btoa(s) };
      }
      if (Array.isArray(v)) return v.map((x) => pack(x, deep + 1));
      if (v instanceof Map) return { $: "m", v: [...v].map((x) => pack(x, deep + 1)) };
      if (v instanceof Set) return { $: "s", v: [...v].map((x) => pack(x, deep + 1)) };
      if (Object.getPrototypeOf(v) !== Object.prototype) throw 0;
      const o = {}; for (const k of Object.keys(v)) o[k] = pack(v[k], deep + 1);
      return "$" in o ? { $: "o", v: o } : o;
    };
    let room = 4e6;
    for (const { name } of (await indexedDB.databases?.().catch(() => [])) || []) {
      let db;
      try {
        db = await done(indexedDB.open(name));
        const stores = [];
        for (const s of db.objectStoreNames) {
          const st = db.transaction(s).objectStore(s);
          const [keys, values] = await Promise.all([done(st.getAllKeys(null, 5000)), done(st.getAll(null, 5000))]);
          if (keys.length >= 5000) throw 0; // a cache, not a sign-in
          const rows = keys.map((k, i) => [pack(k), pack(values[i])]);
          stores.push({ name: s, path: st.keyPath, auto: st.autoIncrement, rows,
            indexes: Array.from(st.indexNames, (i) => { const x = st.index(i); return [i, x.keyPath, x.unique, x.multiEntry]; }) });
        }
        const one = { name, version: db.version, stores };
        room -= JSON.stringify(one).length;
        if (room < 0) break;
        out.dbs.push(one);
      } catch {} finally { db?.close(); }
    }
    return out;
  },
  async load(from) {
    try {
      for (const k of Object.keys(localStorage)) if (!(k in from.local)) localStorage.removeItem(k);
      for (const [k, v] of Object.entries(from.local)) localStorage.setItem(k, v);
    } catch {}
    const bytes = (v) => Uint8Array.from(atob(v), (c) => c.charCodeAt(0));
    const open = (v) => {
      if (v === null || typeof v !== "object") return v;
      if (Array.isArray(v)) return v.map(open);
      if ("$" in v) switch (v.$) {
        case "u": return undefined; case "n": return Number(v.v); case "i": return BigInt(v.v); case "d": return new Date(v.v);
        case "a": return bytes(v.v).buffer; case "b": return bytes(v.v); case "m": return new Map(v.v.map(open)); case "s": return new Set(v.v.map(open));
      }
      return Object.fromEntries(Object.entries("$" in v ? v.v : v).map(([k, x]) => [k, open(x)]));
    };
    for (const d of from.dbs) await new Promise((ok) => {
      const gone = indexedDB.deleteDatabase(d.name);
      gone.onerror = gone.onblocked = () => ok();
      gone.onsuccess = () => {
        const r = indexedDB.open(d.name, d.version);
        r.onerror = r.onblocked = () => ok();
        r.onupgradeneeded = () => {
          for (const s of d.stores) {
            const st = r.result.createObjectStore(s.name, { keyPath: s.path, autoIncrement: s.auto });
            for (const [n, path, unique, multiEntry] of s.indexes) st.createIndex(n, path, { unique, multiEntry });
            for (const [k, v] of s.rows) s.path === null ? st.put(open(v), open(k)) : st.put(open(v));
          }
        };
        r.onsuccess = () => { r.result.close(); ok(); };
      };
    });
    return true;
  },
})
