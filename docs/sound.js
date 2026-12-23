// Every sound is made here, so there is nothing to download. Off with one click, and remembered.
window.Sound = (() => {
  let ctx, on = localStorage.getItem("colleo-sound") !== "off", voice = null;
  const go = () => { if (!on) return null; ctx ??= new AudioContext(); if (ctx.state === "suspended") ctx.resume(); return ctx; };
  const tone = (f, at = 0, len = 0.16, vol = 0.12, to = f, type = "sine") => { const c = go(); if (!c) return; const o = c.createOscillator(), g = c.createGain(), t = c.currentTime + at; o.type = type; o.frequency.setValueAtTime(f, t); o.frequency.exponentialRampToValueAtTime(to, t + len); g.gain.setValueAtTime(0.0001, t); g.gain.exponentialRampToValueAtTime(vol, t + 0.008); g.gain.exponentialRampToValueAtTime(0.0001, t + len); o.connect(g).connect(c.destination); o.start(t); o.stop(t + len + 0.02); };
  const noise = (len, vol, from, to, at = 0) => { const c = go(); if (!c) return; const b = c.createBuffer(1, c.sampleRate * len, c.sampleRate), d = b.getChannelData(0); for (let i = 0; i < d.length; i++) d[i] = Math.random() * 2 - 1; const s = c.createBufferSource(), f = c.createBiquadFilter(), g = c.createGain(), t = c.currentTime + at; s.buffer = b; f.type = "bandpass"; f.Q.value = 0.9; f.frequency.setValueAtTime(from, t); f.frequency.exponentialRampToValueAtTime(to, t + len); g.gain.setValueAtTime(0.0001, t); g.gain.linearRampToValueAtTime(vol, t + len * 0.3); g.gain.linearRampToValueAtTime(0.0001, t + len); s.connect(f).connect(g).connect(c.destination); s.start(t); };
  const each = [420, 340, 520];
  return {
    get on() { return on; }, set on(v) { on = v; localStorage.setItem("colleo-sound", v ? "on" : "off"); if (!v) speechSynthesis?.cancel(); },
    land: (i = 0) => tone(each[i] * 1.5, 0, 0.11, 0.07, each[i]), key: () => noise(0.018, 0.05, 2600, 1800), press: () => tone(700, 0, 0.06, 0.07, 480),
    whoosh: () => noise(0.55, 0.16, 300, 2400), paper: () => noise(0.16, 0.12, 5200, 2600), pen: () => noise(0.05, 0.03, 4200, 3600),
    ask: () => [660, 880].forEach((f, i) => tone(f, i * 0.11, 0.3, 0.08)), yes: () => [523, 784].forEach((f, i) => tone(f, i * 0.07, 0.22, 0.08)),
    buzz: () => [0, 0.16].forEach((a) => tone(150, a, 0.1, 0.16, 140, "triangle")), dial: () => [392, 523, 659].forEach((f, i) => tone(f, i * 0.13, 0.26, 0.08)), hang: () => [523, 392, 294].forEach((f, i) => tone(f, i * 0.12, 0.24, 0.08)),
    done: () => [523, 659, 784, 1047, 1319].forEach((f, i) => tone(f, i * 0.09, 0.7, 0.08)),
    hush: () => { try { speechSynthesis.cancel(); } catch {} },
    /** Say it with the computer's own voice. Calls end() once: at the end, or straight away when there is no voice. */
    say(text, lang, i, end) {
      if (!on || !("speechSynthesis" in window)) return false;
      const all = speechSynthesis.getVoices().filter((v) => v.localService && ({ "zh-Hant": /zh[-_](TW|Hant)/i, "zh-Hans": /zh[-_](CN|Hans)/i, en: /^en[-_](US|GB)/i }[lang] || new RegExp(`^${lang.split("-")[0]}\\b|^${lang.split("-")[0]}[-_]`, "i")).test(v.lang));
      if (!all.length) return false;
      const good = all.filter((v) => /premium|enhanced|samantha|daniel|karen|meijia|美佳|google/i.test(v.name)), pool = good.length ? good : all;
      const u = new SpeechSynthesisUtterance(text); voice = u; u.voice = pool[i % pool.length]; u.lang = u.voice.lang; u.pitch = [1.12, 0.86, 1.28][i]; u.rate = 1.08; u.onend = u.onerror = () => voice === u && end(); speechSynthesis.speak(u); return true;
    } };
})();
