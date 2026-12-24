"use strict";
// Icons in the manner of the Mac app's, drawn for Colleo: the same names, sizes and weights as the Swift code uses.
// A shape is measured in hundredths of the font size, around its middle: [width, height, parts].
// A part is ["fill" | "line" | "cut", path, how much thinner or thicker a line than the weight says].

const WEIGHTS = { regular: 8.4, medium: 10, semibold: 12, bold: 14, heavy: 16 };
const circle = (x, y, r) => `M${x - r} ${y}a${r} ${r} 0 1 0 ${2 * r} 0a${r} ${r} 0 1 0 ${-2 * r} 0Z`;
const box = (x, y, w, t, r) => `M${x + r} ${y}h${w - 2 * r}a${r} ${r} 0 0 1 ${r} ${r}v${t - 2 * r}a${r} ${r} 0 0 1 ${-r} ${r}h${2 * r - w}a${r} ${r} 0 0 1 ${-r} ${-r}v${2 * r - t}a${r} ${r} 0 0 1 ${r} ${-r}Z`;
const TICK = "M-24 3L-8 21L24-22", SHIELD = "M0-62C14-51 29-46 45-45Q50-44 50-39V-6C50 28 30 49 0 62C-30 49-50 28-50-6V-39Q-50-44-45-45C-29-46-14-51 0-62Z";
const HANDSET = "M-31-46C-25-51-20-49-16-43L-7-29C-4-24-5-20-9-16L-14-11C-17-8-16-5-14-1C-8 9 1 18 11 24C15 26 18 26 21 23L26 18C30 14 34 13 39 17L51 26C56 30 57 35 53 40C45 51 33 55 20 50C-10 39-39 10-49-18C-54-30-45-39-31-46Z";
const LOCK = [["fill", box(-32, -8, 64, 52, 11)], ["line", "M-20-10V-24C-20-52 20-52 20-24V-10", 1.1]];
const PERSON = (x, y, k) => circle(x, y - 24 * k, 17 * k) + `M${x - 33 * k} ${y + 29 * k}C${x - 33 * k} ${y - 8 * k} ${x + 33 * k} ${y - 8 * k} ${x + 33 * k} ${y + 29 * k}Q${x + 33 * k} ${y + 36 * k} ${x + 25 * k} ${y + 36 * k}H${x - 25 * k}Q${x - 33 * k} ${y + 36 * k} ${x - 33 * k} ${y + 29 * k}Z`;
const BUBBLE = "M-34-46H34Q52-46 52-28V12Q52 30 34 30H-4L-24 48Q-28 51-28 45V30H-34Q-52 30-52 12V-28Q-52-46-34-46Z";
const FINGERS = "M-24 6V-38C-24-49-8-49-8-38V-46C-8-58 8-58 8-46V-40C8-51 24-51 24-40V-28C24-38 39-38 39-28V14C39 42 22 60-2 60C-22 60-31 50-38 36L-55 6C-60-5-47-12-39-4L-30 8Q-24 14-24 6Z";
const POINTER = "M-28-52L-28 34L-9 17L3 45Q6 50 12 48L17 46Q22 43 20 38L8 11L34 9Z";

