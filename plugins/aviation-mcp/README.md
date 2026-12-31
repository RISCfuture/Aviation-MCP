# Aviation MCP plugin

This plugin connects Claude or ChatGPT to [Aviation MCP](https://aviation-mcp.org), a
public, read-only MCP server for aviation data from official and community sources, most complete for the U.S.: airports, runways,
navigation, airspace, instrument procedures, obstacles, aircraft characteristics, weather
and NOTAMs. It also covers worldwide Copernicus terrain and takeoff, landing, climb and
takeoff-limit calculations for
[these aircraft](https://github.com/RISCfuture/Aviation-MCP/blob/main/docs/aircraft.md). Every result names its source cycles,
provenance and coverage gaps. No account is needed.

## Contents

- `.mcp.json` (Claude) and `mcp.json` (OpenAI): the server at
  `https://aviation-mcp.org/mcp`.
- `skills/`: workflows that combine the tools.

| Skill | Use it for |
| --- | --- |
| `airport-briefing` | Runways, weather, NOTAMs, procedures, airspace and data currency |
| `notams-to-performance-inputs` | Turning NOTAMs into performance overrides |
| `performance-weather-for-time` | The weather a calculation uses at a given time, and worst cases |
| `ensemble-forecast` | How far ensemble model runs agree on wind, gusts, cloud, precipitation and temperature, and at what heights they put cloud and freezing, up to 15 days ahead |
| `takeoff-planning` | Ground run, total distance and correction factors |
| `landing-and-go-around` | Landing distance, and go-around or balked-landing and missed-approach climb versus terrain |
| `departure-climb-vs-terrain` | Out-climbing terrain and obstacles after takeoff |
| `performance-limits` | Maximum takeoff weight or OAT for each runway end |

## Install in Claude Code

```text
/plugin marketplace add RISCfuture/Aviation-MCP
/plugin install aviation-mcp@aviation-mcp
```

## Network access

Only `ensemble-forecast` runs code, on your computer or in your assistant's own environment: three
Python 3.9 scripts with no other dependencies. They send the coordinates and dates you ask about straight
to [Open-Meteo](https://open-meteo.com/), not through Aviation MCP, and use the free allowance for
non-commercial use of the internet address they run from.

## Limits

Aviation MCP is for research and pre-flight planning. It is not certified for navigation,
dispatch or obstacle clearance. Performance figures are not approved by the FAA, the aircraft
manufacturer or any supplement holder and are not for cockpit use.

- Privacy: <https://aviation-mcp.org/privacy/>
- Terms: <https://aviation-mcp.org/terms/>
- Support: <https://aviation-mcp.org/support/>

## License

MIT; see [LICENSE](LICENSE).
