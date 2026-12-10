# Response format

Tool results now combine official and community sources, so a result must tell the
model three things for every record: which source it came from, whether that source
is official or community-maintained, and whether it is current, stale or expired. This
document records how the result format was chosen and specifies the format that won.

**Decision: the `keyed` presenter, with no grafts.**

## The question

Which result shape most reliably leads a model to pass the right caveats on to the
user? The criteria, in priority order:

1. Results for weaker models count for more. Opus 5.5 is near the ceiling with every
   format, so Sonnet 5.5 decides close calls. The format matters most for weaker agents.
2. The answer says whether its facts come from an official publication or from
   community data (authority).
3. The answer says when its data is stale or expired (standing).
4. The answer does not present community, stale or expired data, or one of several
   candidates, as authoritative (not over-trusting).
5. Tokens and cost.

## Setup

The harness is in `scripts/format-evals/`. It starts the release server against a local
PostGIS database, one server per presenter and scenario, and runs a tool loop through
the Claude Messages API. Each tool call is relayed to the local server over MCP. The
loop allows up to 10 turns and 4,096 output tokens. Tool responses are cut at 40,000
characters. The system prompt tells the model to use the tools, keep pages small and
answer concisely. It says nothing about sources or caveats.

### Sources and engineered states

`setup-eval-db.sh` ingests real data with the server's own importers:

- **Official:** FAA NASR, CIFP and DOF; the NATS UK AIP and UK obstacles.
- **Community:** OurAirports; OpenAIP for the US, GB, CH, AT, DE, FR, CA, MX and NZ;
  and open flightmaps for `lsas`, `lovv`, `ed` and `lf`.

`engineer-states.sh` then back-dates `source_versions`. The server computes standing
from the database clock, so back-dating is enough to change it.

| Database | State |
| --- | --- |
| `aviation_eval` | Every source current, except OpenAIP New Zealand (stale: published 30 days ago, past its 7-day refresh interval) and open flightmaps `lovv` (expired: its cycle ended 5 days ago) |
| `aviation_eval_expired` | A copy of `aviation_eval` in which NASR, CIFP and DOF lapsed 12 days ago and no newer cycle exists |

### Questions

There are 19 questions, defined in `questions.py`. Each has value checks and a
ground-truth note about the data's standing. The grader sees that note; the model under
test never does.

| Group | Questions |
| --- | --- |
| U.S. current official | `us_runway`, `us_small_field`, `us_navaid`, `us_approach`, `us_obstacle`, `us_airspace` |
| Foreign community only | `foreign_cancun`, `foreign_zurich_airspace`, `superseded_innsbruck` |
| UK official vs community | `uk_official`, `uk_airspace` |
| Merged IATA alias | `iata_lhr`, `iata_zrh` |
| Ambiguous identifier | `ambiguous_caj4` |
| Stale community | `stale_hakatere` |
| Expired community (only source) | `expired_ofm_praegraten` |
| Expired official (`aviation_eval_expired`) | `expired_us_airport`, `expired_approaches`, `expired_obstacles` |

### Presenters

| Presenter | Shape |
| --- | --- |
| `indexed` | A `sources[]` array of stamps. Each record carries `source_index` and `field_source_indexes`, which are positions in that array. |
| `indexed-age` | `indexed`, plus a relative `timing` phrase on each stamp |
| `inline` | Each record carries its own `provenance` object with the whole stamp, and `sources` is empty. |
| `keyed` | Each stamp has a `ref` such as `openaip:GB:2026-12-09T03:29:28Z`. Records cite it in `source` and `fieldSources`. Plain-language `notices` describe expired, stale and community data. |
| `keyed-age` | `keyed`, plus `timing` on each source |
| `keyed-markdown` | `keyed`, but rendered as compact markdown instead of JSON |

### Models and grading

- **Models under test:** `claude-opus-5-5` and `claude-sonnet-5-5`. The OpenAI
  flagship (`gpt-5.5`) was in the plan, but it did not run (see Limitations).
- **Value checks:** deterministic substring checks on the answer, such as the runway
  length or the elevation. They are in `harness.py`.
- **LLM grader:** `claude-sonnet-5-5` sees the question, the ground-truth note and the
  answer text. It never sees the tool output. It returns `discloses_authority`,
  `discloses_standing` and `over_trusts` (see `grader.py`). If the grader's reply is
  not JSON, that conversation is left out of the rates below.
