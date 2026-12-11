/**
 * Draws the footer scene: layered hills engraved in blue ink, whose contour
 * lines carry bursts of sound, under a sun drawn as rings.
 * Run: bun scripts/generate-footer-scene.mjs
 *
 * Writes public/footer-scene.svg. The drawing is seeded, so a re-run gives
 * the same file on the same runtime. Node and bun differ in the last bits of
 * Math.sin, which moves a few points, so regenerate with bun.
 */
import { writeFileSync } from "fs";

const OUT = new URL("../public/footer-scene.svg", import.meta.url);
const W = 1600;
const H = 440;
// A point lower than this is off the frame, with room for the stroke width.
const BOTTOM = H + 2;
// Coordinates are written as integers in a viewBox SCALE times larger, which
// keeps half-unit precision without decimals in the path data.
const SCALE = 2;
const SAMPLE_STEP = 1.25;
// Douglas-Peucker tolerance in viewBox units. Below about a third of a CSS
// pixel at 1440 px wide, so the simplification is invisible.
const TOLERANCE = 0.35;

const ACCENT = "#2b6cc4";
const ACCENT_DEEP = "#1d4f97";

// Back to front. Each range sits lower, rises higher and carries louder bursts.
const RANGES = [
  { base: 228, height: 46, gap: 6.5, loudness: 2.2, color: ACCENT, opacity: 0.38 },
  { base: 262, height: 52, gap: 6.5, loudness: 3.0, color: ACCENT, opacity: 0.55 },
  { base: 300, height: 50, gap: 6, loudness: 3.6, color: ACCENT, opacity: 0.72 },
  { base: 342, height: 44, gap: 5.6, loudness: 4.2, color: ACCENT, opacity: 0.88 },
  { base: 392, height: 30, gap: 5.2, loudness: 5.0, color: ACCENT_DEEP, opacity: 1 },
];
// The outer ring stays inside the frame: its radius is below SUN.y.
const SUN = { x: 1150, y: 142, firstRing: 30, lastRing: 140 };

