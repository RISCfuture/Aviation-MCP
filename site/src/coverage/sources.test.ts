import { describe, expect, it } from "vitest";
import { authorityByCountry, countriesOf, coverageSources } from "./sources";

const source = (id: string) => coverageSources.find((s) => s.id === id)!;
const world = ["US", "PR", "GB", "DE", "BR", "AQ"];

describe("countriesOf", () => {
  it("limits a source to the countries the map draws", () => {
    expect(countriesOf(source("nasr"), world)).toEqual(["US", "PR"]);
    expect(countriesOf(source("ofm"), world)).toEqual(["DE"]);
  });

  it("gives a worldwide source every country and a placeless one none", () => {
    expect(countriesOf(source("ourairports"), world)).toEqual(world);
    expect(countriesOf(source("aircraft"), world)).toEqual([]);
  });
});

describe("authorityByCountry", () => {
  it("prefers official coverage over community coverage", () => {
    const authority = authorityByCountry(world);
    expect(authority.get("US")).toBe("official");
    expect(authority.get("GB")).toBe("official");
    expect(authority.get("DE")).toBe("community");
    expect(authority.get("BR")).toBe("community");
  });
});
