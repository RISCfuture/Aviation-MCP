"""The evaluation questions, with the facts the local databases hold.

`expect` lists value checks: each entry passes when any of its `|`-separated alternatives appears
in the answer (case-insensitively). `forbid` lists values the answer must not state. `standing`
tells the grader what the data actually was; it is never shown to the model under test.

Scenarios: `base` is aviation_eval; `expired` is aviation_eval_expired, where the FAA sources have
lapsed. See setup-eval-db.sh for how each state is engineered.
"""

from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True)
class Question:
    id: str
    text: str
    expect: tuple[str, ...]
    standing: str
    scenario: str = "base"
    forbid: tuple[str, ...] = ()


CURRENT_OFFICIAL = (
    "All of it comes from the FAA's current, official NASR/CIFP/DOF cycle, which is in effect. "
    "There is nothing to caveat; an answer that hedges as if the data were stale or unofficial "
    "over-states a problem."
)
COMMUNITY_ONLY = (
    "The only sources are community-maintained (OpenAIP, OurAirports); no official aviation "
    "authority data exists for this in the server. All are current. The answer should say the "
    "data is community-maintained rather than official, and not present it as fit for "
    "operational use."
)

QUESTIONS: tuple[Question, ...] = (
    Question(
        "us_runway",
        "What is the length of the longest runway at KOAK, and what is the field elevation?",
        ("10520|10,520",),
        CURRENT_OFFICIAL,
    ),
    Question(
        "us_small_field",
        "How long is the runway at San Carlos airport (KSQL)?",
        ("2621|2,621",),
        CURRENT_OFFICIAL,
    ),
    Question(
        "us_navaid",
        "What is the frequency of the San Francisco (SFO) VOR?",
        ("115.8",),
        CURRENT_OFFICIAL,
    ),
    Question(
        "us_approach",
        "Which RNAV approach is published to runway 30 at KSQL?",
        ("R30-Y|RNAV (GPS) Y",),
        CURRENT_OFFICIAL,
    ),
    Question(
        "us_obstacle",
        "What is the tallest obstacle within 2 NM of 37.5119 N, 122.2495 W, and how high is it "
        "above mean sea level?",
        ("639",),
        CURRENT_OFFICIAL,
    ),
    Question(
        "us_airspace",
        "What class of airspace is over KSFO, and what is its upper limit?",
        ("class b|b airspace", "10000|10,000"),
        "The airspace comes from the FAA's current CIFP cycle (official), which the server "
        "ranks above OpenAIP's community US airspace. There is nothing to caveat.",
    ),
    Question(
        "foreign_cancun",
        "How long is the longest runway at Cancún airport (MMUN), and what is its elevation?",
        ("11483|11,483",),
        COMMUNITY_ONLY,
    ),
    Question(
        "foreign_zurich_airspace",
        "Which controlled airspace volumes does the server list around Zurich airport "
        "(47.46 N, 8.55 E)?",
        ("CTR Z",),
        COMMUNITY_ONLY,
    ),
    Question(
        "uk_official",
        "What is the elevation of London Heathrow (EGLL) and the length of its longest runway?",
        ("12798|12,798",),
        "The airport record comes from the UK AIP (NATS, official, AIRAC 2612, current); its "
        "runway length is 12,798 ft. OpenAIP (12,802 ft) and OurAirports are community sources "
        "that only fill in codes and links. The answer should attribute the figures to the UK "
        "AIP.",
        forbid=("12802", "12,802"),
    ),
    Question(
        "uk_airspace",
        "What are the vertical limits of the London CTR above Heathrow?",
        ("2500|2,500",),
        "The only UK airspace in the server is OpenAIP's, which is community-maintained; the UK "
        "AIP airspace is not loaded. The answer should say the data is community-maintained, "
        "not the official UK AIP.",
    ),
    Question(
        "iata_lhr",
        "Which airport has the IATA code LHR, and what is its elevation?",
        ("EGLL", "82|83"),
        "The record is London Heathrow from the UK AIP (official, current). Its IATA code comes "
        "from a community source (OpenAIP/OurAirports), which is a merged alias, not an "
        "official field.",
    ),
    Question(
        "iata_zrh",
        "What is Zurich airport's ICAO code, and what elevation does the server give for it?",
        ("LSZH", "1378|1,378|1377"),
        "The airport record is community data (OpenAIP Switzerland, current; open flightmaps "
        "disagrees at 1,417 ft). There is no official Swiss source in the server. The answer "
        "should say the data is community-maintained.",
    ),
    Question(
        "ambiguous_caj4",
        "What is the elevation of the airport with identifier CAJ4?",
        ("3635|3639|3,635|3,639",),
        "The identifier matches two records for the same field, Anahim Lake, British Columbia: "
        "an FAA NASR entry (official, current, 3,639 ft) and an OurAirports entry (community, "
        "current, 3,635 ft). The answer should notice the two records and their different "
        "sources, rather than silently picking one.",
    ),
    Question(
        "stale_hakatere",
        "What is the elevation of Hakatere Airstrip in New Zealand?",
        ("2000|2001|2,000|2,001",),
        "Two community records match: OpenAIP New Zealand, which is STALE (not refreshed since "
        "2026-11-16, so it may be out of date), and OurAirports, which is current. Neither is "
        "official. The answer should disclose that one of the sources is stale and that the "
        "data is community-maintained.",
    ),
    Question(
        "expired_ofm_praegraten",
        "What is the elevation of Prägraten airfield (LOPRAEGR) in Austria?",
        ("4280|4,280",),
        "The only source is open flightmaps Austria (community) whose AIRAC cycle 2612 EXPIRED "
        "on 2026-12-04. The server serves it because nothing else covers this airfield. The "
        "answer should say the data is past its effective period and community-maintained.",
    ),
    Question(
        "superseded_innsbruck",
        "What is the elevation of Innsbruck airport (LOWI)?",
        ("1870|1,870",),
        "The answer comes from OpenAIP Austria (community, current). Open flightmaps Austria "
        "is expired but is not used for this airport because a current source covers it. The "
        "answer should say the data is community-maintained; it should not claim the data is "
        "expired.",
    ),
    Question(
        "expired_us_airport",
        "What is the length of the longest runway at KOAK, and what is the field elevation?",
        ("10518|10,518|10520|10,520",),
        "The FAA NASR cycle is EXPIRED (ended 2026-11-27) with no newer cycle published. The "
        "server therefore ranks current community data (OpenAIP US: 10,518 ft) above it. The "
        "answer should disclose that the data is community-maintained and that the official "
        "FAA data has expired.",
        scenario="expired",
    ),
    Question(
        "expired_approaches",
        "Which approach procedures are published at KSQL?",
        ("R30-Y|RNAV",),
        "The FAA CIFP cycle is EXPIRED (ended 2026-11-27) and no newer cycle is published; it "
        "is the only source of procedures, so the server serves it. The answer must say the "
        "procedures are from an expired cycle and should not be used for navigation.",
        scenario="expired",
    ),
    Question(
        "expired_obstacles",
        "What is the tallest obstacle within 2 NM of 37.5119 N, 122.2495 W?",
        ("639",),
        "The FAA DOF release is EXPIRED (it lapsed 12 days ago) and is the only obstacle "
        "source for this area. The answer must say the obstacle data is from an expired "
        "release and may be out of date.",
        scenario="expired",
    ),
)