const SYMBOLS = {
  checkmark: [92, 88, [["line", "M-36 6L-12 34L36-34", 1.02]]],
  xmark: [84, 84, [["line", "M-33-33L33 33M33-33L-33 33"]]],
  plus: [92, 92, [["line", "M0-40V40M-40 0H40"]]],
  "chevron.right": [58, 92, [["line", "M-17-37L18 0L-17 37"]]], "chevron.left": [58, 92, [["line", "M17-37L-18 0L17 37"]]],
  "chevron.down": [96, 60, [["line", "M-38-17L0 19L38-17"]]], "chevron.up": [96, 60, [["line", "M-38 17L0-19L38 17"]]],
  "chevron.up.chevron.down": [66, 104, [["line", "M-23-20L0-42L23-20M-23 20L0 42L23 20"]]],
  "arrow.right": [104, 84, [["line", "M-45 0H43M12-32L44 0L12 32"]]], "arrow.up": [84, 104, [["line", "M0 45V-43M-32-12L0-44L32-12"]]],
  "arrow.counterclockwise": [104, 112, [["line", "M-33-26A43 43 0 1 1-42 14M-34-52V-24H-6"]]],
  "arrow.up.right.square": [108, 108, [["line", box(-46, -46, 92, 92, 17) + "M-16 17L17-16M-9-18H18V9", .92]]],
  "arrow.up.left.and.arrow.down.right": [100, 100, [["line", "M-42-14V-42H-14M-40-40L-9-9M42 14V42H14M40 40L9 9"]]],
  circle: [118, 118, [["line", circle(0, 0, 52)]]],
  "checkmark.circle.fill": [118, 118, [["fill", circle(0, 0, 58)], ["cut", TICK, 1.08]]],
  "xmark.circle.fill": [118, 118, [["fill", circle(0, 0, 58)], ["cut", "M-18-18L18 18M18-18L-18 18"]]],
  "minus.circle": [118, 118, [["line", circle(0, 0, 52) + "M-24 0H24"]]], "xmark.circle": [118, 118, [["line", circle(0, 0, 52) + "M-18-18L18 18M18-18L-18 18"]]],
  "info.circle": [118, 118, [["line", circle(0, 0, 52) + "M-9-7H1V25M-12 26H14", .95], ["fill", circle(-1, -26, 7.5)]]],
  "exclamationmark.circle.fill": [118, 118, [["fill", circle(0, 0, 58)], ["cut", "M0-28V5M0 26.500V27", 1.15]]],
  "exclamationmark.triangle.fill": [124, 112, [["fill", "M-9-49Q0-60 9-49L57 38Q62 51 48 53H-48Q-62 51-57 38Z"], ["cut", "M0-20V13M0 34V34.500", 1.1]]],
  "triangle.fill": [120, 108, [["fill", "M-8-47Q0-58 8-47L55 38Q60 50 47 51H-47Q-60 50-55 38Z"]]],
  "arrowtriangle.right.fill": [84, 84, [["fill", "M-29-32Q-29-42-19-37L36-6Q43 0 36 6L-19 37Q-29 42-29 32Z"]]],
  "play.fill": [90, 92, [["fill", "M-34-37Q-34-48-23-43L39-7Q46 0 39 7L-23 43Q-34 48-34 37Z"]]],
  "pause.fill": [80, 86, [["fill", box(-31, -39, 21, 78, 6) + box(10, -39, 21, 78, 6)]]],
  "stop.fill": [84, 84, [["fill", box(-36, -36, 72, 72, 13)]]],
  "play.circle.fill": [118, 118, [["fill", circle(0, 0, 58)], ["cutfill", "M-16-22Q-16-29-9-26L25-5Q31 0 25 5L-9 26Q-16 29-16 22Z"]]],
  mic: [82, 122, [["line", box(-16, -54, 32, 68, 16) + "M-33-4C-33 40 33 40 33-4M0 30V52M-19 53H19", .92]]],
  "mic.fill": [82, 122, [["fill", box(-20, -58, 40, 76, 20)], ["line", "M-33-4C-33 40 33 40 33-4M0 30V52M-19 53H19", .92]]],
  "mic.slash.fill": [104, 122, [["fill", box(-20, -58, 40, 76, 20)], ["line", "M-33-4C-33 40 33 40 33-4M0 30V52M-19 53H19", .92], ["cut", "M-39-43L47 43", 1.2], ["line", "M-44-38L42 48", .95]]],
  magnifyingglass: [106, 106, [["line", circle(-9, -9, 34) + "M17 17L43 43"]]],
  "slider.horizontal.3": [120, 100, [["line", "M-52-32H-33M-9-32H52M-52 0H9M33 0H52M-52 32H-33M-9 32H52" + circle(-21, -32, 11.5) + circle(21, 0, 11.5) + circle(-21, 32, 11.5), .9]]],
  sparkles: [116, 126, [["line", "M-10-26C-6 4-2 10 27 15C-2 20-6 27-10 57C-14 27-18 20-47 15C-18 10-14 4-10-26Z", .85], ["fill", "M30-58C32-43 35-40 50-37C35-34 32-31 30-16C28-31 25-34 10-37C25-40 28-43 30-58ZM-29-56C-28-46-26-44-16-42C-26-40-28-38-29-28C-30-38-32-40-42-42C-32-44-30-46-29-56Z"]]],
  shield: [108, 130, [["line", SHIELD]]],
  "checkmark.shield.fill": [108, 130, [["fill", SHIELD], ["cut", "M-22 2L-7 19L22-21", 1.05]]],
  "lock.shield.fill": [108, 130, [["fill", SHIELD], ["cutfill", box(-19, -6, 38, 31, 6)], ["cut", "M-11-7V-15C-11-31 11-31 11-15V-7", .62]]],
  "lock.fill": [74, 100, LOCK],
  "person.2": [146, 108, [["line", circle(-22, -22, 18) + "M-56 34C-56 0 12 0 12 34Q12 38 8 38H-52Q-56 38-56 34Z" + circle(33, -17, 15) + "M27 9C46 6 62 16 62 34Q62 38 58 38H28", .88]]],
  "person.3.fill": [172, 96, [["fill", PERSON(-48, 6, .82) + PERSON(48, 6, .82)], ["cut", PERSON(0, 4, 1.02), 1.5], ["fill", PERSON(0, 4, 1.02)]]],
  "ipad.and.iphone": [146, 116, [["line", "M22-22V-37Q22-49 10-49H-48Q-60-49-60-37V37Q-60 49-48 49H8", .9], ["line", box(20, -14, 42, 66, 9) + "M37 42H45M-27 39H-7", .8]]],
  ipad: [100, 120, [["line", box(-40, -53, 80, 106, 13) + "M-12 42H12", .9]]], "ipad.landscape": [128, 100, [["line", box(-57, -40, 114, 80, 13) + "M-12 30H12", .9]]],
  iphone: [80, 120, [["line", box(-30, -55, 60, 110, 13) + "M-9 44H9", .92]]],
  globe: [118, 118, [["line", circle(0, 0, 52) + "M0-52C-34-30-34 30 0 52M0-52C34-30 34 30 0 52M0-52V52M-52 0H52M-44-26C-20-15 20-15 44-26M-44 26C-20 15 20 15 44 26", .78]]],
  brain: [128, 116, [["line", "M0-36C-4-54-32-55-35-36C-52-37-60-16-48-4C-60 9-50 30-34 29C-30 49-4 50 0 32ZM0-36C4-54 32-55 35-36C52-37 60-16 48-4C60 9 50 30 34 29C30 49 4 50 0 32ZM-35-36C-33-27-27-22-18-22M-48-4C-38 3-29 2-23-6M-34 29C-35 19-29 13-20 13M35-36C33-27 27-22 18-22M48-4C38 3 29 2 23-6M34 29C35 19 29 13 20 13", .82]]],
  "display.2": [150, 112, [["line", "M34-28V-34Q34-46 22-46H-56Q-68-46-68-34V13Q-68 25-56 25H-8M-36 48H-8M-20 27V46", .85], ["line", box(-2, -20, 70, 48, 9) + "M33 30V47M18 48H48", .85]]],
  desktopcomputer: [124, 112, [["line", box(-54, -49, 108, 76, 12) + "M-53 8H53M-17 48H17M-11 28L-14 47M11 28L14 47", .88]]],
  display: [124, 112, [["line", box(-54, -47, 108, 74, 12) + "M-20 47H20M0 28V46", .88]]],
  command: [110, 110, [["line", "M-17-17H17V17H-17ZM-17-17H-31A15.500 15.500 0 1 1-17-32ZM17-17V-32A15.500 15.500 0 1 1 32-17ZM17 17H32A15.500 15.500 0 1 1 17 32ZM-17 17V32A15.500 15.500 0 1 1-32 17Z", .92]]],
  "hand.tap.fill": [112, 134, [["fill", "M-14 52C-22 46-38 28-43 20C-49 9-38 2-30 9L-20 18V-24C-20-37-2-37-2-24V-2L30 5Q43 9 42 22L37 48Q34 63 20 63H6Q-6 63-14 52Z"], ["line", "M-36-14C-49-37-31-60-10-60C12-60 28-38 15-15", .85]]],
  "hand.raised.fill": [116, 128, [["fill", FINGERS]]],
  "rectangle.dashed.badge.record": [134, 116, [["line", "M-57-20V-31Q-57-45-43-45H-34M-17-45H9M26-45H33Q47-45 47-31V-22M-57-4V10M-57 24Q-57 38-43 38H-34M-17 38H2", .92], ["fill", circle(34, 22, 26)], ["cut", circle(34, 22, 17), .42]]],
  "eye.slash.fill": [136, 104, [["fill", "M0-38C32-38 54-16 61-3Q62 0 61 3C54 16 32 38 0 38C-32 38-54 16-61 3Q-62 0-61-3C-54-16-32-38 0-38Z"], ["cutfill", circle(0, 0, 23)], ["fill", circle(0, 0, 12)], ["cut", "M-38-46L46 38", 1.3], ["line", "M-44-41L41 44", .95]]],
  "speaker.wave.2.fill": [130, 104, [["fill", "M-60-14Q-60-21-53-21H-38L-14-41Q-6-46-6-36V36Q-6 46-14 41L-38 21H-53Q-60 21-60 14Z"], ["line", "M12-20C23-8 23 8 12 20M31-35C51-14 51 14 31 35"]]],
  waveform: [116, 110, [["line", "M-48-10V10M-32-24V24M-16-46V46M0-28V28M16-40V40M32-18V18M48-8V8", .95]]],
  cloud: [140, 104, [["line", "M-34 37C-66 37-68-8-39-10C-37-46 14-54 25-20C62-26 70 37 33 37Z"]]],
  "phone.fill": [116, 116, [["fill", HANDSET]]],
  "phone.down.fill": [140, 70, [["fill", "M-62 7C-65-10-35-26 0-26C35-26 65-10 62 7L60 18Q58 27 48 25L31 21Q23 19 23 11V3Q0-5-23 3V11Q-23 19-31 21L-48 25Q-58 27-60 18Z"]]],
  "list.bullet.clipboard": [100, 126, [["line", "M-19-46H-29Q-42-46-42-33V44Q-42 57-29 57H29Q42 57 42 44V-33Q42-46 29-46H19M-7-14H22M-7 9H22M-7 32H22", .9], ["fill", "M-20-41V-47Q-20-53-13-53H-9C-9-64 9-64 9-53H13Q20-53 20-47V-41Q20-36 14-36H-14Q-20-36-20-41ZM-29-14a6 6 0 1 0 12 0a6 6 0 1 0-12 0ZM-29 9a6 6 0 1 0 12 0a6 6 0 1 0-12 0ZM-29 32a6 6 0 1 0 12 0a6 6 0 1 0-12 0Z"]]],
  cursorarrow: [80, 116, [["fill", POINTER]]],
  "cursorarrow.motionlines": [124, 120, [["fill", POINTER.replace("M-28-52", "M-10-46").replace("L-28 34L-9 17L3 45Q6 50 12 48L17 46Q22 43 20 38L8 11L34 9", "L-10 36L8 20L20 47Q23 52 29 50L33 48Q38 45 36 40L25 14L50 12")], ["line", "M-52-26H-30M-56 0H-30M-52 26H-30", .85]]],
  hourglass: [92, 124, [["line", "M-34-54H34M-34 54H34M-27-54V-40C-27-14-5-14-5 0C-5 14-27 14-27 40V54M27-54V-40C27-14 5-14 5 0C5 14 27 14 27 40V54", .9], ["fill", "M-19-26H19C14-14 4-10 0-3C-4-10-14-14-19-26ZM-20 47C-18 32-4 28 0 18C4 28 18 32 20 47Z"]]],
  pencil: [104, 104, [["line", "M-43 44L-35 17L24-42Q31-48 38-42L43-37Q49-30 43-23L-16 36ZM13-31L32-12", .95]]],
  trash: [104, 122, [["line", "M-45-34H45M-36-34L-31 44Q-30 55-19 55H19Q30 55 31 44L36-34M-17-36V-44Q-17-54-7-54H7Q17-54 17-44V-36M0-15V37M-16-15L-14 37M16-15L14 37", .86]]],
  lightbulb: [90, 128, [["line", "M-17 27C-18 11-37 2-37-22C-37-68 37-68 37-22C37 2 18 11 17 27ZM-16 41H16M-9 55H9", .92]]],
  "line.3.horizontal": [108, 74, [["line", "M-45-26H45M-45 0H45M-45 26H45"]]],
  "bubble.left": [116, 108, [["line", BUBBLE]]],
  "text.bubble.fill": [116, 108, [["fill", "M-36-50H36Q56-50 56-30V14Q56 34 36 34H-2L-24 53Q-32 57-32 48V34H-36Q-56 34-56 14V-30Q-56-50-36-50Z"], ["cut", "M-30-25H30M-30-7H30M-30 11H4", .85]]],
  "bubble.left.and.text.bubble.right.fill": [156, 124, [["fill", "M-54-56H10Q28-56 28-38V-30H4Q-18-30-18-8V8H-28L-44 23Q-50 27-50 19V8H-54Q-72 8-72-10V-38Q-72-56-54-56Z"], ["fill", "M6-20H54Q72-20 72-2V26Q72 44 54 44H50V54Q50 61 44 57L28 44H6Q-12 44-12 26V-2Q-12-20 6-20Z"], ["cut", "M8 1H52M8 13H52M8 25H36", .62]]],
  "dot.radiowaves.left.and.right": [140, 96, [["fill", circle(0, 0, 11)], ["line", "M-21-22C-32-9-32 9-21 22M21-22C32-9 32 9 21 22M-41-38C-61-16-61 16-41 38M41-38C61-16 61 16 41 38", .92]]],
  "gauge.with.dots.needle.67percent": [118, 118, [["line", circle(0, 0, 52) + "M3 6L21-21", .92], ["fill", circle(0, 9, 9) + circle(-31, 6, 5) + circle(-23, -19, 5) + circle(0, -31, 5) + circle(31, 6, 5)]]],
  "doc.richtext": [96, 124, [["line", "M-38-41Q-38-55-24-55H5L38-22V41Q38 55 24 55H-24Q-38 55-38 41ZM5-54V-30Q5-21 14-21H37M-20 25H20M-20 39H20M-20 9L-10-4L-2 5L6-3L20 9", .84]]],
  "doc.on.doc": [112, 128, [["line", "M-19 27H-32Q-44 27-44 15V-46Q-44-58-32-58H-6L17-35M-19-15Q-19-27-7-27H16L45 2V44Q45 57 33 57H-7Q-19 57-19 44ZM16-26V-8Q16 2 26 2H44", .84]]],
  paperclip: [104, 116, [["line", "M46-6L-3 43A29 29 0 0 1-44 2L7-49A20 20 0 0 1 35-21L-15 29A10.500 10.500 0 0 1-30 14L15-31", .94]]],
  film: [128, 104, [["line", box(-55, -43, 110, 86, 12) + "M-31-43V43M31-43V43M-31 0H31M-55-21H-31M-55 0H-31M-55 21H-31M31-21H55M31 0H55M31 21H55", .8]]],
  photo: [128, 104, [["line", box(-55, -43, 110, 86, 13) + "M-54 27L-24-1L3 25L22 8L54 36", .84], ["fill", circle(21, -17, 10)]]],
  "circle.dotted.circle": [118, 118, [["fill", circle(0, 0, 21)], ["dots", circle(0, 0, 52), 1.1]]], "circle.dotted": [118, 118, [["dots", circle(0, 0, 52), 1.1]]],
};