function seededRandom(seed) {
  return () => {
    seed = (seed + 0x6d2b79f5) | 0;
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

/** A smooth ridge profile in about [-1.6, 1.6]: three octaves of paired sines. */
function ridgeNoise(random) {
  const octaves = [
    [0.0016, 1],
    [0.0041, 0.45],
    [0.011, 0.18],
  ].map(([freq, amp]) => [freq, amp, random() * Math.PI * 2, random() * Math.PI * 2]);
  return (x) =>
    octaves.reduce(
      (sum, [freq, amp, p, q]) =>
        sum + amp * (0.6 * Math.sin(x * freq * Math.PI * 2 + p) + 0.4 * Math.sin(x * freq * 1.7 * Math.PI * 2 + q)),
      0,
    );
}

/**
 * The loudness of a phrase, from 0 to 1 along [from, to]: syllable-sized
 * bursts with silences between them.
 */
function speechEnvelope(random, count, from, to) {
  const bursts = [];
  let x = from + random() * 80;
  while (bursts.length < count && x < to) {
    const width = 40 + random() * 140;
    bursts.push({ center: x + width / 2, half: width / 2, peak: 0.35 + random() * 0.65 });
    x += width + 20 + random() * 120;
  }
  return (t) => {
    let level = 0;
    for (const { center, half, peak } of bursts) {
      const d = Math.abs(t - center) / half;
      if (d < 1) level = Math.max(level, peak * Math.cos((d * Math.PI) / 2) ** 2);
    }
    return level;
  };
}

function simplify(points, tolerance) {
  if (points.length < 3) return points;
  const keep = new Uint8Array(points.length);
  keep[0] = keep[points.length - 1] = 1;
  const stack = [[0, points.length - 1]];
  while (stack.length) {
    const [a, b] = stack.pop();
    const [x1, y1] = points[a];
    const [x2, y2] = points[b];
    const dx = x2 - x1;
    const dy = y2 - y1;
    const length = Math.hypot(dx, dy) || 1;
    let farthest = -1;
    let distance = tolerance;
    for (let i = a + 1; i < b; i++) {
      const d = Math.abs(dy * points[i][0] - dx * points[i][1] + x2 * y1 - y2 * x1) / length;
      if (d > distance) {
        distance = d;
        farthest = i;
      }
    }
    if (farthest >= 0) {
      keep[farthest] = 1;
      stack.push([a, farthest], [farthest, b]);
    }
  }
  return points.filter((_, i) => keep[i]);
}

/** One path's data: each polyline as an absolute move and relative lines. */
function pathData(polylines) {
  let d = "";
  for (const polyline of polylines) {
    const points = simplify(polyline, TOLERANCE).map(([x, y]) => [Math.round(x * SCALE), Math.round(y * SCALE)]);
    let [px, py] = points[0];
    let steps = "";
    for (const [x, y] of points.slice(1)) {
      const dx = x - px;
      const dy = y - py;
      if (dx === 0 && dy === 0) continue;
      steps += `${steps && dx >= 0 ? " " : ""}${dx}${dy >= 0 ? " " : ""}${dy}`;
      px = x;
      py = y;
    }
    if (steps) d += `M${points[0][0]} ${points[0][1]}l${steps}`;
  }
  return d;
}

/** The visible runs of a sampled curve: it breaks wherever isHidden holds or it leaves the frame. */
function visibleRuns(samples, isHidden) {
  const runs = [];
  let run = [];
  for (const sample of samples) {
    const [x, y] = sample;
    if (y > BOTTOM || isHidden(sample)) {
      if (run.length > 1) runs.push(run);
      run = [];
    } else {
      run.push([x, y]);
    }
  }
  if (run.length > 1) runs.push(run);
  return runs;
}

const random = seededRandom(317);
const ranges = RANGES.map((range) => ({
  ...range,
  noise: ridgeNoise(random),
  envelope: speechEnvelope(random, 14, 0, W),
}));
const ridge = (k, x) => ranges[k].base - ranges[k].height * ranges[k].noise(x);
/** Whether a point of range k (or the sky, k = -1) lies behind a nearer range. */
const behindNearer = (k) => ([x, y]) => {
  for (let m = k + 1; m < ranges.length; m++) if (y > ridge(m, x) - 0.6) return true;
  return false;
};

const xs = [];
for (let x = -4; x <= W + 4; x += SAMPLE_STEP) xs.push(x);
const curve = (f) => xs.map((x) => [x, f(x)]);

const layers = [];

const rings = [];
const behindHills = behindNearer(-1);
for (let radius = SUN.firstRing, i = 0; radius < SUN.lastRing; radius += 8 + i * 0.9, i++) {
  // Rings break where the envelope is loud, so they read as sound spreading out.
  const gaps = speechEnvelope(random, 6, 0, 360);
  const samples = [];
  for (let degree = 0; degree <= 360; degree++) {
    const angle = (degree * Math.PI) / 180;
    samples.push([SUN.x + radius * Math.cos(angle), SUN.y + radius * Math.sin(angle), degree]);
  }
  rings.push(...visibleRuns(samples, (sample) => gaps(sample[2]) > 0.55 || behindHills(sample)));
}
layers.push({ polylines: rings, color: ACCENT, opacity: 0.45, width: 0.9 });

ranges.forEach((range, k) => {
  const hidden = behindNearer(k);
  const polylines = visibleRuns(curve((x) => ridge(k, x)), hidden);
  for (let j = 1; ; j++) {
    const offset = range.gap * j * (1 + j * 0.035);
    const wavelength = 3.2 + random() * 1.6;
    const phase = random() * Math.PI * 2;
    const shift = (random() - 0.5) * 90;
    // Every third line carries the phrase; the rest stay nearly still.
    const amplitude = j % 3 === 1 ? range.loudness * 1.9 : range.loudness * 0.25;
    const line = (x) =>
      ridge(k, x) + offset + amplitude * range.envelope(x + shift) * Math.sin((x / wavelength) * Math.PI * 2 + phase);
    if (xs.every((x) => line(x) > BOTTOM)) break;
    polylines.push(...visibleRuns(curve(line), hidden));
  }
  layers.push({ polylines, color: range.color, opacity: range.opacity, width: k === ranges.length - 1 ? 1 : 0.9 });
});

const paths = layers
  .map(
    ({ polylines, color, opacity, width }) =>
      `<path vector-effect="non-scaling-stroke" stroke="${color}"${opacity < 1 ? ` stroke-opacity="${opacity}"` : ""} stroke-width="${width}" d="${pathData(polylines)}"/>`,
  )
  .join("");
const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${W * SCALE} ${H * SCALE}" fill="none" stroke-linecap="round" stroke-linejoin="round">${paths}</svg>\n`;
writeFileSync(OUT, svg);
console.log(`${OUT.pathname}: ${svg.length} bytes`);