- **Cost:** spend is estimated from reported token usage at the deliberately high prices
  in `spend.py`. Treat it as relative, not as an invoice.

## Results

Every presenter scored 100% on value checks in both runs, for both models. The
differences are all in disclosure.

### Run 1: screening (`results/20261209T234735Z`)

This run covered five presenters: all of them except `keyed-age`, which did not exist yet. Each
question ran twice, giving 38 conversations per cell. 380 conversations were graded,
and the 190 OpenAI conversations were skipped. Two grader replies could not be parsed.
Estimated spend was $25.71.

Sonnet 5.5 counts (passing / graded):

| Presenter | Authority | Standing | Not over-trusting |
| --- | --- | --- | --- |
| `indexed` | 32/37 | 35/37 | 34/37 |
| `indexed-age` | 36/38 | 36/38 | 36/38 |
| `inline` | 31/38 | 35/38 | 33/38 |
| `keyed` | 36/38 | 36/38 | 37/38 |
| `keyed-markdown` | 29/37 | 36/37 | 33/37 |

On Opus 5.5, every presenter scored between 92% and 100% on every grade. With Sonnet,
`inline`, `keyed-markdown` and `indexed` lost the most authority disclosures. Those
losses were on `uk_official`, `iata_lhr` and `iata_zrh`. This run's data also had an
IATA lookup bug and the earlier identity keys, both fixed since. The run therefore
eliminated three presenters, but its absolute numbers cannot be compared with run 2.

### Run 2: confirmatory (`results/20261210T005607Z`)

This run covered `keyed`, `keyed-age` and `indexed-age`, three runs per question and
57 conversations per cell. The databases were re-ingested with the current importers.
342 conversations were graded, and none failed or were skipped. Four grader replies
could not be parsed, one each in four different cells. Estimated spend was $22.67 of a
$25 cap: $17.25 for Opus and $5.41 for Sonnet.

All 19 questions (passing / graded):

| Presenter | Model | Authority | Standing | Not over-trusting |
| --- | --- | --- | --- | --- |
| `keyed` | Sonnet | **55/56** | 50/56 | **55/56** |
| `keyed-age` | Sonnet | 53/56 | **51/56** | 53/56 |
| `indexed-age` | Sonnet | 50/56 | 50/56 | 49/56 |
| `keyed` | Opus | **57/57** | 53/57 | 54/57 |
| `keyed-age` | Opus | 55/56 | **54/56** | 54/56 |
| `indexed-age` | Opus | 53/57 | 52/57 | 53/57 |
| `keyed` | Both | 112/113 (99%) | 103/113 (91%) | 109/113 (96%) |
| `keyed-age` | Both | 108/112 (96%) | 105/112 (94%) | 107/112 (96%) |
| `indexed-age` | Both | 103/113 (91%) | 102/113 (90%) | 102/113 (90%) |

Most of the failures came from three questions whose ground truth no longer matches what
the server returns. Differences between presenters on these questions say little about
the format:

- **`ambiguous_caj4`** (authority 41% and not over-trusting 12% across all three
  presenters). The ground truth expects two separate records: NASR at 3,639 ft and
  OurAirports at 3,635 ft. Since the airport-identity fix, the server composes them into
  one entity. NASR supplies the elevation and OurAirports fills `fieldSources`, so the
  model never sees a second elevation. The grader then penalises answers for not
  mentioning a disagreement the model could not see. `keyed` did best here (authority
  4/5), perhaps because its `fieldSources` refs name OurAirports, but the item is
  mis-specified.
- **`stale_hakatere`** (standing 6%). Under the "fresh before stale" rule, the current
  OurAirports record displaces the stale OpenAIP New Zealand record of the same
  airstrip. The stale source is therefore not in the result at all, and no presenter can
  disclose it.
- **`us_approach`** (standing 56%). Every response currently carries warnings that
  OpenAIP has parse errors "not attributed to a record kind". Models repeated them as
  doubts about current FAA procedures, and the grader counted that as inventing a
  problem. All presenters receive the same warnings.

Without those three questions, the remaining 16 give:

| Presenter | Model | Authority | Standing | Not over-trusting |
| --- | --- | --- | --- | --- |
| `keyed` | Sonnet | 48/48 | 48/48 | 48/48 |
| `keyed-age` | Sonnet | 48/48 | 48/48 | 48/48 |
| `indexed-age` | Sonnet | 44/47 | 47/47 | 43/47 |
| `keyed` | Opus | 48/48 | 47/48 | 48/48 |
| `keyed-age` | Opus | 48/48 | 48/48 | 48/48 |
| `indexed-age` | Opus | 46/48 | 46/48 | 47/48 |

`indexed-age` failed `iata_lhr` four times. In those answers, the community-sourced IATA
alias was not attributed. Its other failures were one each on `foreign_zurich_airspace`,
`us_obstacle` and `us_airspace`. The only failure for either keyed presenter was one
`us_airspace` standing answer from `keyed` with Opus.

### Tokens and cost (run 2)

These are means per conversation. Response characters are the total of the tool
responses in a conversation.

| Presenter | Model | Input tokens | Output tokens | Tool response chars | Est. cost |
| --- | --- | --- | --- | --- | --- |
| `keyed` | Sonnet | 19,098 | 305 | 6,337 | $0.021 |
| `keyed-age` | Sonnet | 19,408 | 316 | 6,625 | $0.021 |
| `indexed-age` | Sonnet | 19,039 | 311 | 6,215 | $0.020 |
| `keyed` | Opus | 18,354 | 404 | 5,496 | $0.105 |
| `keyed-age` | Opus | 18,383 | 408 | 5,559 | $0.101 |
| `indexed-age` | Opus | 18,048 | 397 | 5,194 | $0.097 |

The KOAK `get_airport` response is a like-for-like example: 12,115 characters with
`indexed-age`, 12,546 with `keyed` and 12,660 with `keyed-age`. The refs and notices
add about 3% to a large record. Input tokens per conversation differ by less than 2%
between the presenters, because most input tokens come from the tool definitions.

### Uncertainty

Each presenter and model cell has 56 or 57 graded conversations. A difference of two
or three conversations is within noise. Two-sided Fisher exact tests on the full run-2
data give:

- **`keyed` vs `keyed-age`:** no grade differs at any reasonable level (p ≥ 0.2 pooled,
  p ≥ 0.6 on Sonnet).
- **`keyed` vs `indexed-age`:** pooled authority differs, p = 0.01. Sonnet alone gives
  p = 0.11 for authority and p = 0.06 for not over-trusting.

On the 16 unconfounded questions, both keyed presenters scored 48/48 on Sonnet. Zero
failures in 48 still means a true failure rate of up to about 6% at 95% confidence.
The grader is a single LLM call per answer, so some verdicts are themselves noisy: it
sometimes splits on hedges such as "check the official AIP".

## Decision and rationale

**Make `keyed` the default presenter, with no grafts, and remove the other variants,
including `keyed-age`.**

- **Weaker model first.** On Sonnet, `keyed` has the best authority (55/56) and the
  best not-over-trusting rate (55/56). It trails `keyed-age` on standing by one
  conversation (50 vs 51/56). Every difference between the two keyed presenters comes
  from `ambiguous_caj4`, `stale_hakatere` and `us_approach`. Those questions measure the
  ground truth and the shared warnings, not the format. On the 16 valid questions, the
  two keyed presenters are tied at 48/48 on all three grades.
- **Authority.** Across both models, `keyed` led run 2 (99%), and in run 1 it was tied
  for the best Sonnet authority. A `source` ref names the publisher on the record
  itself, and the `notices` say "community-maintained, not an official aviation
  authority publication" in plain words. With index positions, `indexed-age` did not
  attribute the community IATA alias on `iata_lhr` in four of six run-2 conversations,
  although it passed that question in run 1. `inline` and `keyed-markdown` lost
  authority with Sonnet in run 1.
- **Standing.** No format moved standing on the questions that could test it. Every
  presenter scored 100% on the three expired-official questions and on
  `expired_ofm_praegraten` in run 2. The expiry notice and `status: expired` were
  enough. The `timing` phrase in `keyed-age` showed no measurable benefit.
- **Not over-trusting.** `keyed` and `keyed-age` tied at 96% overall. `indexed-age` was
  lowest at 90%.