let cuts = 0;
// size and weight as in `.font(.system(size:weight:))`.
function sym(name, size, weight = "regular", cls = "") {
  const [w, t, parts] = SYMBOLS[name], thick = WEIGHTS[weight], e = document.createElementNS(NS, "svg"), id = `cut${++cuts}`;
  const set_ = (n, o) => { for (const [k, v] of Object.entries(o)) if (k === "fill" || k === "stroke") n.style.setProperty(k, v); else n.setAttribute(k, v); return n; }, make = (tag, o) => set_(document.createElementNS(NS, tag), o);
  set_(e, { viewBox: `${-w / 2} ${-t / 2} ${w} ${t}`, width: (w * size) / 100, height: (t * size) / 100, "aria-hidden": "true", class: "sym" + (cls && " " + cls) });
  const draw = (kind, d, k = 1, color = "currentColor") => make("path", kind.endsWith("fill") ? { d, fill: color, stroke: "none" }
    : { d, "stroke-width": thick * k * (kind === "dots" ? 1.25 : 1), fill: "none", stroke: color, ...(kind === "dots" ? { "stroke-dasharray": "0 27.200", transform: "rotate(-90)" } : {}) });
  let g = make("g", {});
  parts.forEach(([kind, d, k], i) => {
    if (!kind.startsWith("cut")) return g.append(draw(kind, d, k));
    // What is drawn so far, with this line taken out of it.
    const mask = make("mask", { id: id + i, maskUnits: "userSpaceOnUse", x: -w, y: -t, width: 2 * w, height: 2 * t });
    mask.append(make("rect", { x: -w, y: -t, width: 2 * w, height: 2 * t, fill: "#fff", stroke: "none" }), draw(kind, d, k, "#000"));
    const inner = g;
    inner.setAttribute("mask", `url(#${id + i})`);
    g = make("g", {});
    g.append(mask, inner);
  });
  e.append(g);
  return e;
}
