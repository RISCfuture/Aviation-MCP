/**
 * Regenerates the coverage map's data:
 *
 * - `src/coverage/openaip-countries.json`, the countries OpenAIP publishes exports for, read from
 *   its export bucket listing (the filename prefix of each `xx_apt.json` and its siblings).
 * - `public/coverage/countries.geojson`, Natural Earth admin-0 country boundaries (public domain),
 *   simplified and keyed by ISO 3166-1 alpha-2 code, plus a point marker for each covered place the
 *   boundaries lack.
 *
 * Run with `pnpm coverage:generate`. The output is committed.
 */
import { mkdir, writeFile } from "node:fs/promises";
import { resolve } from "node:path";

const root = resolve(import.meta.dirname, "..");
const openAIPExports = "https://s3.openaip.net/openaip-system-exports/";
const naturalEarth =
  "https://raw.githubusercontent.com/nvkelso/natural-earth-vector/master/geojson/ne_50m_admin_0_countries.geojson";
const exportKey = /^([a-z]{2})_(?:apt|asp|nav|rpp|obs)\.json$/;
/** Natural Earth leaves these without an ISO code; each belongs to the country that administers it. */
const isoOverrides: Record<string, string> = {
  Somaliland: "SO",
  "N. Cyprus": "CY",
};
/**
 * Places Natural Earth's admin-0 countries lack, drawn as point markers so they still highlight.
 * Each is [longitude, latitude, name].
 */
const markers: Record<string, [number, number, string]> = {
  BQ: [-68.26, 12.18, "Bonaire, Sint Eustatius and Saba"],
  CC: [96.87, -12.17, "Cocos (Keeling) Islands"],
  CX: [105.69, -10.49, "Christmas Island"],
  GF: [-53.1, 3.9, "French Guiana"],
  GI: [-5.35, 36.14, "Gibraltar"],
  GP: [-61.55, 16.25, "Guadeloupe"],
  MQ: [-61.02, 14.64, "Martinique"],
  RE: [55.54, -21.12, "Réunion"],
  UM: [166.65, 19.28, "U.S. Minor Outlying Islands"],
  YT: [45.15, -12.83, "Mayotte"],
};
const simplifyTolerance = 0.035;
const coordinatePrecision = 2;
const minimumRingArea = 0.02;

type Position = [number, number];
type Ring = Position[];

interface NaturalEarthFeature {
  properties: { NAME: string; ISO_A2_EH: string };
  geometry:
    | { type: "Polygon"; coordinates: Ring[] }
    | { type: "MultiPolygon"; coordinates: Ring[][] };
}

async function fetchText(url: string) {
  const response = await fetch(url);
  if (!response.ok) throw new Error(`${url} answered ${response.status}`);
  return response.text();
}

async function openAIPCountries() {
  const countries = new Set<string>();
  let token: string | undefined;
  do {
    const query = `?list-type=2${token ? `&continuation-token=${encodeURIComponent(token)}` : ""}`;
    const page = await fetchText(openAIPExports + query);
    for (const [, key] of page.matchAll(/<Key>(.*?)<\/Key>/g)) {
      const country = exportKey.exec(key)?.[1];
      if (country) countries.add(country.toUpperCase());
    }
    token = /<NextContinuationToken>(.*?)<\/NextContinuationToken>/.exec(
      page,
    )?.[1];
  } while (token);
  return [...countries].sort();
}

function squaredSegmentDistance(p: Position, a: Position, b: Position) {
  const [dx, dy] = [b[0] - a[0], b[1] - a[1]];
  const length = dx * dx + dy * dy;
  const t = length
    ? Math.max(
        0,
        Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / length),
      )
    : 0;
  return (p[0] - (a[0] + t * dx)) ** 2 + (p[1] - (a[1] + t * dy)) ** 2;
}