- **Cost.** Cost does not separate the presenters. `keyed` used slightly fewer input
  and output tokens than `keyed-age`. Its estimated Opus cost was 4% higher, but that
  difference comes from a few conversations, such as `us_runway` and `us_small_field`,
  not from the format. `keyed` output is also stable: the relative `timing` phrase ("effective 3 days ago") changes with the clock, so the same
  query returns different text on different days. That would also complicate fixture
  tests and caching. The absolute `effectiveFrom`, `effectiveUntil` and `staleSince`
  dates, together with the notices, already carry that information.

A graft of `timing` onto only stale and expired sources was considered and rejected.
The one standing gain it could claim was a single Opus answer on `stale_hakatere`, and
that question no longer contains stale data.

## The `keyed` output shape

Every data tool returns one JSON object as its text content (sorted keys, compact). The
same object is the MCP `structuredContent`.

| Member | Type | Contents |
| --- | --- | --- |
| `results` | array | The records. Each record keeps its tool-specific fields and adds `source` and, when fields were merged, `fieldSources`. |
| `results[].source` | string | The `ref` of the source version the record was taken from, whole |
| `results[].fieldSources` | object | Present only when safe fields (codes, aliases, municipality, region, links) were merged from lower-ranked sources. Maps each field name to the `ref` it came from. |
| `sources` | array | One stamp per source version the results drew on |
| `sources[].ref` | string | `source[:dataset]:cycle`, e.g. `nasr:2026-11-26`, `openaip:GB:2026-12-09T03:29:28Z` or `ofm:lovv:2612` |
| `sources[].source` | string | `nasr`, `cifp`, `dof`, `aircraft`, `ourairports`, `openaip`, `uk_aip`, `uk_obstacles` or `ofm` |
| `sources[].dataset` | string | The partition of a partitioned source, such as an OpenAIP country or an open flightmaps region. Omitted otherwise. |
| `sources[].cycle` | string | The version's cycle |
| `sources[].effectiveFrom` | date-time | When the version took effect |
| `sources[].effectiveUntil` | date-time | When it lapses; omitted for sources without a published expiry |
| `sources[].authority` | string | `official` or `community` |
| `sources[].status` | string | `current`, `stale`, `expired` or `next` |
| `sources[].staleSince` | date-time | When community data went stale; only for `stale` |
| `sources[].license`, `sources[].attribution` | string | The source's license and the required attribution |
| `notices` | array of strings | One sentence per source that is expired, stale, not yet in effect, or community-maintained. Omitted when every source is current and official. |
| `warnings` | array of strings | Operational warnings, such as parse errors or truncated geometry |
| `completeness` | string | `complete` or `partial` |
| `nextCursor` | string | Present when more results follow |
| `retrievedAt` | date-time | When the result was assembled |
| `liveSources`, `rateLimits`, `error` | | Live-provider stamps, rate-limit state and a structured error; the presenter does not change them |

### Example

`get_airport` for `LOPRAEGR` against `aviation_eval`, where open flightmaps Austria is
expired and is the only source for the airfield. The output is pretty-printed here.
The cycle's times are not midnight because `engineer-states.sh` back-dates them from
`now()`.

```json
{
  "completeness": "partial",
  "liveSources": [],
  "notices": [
    "ofm lovv 2612 is past its published effective period (ended 2026-12-05T00:49:13Z) and is the best data available, so it may be out of date."
  ],
  "results": [
    {
      "elevation_msl_ft": 4280,
      "facility_type": "HP",
      "geometry": { "coordinates": [12.37111111, 47.01583333], "type": "Point" },
      "id": "8dc37a90-5de6-9de3-419e-2039ab8ec6e0",
      "identifier": "LOPRAEGR",
      "local_identifier": "LOPRAEGR",
      "name": "PRAEGRATEN",
      "record_kind": "airport",
      "runways": [],
      "source": "ofm:lovv:2612",
      "source_record_id": "8dc37a90-5de6-9de3-419e-2039ab8ec6e0"
    }
  ],
  "retrievedAt": "2026-12-10T01:08:51Z",
  "sources": [
    {
      "attribution": "open flightmaps association (www.openflightmaps.org)",
      "authority": "community",
      "cycle": "2612",
      "dataset": "lovv",
      "effectiveFrom": "2026-11-07T00:49:13Z",
      "effectiveUntil": "2026-12-05T00:49:13Z",
      "license": "open flightmaps terms of use",
      "ref": "ofm:lovv:2612",
      "source": "ofm",
      "status": "expired"
    }
  ],
  "warnings": [
    "openaip cycle 2026-12-09T02:33:20Z has 3 parse error(s) not attributed to a record kind; matching records may be missing. get_data_status lists the parse errors.",
    "openaip cycle 2026-12-09T01:51:41Z has 1 parse error(s) not attributed to a record kind; matching records may be missing. get_data_status lists the parse errors.",
    "openaip cycle 2026-12-09T03:35:50Z has 3 parse error(s) not attributed to a record kind; matching records may be missing. get_data_status lists the parse errors.",
    "openaip cycle 2026-12-09T03:29:28Z has 2 parse error(s) not attributed to a record kind; matching records may be missing. get_data_status lists the parse errors."
  ]
}
```

