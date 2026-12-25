import { expect, test } from "vitest";
import aircraft from "./aircraft.json" with { type: "json" };
import { matchesAircraft } from "./aircraft-search";

const found = (search: string) =>
  aircraft
    .filter(({ title, type, models }) =>
      matchesAircraft([title, type, ...models], search),
    )
    .map(({ type }) => type);

test.each([
  ["172S", ["c172"]],
  ["c172", ["c172"]],
  ["Cessna 172", ["c172"]],
  ["PA-28 warrior", ["pa28161"]],
  ["pa28-236", ["pa28236"]],
  ["vision jet", ["sf50"]],
  ["Cessna DA40", []],
])("finds %s however a pilot writes it", (search, types) => {
  expect(found(search)).toEqual(types);
});

test("matches every aircraft until something is typed", () => {
  expect(found(" - ")).toHaveLength(aircraft.length);
});