/** Douglas–Peucker simplification of an open polyline, keeping both endpoints. */
function simplify(points: Position[], tolerance: number): Position[] {
  if (points.length < 3) return points;
  const first = points[0];
  const last = points[points.length - 1];
  let [index, farthest] = [0, 0];
  for (let i = 1; i < points.length - 1; i++) {
    const distance = squaredSegmentDistance(points[i], first, last);
    if (distance > farthest) [index, farthest] = [i, distance];
  }
  if (farthest <= tolerance * tolerance) return [first, last];
  return [
    ...simplify(points.slice(0, index + 1), tolerance).slice(0, -1),
    ...simplify(points.slice(index), tolerance),
  ];
}

function area(ring: Ring) {
  return Math.abs(
    ring.reduce((sum, [x, y], i) => {
      const [nextX, nextY] = ring[(i + 1) % ring.length];
      return sum + (x * nextY - nextX * y);
    }, 0) / 2,
  );
}

function round(ring: Ring): Ring {
  const factor = 10 ** coordinatePrecision;
  const rounded = ring.map(([x, y]): Position => [
    Math.round(x * factor) / factor,
    Math.round(y * factor) / factor,
  ]);
  return rounded.filter(
    ([x, y], i) =>
      i === 0 || x !== rounded[i - 1][0] || y !== rounded[i - 1][1],
  );
}

/** Simplifies a closed ring, or returns undefined once it collapses below a polygon. */
function simplifyRing(ring: Ring): Ring | undefined {
  const simplified = round(simplify(ring, simplifyTolerance));
  return simplified.length >= 4 ? simplified : undefined;
}

function simplifyPolygon([outer, ...holes]: Ring[]): Ring[] | undefined {
  const shell = simplifyRing(outer);
  if (!shell || area(shell) < minimumRingArea) return undefined;
  const simplifiedHoles = holes.flatMap((hole) => {
    const ring = simplifyRing(hole);
    return ring && area(ring) >= minimumRingArea ? [ring] : [];
  });
  return [shell, ...simplifiedHoles];
}

function polygons({ geometry }: NaturalEarthFeature) {
  return geometry.type === "Polygon"
    ? [geometry.coordinates]
    : geometry.coordinates;
}

function countryFeature(feature: NaturalEarthFeature) {
  const { NAME: name, ISO_A2_EH: code } = feature.properties;
  const iso = code === "-99" ? (isoOverrides[name] ?? "") : code;
  const original = polygons(feature);
  const kept = original
    .map(simplifyPolygon)
    .filter((polygon) => polygon !== undefined);
  const largest = original.reduce((a, b) => (area(a[0]) >= area(b[0]) ? a : b));
  const coordinates = kept.length ? kept : [[round(largest[0])]];
  return {
    type: "Feature",
    properties: { iso, name },
    geometry: { type: "MultiPolygon", coordinates },
  };
}

function markerFeature([iso, [longitude, latitude, name]]: [
  string,
  [number, number, string],
]) {
  return {
    type: "Feature",
    properties: { iso, name },
    geometry: { type: "Point", coordinates: [longitude, latitude] },
  };
}

async function countryBoundaries(covered: readonly string[]) {
  const collection = JSON.parse(await fetchText(naturalEarth)) as {
    features: NaturalEarthFeature[];
  };
  const polygons = collection.features.map(countryFeature);
  const drawn = new Set(polygons.map((feature) => feature.properties.iso));
  const undrawn = covered.filter((iso) => !drawn.has(iso));
  const unmarked = undrawn.filter((iso) => !(iso in markers));
  if (unmarked.length)
    throw new Error(`Add marker coordinates for ${unmarked.join(", ")}`);
  return {
    type: "FeatureCollection",
    features: [
      ...polygons,
      ...Object.entries(markers)
        .filter(([iso]) => !drawn.has(iso))
        .map(markerFeature),
    ],
  };
}

async function write(path: string, contents: string) {
  const file = resolve(root, path);
  await mkdir(resolve(file, ".."), { recursive: true });
  await writeFile(file, contents);
  console.log(`wrote ${path}`);
}

const countries = await openAIPCountries();
await write(
  "src/coverage/openaip-countries.json",
  `${JSON.stringify(countries)}\n`,
);
await write(
  "public/coverage/countries.geojson",
  JSON.stringify(await countryBoundaries(countries)),
);
console.log(`${countries.length} OpenAIP countries`);
