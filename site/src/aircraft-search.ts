/** Drops case, spaces and punctuation, so “PA-28” and “pa28” are the same. */
const compact = (text: string) => text.toLowerCase().replace(/[^a-z0-9]/g, "");

/**
 * Whether an aircraft known by these names matches a search: every word of the search is part of
 * one of the names.
 */
export function matchesAircraft(names: string[], search: string) {
  const known = names.map(compact);
  return search
    .split(/\s+/)
    .map(compact)
    .filter(Boolean)
    .every((word) => known.some((name) => name.includes(word)));
}
