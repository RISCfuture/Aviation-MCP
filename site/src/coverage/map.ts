import {
  Map as MapLibreMap,
  setWorkerUrl,
  type ExpressionSpecification,
} from "maplibre-gl";
import "maplibre-gl/dist/maplibre-gl.css";
import workerUrl from "maplibre-gl/dist/maplibre-gl-worker.mjs?worker&url";
import { authorityByCountry, type Authority } from "./sources";

setWorkerUrl(workerUrl);

const styleUrl = "https://tiles.openfreemap.org/styles/dark";
const boundaries = "/coverage/countries.geojson";
const coverageSource = "coverage";
const worldBounds: [[number, number], [number, number]] = [
  [-180, -58],
  [180, 84],
];
const fullCircle = 360;
const restLongitude = 10;
const worldFit = { padding: 20, animate: false };
const palette = {
  background: "#07110f",
  water: "#0b1713",
  boundary: "#40564c",
  label: "#a4b7ae",
  official: "#c9f66b",
  community: "#7fd1c0",
};
const fillOpacity = {
  official: 0.38,
  community: 0.2,
  dimmed: 0.04,
  active: 0.82,
};

const markerOpacity = {
  official: 0.9,
  community: 0.7,
  dimmed: 0.12,
  active: 1,
};

/** The layers of OpenFreeMap's dark style that draw the land, borders and country names. */
const keptLayers = new Set([
  "background",
  "water",
  "boundary_country_z0-4",
  "boundary_country_z5-",
  "place_country_major",
]);

interface CountryCollection {
  features: { properties: { iso: string } }[];
}

export interface CoverageMap {
  /** The ISO codes of every country the map draws. */
  countries: readonly string[];
  /** Highlights `codes` in the colour of `authority` and dims the rest; null restores the default. */
  highlight(codes: readonly string[] | null, authority?: Authority): void;
}

function prefersReducedMotion() {
  return window.matchMedia("(prefers-reduced-motion: reduce)").matches;
}

function restyle(map: MapLibreMap) {
  for (const layer of map.getStyle().layers) {
    if (!keptLayers.has(layer.id))
      map.setLayoutProperty(layer.id, "visibility", "none");
  }
  const paint = (
    layer: string,
    property:
      | "background-color"
      | "fill-color"
      | "line-color"
      | "text-color"
      | "text-halo-color",
    value: string,
  ) => {
    if (map.getLayer(layer)) map.setPaintProperty(layer, property, value);
  };
  paint("background", "background-color", palette.background);
  paint("water", "fill-color", palette.water);
  for (const id of ["boundary_country_z0-4", "boundary_country_z5-"])
    paint(id, "line-color", palette.boundary);
  paint("place_country_major", "text-color", palette.label);
  paint("place_country_major", "text-halo-color", palette.background);
}

/** Starts the attribution as its compact "i" button, which still opens to the full credits. */
function collapseAttribution(container: HTMLElement) {
  const attribution = container.querySelector(".maplibregl-ctrl-attrib");
  attribution?.classList.remove("maplibregl-compact-show");
  attribution?.removeAttribute("open");
}

/** Fits the world, then zooms in if the view would show more than one world's longitude. */
function fitWorld(map: MapLibreMap) {
  map.fitBounds(worldBounds, worldFit);
  const bounds = map.getBounds();
  const span = bounds.getEast() - bounds.getWest();
  if (span > fullCircle)
    map.jumpTo({
      zoom: map.getZoom() + Math.log2(span / fullCircle),
      center: [restLongitude, map.getCenter().lat],
    });
}

/** Refits the whole world when the container resizes, until the visitor moves the map. */
function keepWorldInView(map: MapLibreMap, container: HTMLElement) {
  let moved = false;
  map.on("movestart", (event) => {
    if (event.originalEvent) moved = true;
  });
  new ResizeObserver(() => {
    if (!moved) fitWorld(map);
  }).observe(container);
}

