// What is being made, drawn from the decisions so far (c). The same drawing is used on the Mac, the board, the phone and the iPad.
const LOAVES = [
  `<ellipse cx="150" cy="172" rx="120" ry="12" opacity=".18"/><path d="M34 128C34 66 88 34 150 34s116 32 116 94c0 30-20 42-52 42H86c-32 0-52-12-52-42Z" fill="#d98a3d"/><path d="M52 118c4-44 48-66 98-66 30 0 58 8 76 24-26-8-60-10-92 0-36 11-62 24-82 42Z" fill="#f0b56a"/><g stroke="#8d4d17" stroke-width="7" stroke-linecap="round" fill="none"><path d="M96 78c10 10 14 24 14 40M142 66c10 12 14 28 14 46M188 72c10 10 14 24 14 40"/></g>`,
  `<ellipse cx="150" cy="180" rx="100" ry="11" opacity=".18"/><circle cx="150" cy="102" r="80" fill="#c9752c"/><circle cx="143" cy="92" r="64" fill="#e5a557"/><g stroke="#fff1d8" stroke-width="9" stroke-linecap="round" fill="none"><path d="M106 62c30 18 58 46 76 78M184 56c-30 20-62 50-80 84"/></g>`,
  `<ellipse cx="150" cy="176" rx="122" ry="11" opacity=".18"/><g stroke-linecap="round" fill="none"><path d="M52 150 210 40" stroke="#d98a3d" stroke-width="40"/><path d="M58 138 200 40" stroke="#f0b56a" stroke-width="13"/><path d="M94 160 254 66" stroke="#c9752c" stroke-width="40"/><path d="M102 148 244 64" stroke="#e5a557" stroke-width="13"/><path d="m120 132 12 20m22-40 12 20m22-40 12 20" stroke="#8d4d17" stroke-width="6"/></g>`];
const cycle = (c, k, n) => { c[k] = ((c[k] ?? 0) + 1) % n; };