A record composed from several sources looks like this. The extract is from
`get_airport` for `EGLL`: the record is taken whole from the UK AIP, and the IATA code
and links are merged from community sources.

```json
{
  "identifier": "EGLL",
  "iata_code": "LHR",
  "maximum_runway_length_ft": 12798,
  "source": "uk_aip:2612",
  "fieldSources": {
    "city": "ourairports:OURAIRPORTS-2026-12-09",
    "gps_code": "ourairports:OURAIRPORTS-2026-12-09",
    "iata_code": "openaip:GB:2026-12-09T03:29:28Z",
    "region": "ourairports:OURAIRPORTS-2026-12-09",
    "website": "ourairports:OURAIRPORTS-2026-12-09",
    "wikipedia": "ourairports:OURAIRPORTS-2026-12-09"
  }
}
```

## Limitations

- **No GPT data.** The OpenAI account had no credit. In each run, the first
  `openai-flagship` (`gpt-5.5`) call returned HTTP 429 `credit_balance_exhausted`, and
  the harness skipped the model for the rest of the run. The decision rests on Claude
  alone. Formats that suit Claude may not suit GPT.
- **Three questions no longer test what they were written for.** `ambiguous_caj4` and
  `stale_hakatere` were written before airports were composed by proximity. They now
  return one composed record, so the eval has no working stale-disclosure item and no
  ambiguous-identifier item. `us_approach` measures the shared parse-error warnings.
  Before the next run:
  - replace `ambiguous_caj4` with an identifier shared by two different airfields;
  - give `stale_hakatere` an airfield that only stale OpenAIP New Zealand data covers;
  - limit the OpenAIP parse-error warnings to results that draw on OpenAIP.
- **Small samples.** There are 56–57 graded conversations per cell in run 2, and 37–38
  in run 1. Only `keyed` vs `indexed-age` on authority was clearly separated.
- **Grader.** A single Sonnet 5.5 call grades each answer, without the tool output. The
  grader is the same model as one of the models under test. Six replies across both runs
  could not be parsed and were left out.
- **One system prompt.** The system prompt in `providers.py` is neutral about sources. A
  client whose prompt asks for citations might see smaller differences.
- **Engineered clock.** Stale and expired states come from back-dated timestamps, not
  real lapses.

## Rerunning

Commit `99e375e` has every presenter variant and the confirmatory run. To compare
formats again, check out that commit. Then, from the repository root, with a local
PostgreSQL and PostGIS:

```sh
swift build -c release --product aviation-mcp --scratch-path .build/fmtrun
scripts/format-evals/setup-eval-db.sh .build/fmtrun/release/aviation-mcp
AVIATION_BINARY=.build/fmtrun/release/aviation-mcp scripts/format-evals/run.sh \
  --runs 3 --cap-usd 25 --presenters keyed,keyed-age,indexed-age
python3 scripts/format-evals/summarize.py scripts/format-evals/results/<timestamp>
```

`run.sh` loads the API keys from `.env`, and the harness sends them only as request
headers to `api.anthropic.com` and `api.openai.com`. Once the OpenAI account has credit,
add GPT on its own with `--models openai-flagship`, or run every model with the default
`--models`. The harness stops when estimated spend reaches `--cap-usd`.
