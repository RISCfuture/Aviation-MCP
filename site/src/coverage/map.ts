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

/** The layers of OpenFreeMap's dark style that draw the land, borders and country names. */
const keptLayers = new Set([
  "background",
  "water",
  "boundary_country_z0-4",
  "boundary_country_z5-",
  "place_country_other",
  "place_country_minor",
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
  for (const id of [
    "place_country_other",
    "place_country_minor",
    "place_country_major",
  ]) {
    paint(id, "text-color", palette.label);
    paint(id, "text-halo-color", palette.background);
  }
}

/** Starts the attribution as its compact "i" button, which still opens to the full credits. */
function collapseAttribution(container: HTMLElement) {
  const attribution = container.querySelector(".maplibregl-ctrl-attrib");
  attribution?.classList.remove("maplibregl-compact-show");
  attribution?.removeAttribute("open");
}

function isActive(authority: Authority): ExpressionSpecification {
  return ["==", ["feature-state", "highlight"], authority];
}

function addCoverageLayer(map: MapLibreMap, data: object) {
  map.addSource(coverageSource, {
    type: "geojson",
    data: data as never,
    promoteId: "iso",
  });
  const defaultAuthority: ExpressionSpecification = [
    "==",
    ["get", "authority"],
    "official",
  ];
  map.addLayer(
    {
      id: "coverage-fill",
      type: "fill",
      source: coverageSource,
      filter: ["has", "authority"],
      paint: {
        "fill-color": [
          "case",
          isActive("official"),
          palette.official,
          isActive("community"),
          palette.community,
          defaultAuthority,
          palette.official,
          palette.community,
        ],
        "fill-opacity": [
          "case",
          ["any", isActive("official"), isActive("community")],
          fillOpacity.active,
          ["boolean", ["feature-state", "dimmed"], false],
          fillOpacity.dimmed,
          defaultAuthority,
          fillOpacity.official,
          fillOpacity.community,
        ],
        "fill-opacity-transition": {
          duration: prefersReducedMotion() ? 0 : 200,
        },
      },
    },
    map.getLayer("boundary_country_z0-4") ? "boundary_country_z0-4" : undefined,
  );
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
    bounds: [
      [-170, -50],
      [180, 78],
    ],
    fitBoundsOptions: { padding: 8 },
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
  addCoverageLayer(map, data);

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
