import openAIPCountries from "./openaip-countries.json";

export type Authority = "official" | "community";

export interface CoverageSource {
  /** Matches the `data-source` of the source's list item in the page. */
  id: string;
  authority: Authority;
  /** ISO 3166-1 alpha-2 codes, or `"worldwide"` for every country on the map. */
  countries: readonly string[] | "worldwide";
}

const unitedStates = ["US", "PR", "GU", "VI", "AS", "MP", "UM"];

/** Countries of the open flightmaps regions, from SwiftAIXM's `OpenFlightmapsRegion.countries`. */
const openFlightmapsCountries = [
  "BE",
  "LU",
  "DE",
  "FI",
  "NL",
  "DK",
  "PL",
  "SE",
  "ZA",
  "NA",
  "BG",
  "HR",
  "FR",
  "GR",
  "HU",
  "IT",
  "SI",
  "CZ",
  "MT",
  "AT",
  "RO",
  "CH",
  "SK",
];

/** The sources in the order the page lists them. */
export const coverageSources: readonly CoverageSource[] = [
  { id: "nasr", authority: "official", countries: unitedStates },
  { id: "cifp", authority: "official", countries: unitedStates },
  { id: "dof", authority: "official", countries: unitedStates },
  { id: "aircraft", authority: "official", countries: [] },
  {
    id: "uk-aip",
    authority: "official",
    countries: ["GB", "JE", "GG", "IM"],
  },
  { id: "uk-obstacles", authority: "official", countries: ["GB"] },
  { id: "ofm", authority: "community", countries: openFlightmapsCountries },
  { id: "openaip", authority: "community", countries: openAIPCountries },
  { id: "ourairports", authority: "community", countries: "worldwide" },
];

/** The codes `source` covers among `mapCountries`, the countries the map draws. */
export function countriesOf(
  source: CoverageSource,
  mapCountries: readonly string[],
): string[] {
  if (source.countries === "worldwide") return [...mapCountries];
  const covered = new Set(source.countries);
  return mapCountries.filter((code) => covered.has(code));
}

/**
 * How each country is styled by default: official where any official source covers it, otherwise
 * community where any community source does. Countries no source covers are absent.
 */
export function authorityByCountry(
  mapCountries: readonly string[],
): Map<string, Authority> {
  const result = new Map<string, Authority>();
  for (const source of [...coverageSources].sort(
    (a, b) =>
      Number(a.authority === "official") - Number(b.authority === "official"),
  ))
    for (const code of countriesOf(source, mapCountries))
      result.set(code, source.authority);
  return result;
}