function isActive(authority: Authority): ExpressionSpecification {
  return ["==", ["feature-state", "highlight"], authority];
}

const defaultAuthority: ExpressionSpecification = [
  "==",
  ["get", "authority"],
  "official",
];

const coverageColor: ExpressionSpecification = [
  "case",
  isActive("official"),
  palette.official,
  isActive("community"),
  palette.community,
  defaultAuthority,
  palette.official,
  palette.community,
];

function coverageOpacity(opacity: typeof fillOpacity): ExpressionSpecification {
  return [
    "case",
    ["any", isActive("official"), isActive("community")],
    opacity.active,
    ["boolean", ["feature-state", "dimmed"], false],
    opacity.dimmed,
    defaultAuthority,
    opacity.official,
    opacity.community,
  ];
}

function addCoverageLayers(map: MapLibreMap, data: object) {
  map.addSource(coverageSource, {
    type: "geojson",
    data: data as never,
    promoteId: "iso",
  });
  const below = map.getLayer("boundary_country_z0-4")
    ? "boundary_country_z0-4"
    : undefined;
  const transition = { duration: prefersReducedMotion() ? 0 : 200 };
  map.addLayer(
    {
      id: "coverage-fill",
      type: "fill",
      source: coverageSource,
      filter: [
        "all",
        ["has", "authority"],
        ["==", ["geometry-type"], "Polygon"],
      ],
      paint: {
        "fill-color": coverageColor,
        "fill-opacity": coverageOpacity(fillOpacity),
        "fill-opacity-transition": transition,
      },
    },
    below,
  );
  map.addLayer({
    id: "coverage-markers",
    type: "circle",
    source: coverageSource,
    filter: ["all", ["has", "authority"], ["==", ["geometry-type"], "Point"]],
    paint: {
      "circle-radius": 3.5,
      "circle-color": coverageColor,
      "circle-opacity": coverageOpacity(markerOpacity),
      "circle-opacity-transition": transition,
    },
  });
}

function withAuthority(data: CountryCollection) {
  const authorities = authorityByCountry(
    data.features.map((f) => f.properties.iso),
  );
  for (const feature of data.features) {
    const authority = authorities.get(feature.properties.iso);
    if (authority) Object.assign(feature.properties, { authority });
  }
  return data;
}

/** Draws the coverage map in `container` and resolves once its style and boundaries are loaded. */
export async function createCoverageMap(
  container: HTMLElement,
): Promise<CoverageMap> {
  const data = withAuthority(
    (await (await fetch(boundaries)).json()) as CountryCollection,
  );
  const countries = [
    ...new Set(data.features.map((f) => f.properties.iso).filter(Boolean)),
  ];
  const map = new MapLibreMap({
    container,
    style: styleUrl,
    bounds: worldBounds,
    fitBoundsOptions: worldFit,
    minZoom: -1,
    maxZoom: 6,
    dragRotate: false,
    touchPitch: false,
    cooperativeGestures: true,
    attributionControl: {
      compact: true,
      customAttribution: "Boundaries © Natural Earth",
    },
  });
  map.touchZoomRotate.disableRotation();
  map.getCanvas().setAttribute("aria-label", "Coverage map of the world");
  await new Promise<void>((resolve, reject) => {
    map.once("load", () => resolve());
    map.once("error", (event) => reject(event.error));
  });
  restyle(map);
  collapseAttribution(container);
  keepWorldInView(map, container);
  addCoverageLayers(map, data);

  return {
    countries,
    highlight(codes, authority = "official") {
      for (const iso of countries)
        map.removeFeatureState({ source: coverageSource, id: iso });
      if (!codes || codes.length === 0) return;
      const active = new Set(codes);
      for (const iso of countries)
        map.setFeatureState(
          { source: coverageSource, id: iso },
          active.has(iso) ? { highlight: authority } : { dimmed: true },
        );
    },
  };
}