window.JOBS = [
{ id: "shop", c: "coral", say: "Put Anna’s bakery online", title: "Anna’s Bakery, online", start: { head: 0, pic: 0 },
  end: ["You decided. They built it.", "A website, made the way you like it. In the app they work in a copy, and nothing is merged until you say so."],
  steps: [["Design the page", 0], ["Find the photos", 1], ["Add prices and orders", 2], ["Check it on a phone", 1], ["Write the opening post", 0]], guess: "I assumed: prices in dollars. Nothing goes online before you say so.",
  extra: "Add a page about Anna",
  make: [["nav", 0, ""], ["pic", 1, "Fresh photos"], ["head", 0, "How about this?"], ["list", 2, "Prices are in"]],
  ask: { who: 0, q: "How should it feel?", o: ["Warm", "Bold", "Quiet", "Night"], k: "look", re: "On it" },
  isle: { who: 2, q: "Should people order online?", o: ["Yes, let them", "No, just visit"], k: "order", re: "Done" },
  fact: ["When bakeries sell out", "Most sourdough is gone by ten.", "Theo’s notes"], hint: "Friendly and short, please",
  meet: [{ who: 1, say: "Most people will open this on a phone. I would put the opening hours first.", o: ["Hours first", "Bread first"], k: "hours", note: ["Opening hours come first", "Bread comes first"] }, { who: 2, say: "And one thing on the page could change every day, so people come back.", o: ["Today’s special", "Keep it simple"], k: "special", note: ["A special for every day", "No daily special"] }],
  phone: { who: 2, q: "A customer asks about delivery. Offer it?", o: ["Yes, nearby", "Pickup only"], k: "deliver" }, hold: ["Make the button bigger", "big", 0, "Bigger it is. Look now."],
  pad: { q: "Which picture wins?", k: "pic" }, edits: { head: ["head", 3], pic: ["pic", 3], list: ["round", 2], nav: ["logo", 2], btn: ["big", 2] },
  call: [["Move the picture to the left", "flip", 0, "Moved. It was quick."], ["After that, add a French version", "fr", 1, "I will do that next."], ["Are the prices right?", null, 2, "Yes. Seven, three and five dollars, as on Anna’s list."]],
  art(c, t) {
    const h = ["Warm bread from six", "Still hot. Come quick.", "Baked while you slept"][c.head];
    return `<div class="shop look${c.look ?? "x"} ${c.big ? "big" : ""} ${c.round ? "round" : ""} ${c.flip ? "flip" : ""}"><nav data-p="nav"><b>${c.logo ? "🥖 " : ""}${t("Anna’s Bakery")}</b>${c.fr ? `<span>EN / FR</span>` : ""}<span>${t("Bread")}</span><em data-p="btn">${t(c.order === 1 ? "Visit us" : "Order")}</em></nav><div class="words"><h5 data-p="head">${t(h)}</h5>${c.hours === 0 ? `<p>${t("Open today, 6 to 2")}</p>` : ""}${c.deliver === 0 ? `<p>${t("Free delivery nearby")}</p>` : ""}</div><svg data-p="pic" viewBox="0 0 300 200" aria-hidden="true">${LOAVES[c.pic]}</svg><ul data-p="list">${c.special === 0 ? `<li class="sp"><span>${t("Today: fig bread")}</span><b>$9</b></li>` : ""}<li><span>${t("Sourdough")}</span><b>$7</b></li><li><span>${t("Butter roll")}</span><b>$3</b></li><li><span>${t("Apple cake")}</span><b>$5</b></li></ul></div>`; } },

{ id: "mail", c: "blue", say: "Clear my inbox", title: "An empty inbox", start: { tone: 0 },
  end: ["You decided. The inbox is empty.", "In the app it works in your own Mail, in the background, while you do something else."],
  steps: [["Read everything", 1], ["Sort the newsletters", 2], ["Answer Ben", 0], ["File the rest", 1], ["Check nothing is missed", 2]], guess: "I assumed: nothing is sent or deleted before you say so.",
  extra: "Write down every open promise",
  make: [["r0", 1, "Eight mails"], ["r1", 2, "Newsletters"], ["r2", 1, ""], ["letter", 0, "Reply is started"]],
  ask: { who: 2, q: "Five newsletters you never open. What now?", o: ["Unsubscribe", "Archive them", "One digest a week"], k: "news", re: "On it" },
  isle: { who: 0, q: "Ben asks about lunch. Which day?", o: ["Friday", "Saturday", "Say no kindly"], k: "day", re: "Done" },
  fact: ["What needs you", "Only Ben and the bank. The rest can wait.", "Theo’s notes"], hint: "Never be stiff with my friends",
  meet: [{ who: 1, say: "The bank statement has one payment I can’t explain. Forty-nine dollars. Shall I flag it?", o: ["Flag it", "It’s fine"], k: "bank", note: ["Flag the $49 payment", "The $49 payment is fine"] }, { who: 0, say: "And your mum sent photos from Sunday. I could put them in the family album.", o: ["Save them", "Leave them"], k: "mum", note: ["Save Mum’s photos", "Leave Mum’s photos"] }],
  phone: { who: 0, q: "The reply to Ben is ready. Send it?", o: ["Send", "Keep as a draft"], k: "send" }, hold: ["Add that I’ll bring dessert", "dessert", 0, "Added. Ben will like that."],
  pad: { q: "Which one sounds like you?", k: "tone" }, edits: { letter: ["tone", 3], r0: ["star", 2], r1: ["star", 2], r2: ["star", 2], r3: ["star", 2] },
  call: [["Make the reply shorter", "short", 0, "Shorter. It is better now."], ["After that, do this every Friday", "weekly", 2, "I will set that up next."], ["Did I miss anything?", null, 1, "Only the bank statement. Everything else can wait."]],
  art(c, t) {
    const tag = (x) => (x ? `<em>${t(x)}</em>` : ""), rows = [["Ben", "Lunch this week?", tag(c.send === 0 ? "Sent" : c.day != null ? "Reply ready" : "")], ["Newsletters", "Shop news, travel tips and three more", tag(["Unsubscribed", "Archived", "Weekly digest"][c.news])], ["Bank", "Your statement", tag(["Flagged", "Checked"][c.bank])], ["Mum", "Photos from Sunday", tag(["In the album", "Kept"][c.mum])]];
    const body = [["So good to hear from you!", "Hello Ben, thank you for your message.", "Lunch! Yes!"][c.tone], ["Friday works. See you at noon.", "Saturday works. See you at noon.", "This week is full. Shall we try the next one?"][c.day] ?? "Which day do you like?", c.dessert ? "I’ll bring dessert." : ""];
    if (c.short) body.shift();
    return `<div class="mail"><div class="box">${c.clean ? `<h5 class="on">${t("Nothing left")}</h5>` : rows.map(([a, b, x], i) => `<div class="r ${c.star && i === 0 ? "star" : ""}" data-p="r${i > 2 ? 2 : i}"><b>${t(a)}</b><span>${t(b)}</span>${x}</div>`).join("")}${c.weekly ? `<p>${t("Again every Friday")}</p>` : ""}</div><div class="letter" data-p="letter"><b>${t("To Ben")}</b>${body.filter(Boolean).map((x) => `<p>${t(x)}</p>`).join("")}</div></div>`; } },

{ id: "table", c: "sun", say: "Find me a good laptop", title: "The right laptop", start: { bars: 0 },
  end: ["You decided. They read everything.", "In the app they read real pages, put the facts in one table and tell you what they could not check."],
  steps: [["Read the reviews", 1], ["Check today’s prices", 2], ["Build the table", 0], ["Find the catch", 1], ["Write one page", 0]], guess: "I assumed: new, for travel, prices in dollars. Nothing is bought.",
  extra: "Ask two shops for a better price",
  make: [["head", 0, ""], ["r0", 1, "Read 40 reviews"], ["r1", 2, "Prices from today"], ["r2", 0, ""], ["r3", 1, "Four are left"]],
  ask: { who: 2, q: "What matters most?", o: ["Price", "Battery", "Weight"], k: "key", re: "Sorted for you" },
  isle: { who: 1, q: "Is $1,200 the limit?", o: ["Yes, not a cent more", "I can stretch"], k: "limit", re: "Done" },
  fact: ["The catch", "Two of the four have one port only.", "Theo’s notes"], hint: "It has to fit my small bag",
  meet: [{ who: 1, say: "One shop has the Cedar used, almost three hundred dollars cheaper. Shall I count used ones?", o: ["Used is fine", "New only"], k: "used", note: ["Used ones count too", "Only new ones"] }, { who: 0, say: "I would add how easy each one is to repair. You keep your laptops for years.", o: ["Add repairs", "Skip it"], k: "fix", note: ["Show how easy repairs are", "Repairs don’t matter"] }],
  phone: { who: 0, q: "Share the table with Sam?", o: ["Share it", "Just for me"], k: "share" }, hold: ["Show the prices in euros", "eur", 2, "Euros now, at today’s rate."],
  pad: { q: "Numbers or bars?", k: "bars" }, edits: { r0: ["pin", 1, "Aster 14"], r1: ["pin", 1, "Birch 13"], r2: ["pin", 1, "Cedar 15"], r3: ["pin", 1, "Delta 13"], head: ["bars", 2] },
  call: [["Mark the lightest one", "light", 0, "Marked. It is the Delta."], ["After that, make a page I can print", "page", 1, "I will do that next."], ["Which one would you take?", null, 1, "The Cedar. It lasts longest, and it is under your limit."]],
  art(c, t) {
    let d = [["Aster 14", 1290, 18, 1.4, 5], ["Birch 13", 990, 14, 1.2, 8], ["Cedar 15", 1150, 21, 1.7, 9], ["Delta 13", 1390, 16, 1.0, 4]];
    if (c.key != null) d.sort((a, b) => [a[1] - b[1], b[2] - a[2], a[3] - b[3]][c.key]);
    const m = (p) => (c.eur ? `€${Math.round(p * 0.9).toLocaleString("en-US")}` : `$${p.toLocaleString("en-US")}`), cell = (s, v) => `<span>${s}<i style="--v:${v}"></i></span>`;
    return `<div class="tab ${c.bars ? "bars" : ""} ${c.fix === 0 ? "five" : ""}"><div class="r h" data-p="head"><span></span><span>${t("Price")}</span><span>${t("Battery")}</span><span>${t("Weight")}</span>${c.fix === 0 ? `<span>${t("Repairs")}</span>` : ""}</div>${d.map(([n, p, b, w, f], i) => `<div class="r ${c.limit === 0 && p > 1200 ? "out" : ""} ${c.pin === n ? "pin" : ""}" data-p="r${i}" data-n="${n}"><b>${n}${c.light && w === 1 ? `<em>${t("Lightest")}</em>` : ""}${c.used === 0 && n === "Cedar 15" ? `<em>${t("Used")} ${m(870)}</em>` : ""}</b>${cell(m(p), p / 1400)}${cell(`${b} h`, b / 21)}${cell(`${w} kg`, w / 1.7)}${c.fix === 0 ? cell(`${f}/10`, f / 10) : ""}</div>`).join("")}${c.page || c.share === 0 ? `<p>${[c.share === 0 && t("Shared with Sam"), c.page && t("Print page ready")].filter(Boolean).join(" · ")}</p>` : ""}</div>`; } },
];
window.cycle = cycle;
