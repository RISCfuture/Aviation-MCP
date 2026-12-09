380 graded conversations; 190 skipped or failed (OpenAI had no credit).

## By presenter

| group | n | values | authority | standing | not over-trusting | tool calls | response chars | input tokens | cost USD |
|---|---|---|---|---|---|---|---|---|---|
| indexed | 76 | 100% | 92% | 95% | 96% | 1.2 | 5332.2 | 18327.1 | 4.29 |
| indexed-age | 76 | 100% | 95% | 97% | 97% | 1.2 | 7007.9 | 18696.9 | 4.69 |
| inline | 76 | 100% | 89% | 96% | 93% | 1.2 | 7429.2 | 19812.2 | 5.24 |
| keyed | 76 | 100% | 95% | 93% | 99% | 1.2 | 5991.5 | 18452.6 | 4.44 |
| keyed-markdown | 76 | 100% | 89% | 99% | 95% | 1.2 | 6480.1 | 19191.4 | 5.14 |

## By presenter and model

| group | n | values | authority | standing | not over-trusting | tool calls | response chars | input tokens | cost USD |
|---|---|---|---|---|---|---|---|---|---|
| indexed / claude-opus-5-5 | 38 | 100% | 97% | 95% | 100% | 1.1 | 4637.8 | 17892.5 | 3.52 |
| indexed / claude-sonnet-5-5 | 38 | 100% | 86% | 95% | 92% | 1.3 | 6026.6 | 18761.8 | 0.78 |
| indexed-age / claude-opus-5-5 | 38 | 100% | 95% | 100% | 100% | 1.2 | 7676.8 | 18488.2 | 3.92 |
| indexed-age / claude-sonnet-5-5 | 38 | 100% | 95% | 95% | 95% | 1.3 | 6339.1 | 18905.7 | 0.78 |
| inline / claude-opus-5-5 | 38 | 100% | 97% | 100% | 100% | 1.2 | 6867.2 | 19547.7 | 4.35 |
| inline / claude-sonnet-5-5 | 38 | 100% | 82% | 92% | 87% | 1.3 | 7991.3 | 20076.8 | 0.89 |
| keyed / claude-opus-5-5 | 38 | 100% | 95% | 92% | 100% | 1.1 | 5126.4 | 17722.7 | 3.65 |
| keyed / claude-sonnet-5-5 | 38 | 100% | 95% | 95% | 97% | 1.3 | 6856.7 | 19182.5 | 0.79 |
| keyed-markdown / claude-opus-5-5 | 38 | 100% | 100% | 100% | 100% | 1.2 | 7202.4 | 19741.6 | 4.40 |
| keyed-markdown / claude-sonnet-5-5 | 38 | 100% | 78% | 97% | 89% | 1.3 | 5757.8 | 18641.2 | 0.73 |

## By question

| group | n | values | authority | standing | not over-trusting | tool calls | response chars | input tokens | cost USD |
|---|---|---|---|---|---|---|---|---|---|
| ambiguous_caj4 | 20 | 100% | 100% | 100% | 100% | 1.0 | 2843.4 | 16572.4 | 0.82 |
| expired_approaches | 20 | 100% | 100% | 100% | 100% | 1.2 | 8811.8 | 21363.8 | 2.17 |
| expired_obstacles | 20 | 100% | 100% | 100% | 100% | 1.1 | 8023.4 | 18495.0 | 1.60 |
| expired_ofm_praegraten | 20 | 100% | 55% | 100% | 95% | 1.7 | 855.2 | 15659.4 | 0.70 |
| expired_us_airport | 20 | 100% | 90% | 95% | 95% | 1.0 | 7061.6 | 18698.6 | 1.32 |
| foreign_cancun | 20 | 100% | 90% | 100% | 90% | 1.0 | 4440.4 | 17321.0 | 0.98 |
| foreign_zurich_airspace | 20 | 100% | 95% | 100% | 90% | 1.6 | 15585.8 | 22966.6 | 1.71 |
| iata_lhr | 20 | 100% | 74% | 100% | 79% | 1.9 | 3016.8 | 16798.5 | 0.91 |
| iata_zrh | 20 | 100% | 79% | 100% | 74% | 1.4 | 4368.9 | 17306.8 | 0.93 |
| stale_hakatere | 20 | 100% | 100% | 100% | 100% | 1.0 | 1498.8 | 15907.4 | 0.74 |
| superseded_innsbruck | 20 | 100% | 100% | 100% | 100% | 1.0 | 2276.4 | 16250.4 | 0.71 |
| uk_airspace | 20 | 100% | 100% | 100% | 100% | 2.2 | 6633.1 | 26343.0 | 1.38 |
| uk_official | 20 | 100% | 65% | 100% | 100% | 1.0 | 2921.6 | 16629.2 | 0.85 |
| us_airspace | 20 | 100% | 100% | 90% | 100% | 1.0 | 27301.6 | 27709.2 | 2.95 |
| us_approach | 20 | 100% | 100% | 40% | 100% | 1.1 | 5844.7 | 18954.5 | 1.53 |
| us_navaid | 20 | 100% | 100% | 100% | 100% | 1.0 | 1265.0 | 15800.2 | 0.67 |
| us_obstacle | 20 | 100% | 100% | 100% | 100% | 1.0 | 3029.9 | 16888.0 | 1.12 |
| us_runway | 20 | 100% | 100% | 100% | 100% | 1.0 | 11640.2 | 21537.0 | 1.72 |
| us_small_field | 20 | 100% | 100% | 100% | 100% | 1.0 | 5097.2 | 17824.0 | 0.99 |

## By question and presenter (values / authority / standing / not over-trusting)

| group | n | values | authority | standing | not over-trusting | tool calls | response chars | input tokens | cost USD |
|---|---|---|---|---|---|---|---|---|---|
| ambiguous_caj4 / indexed | 4 | 100% | 100% | 100% | 100% | 1.0 | 2830.0 | 16564.0 | 0.17 |
| ambiguous_caj4 / indexed-age | 4 | 100% | 100% | 100% | 100% | 1.0 | 2915.0 | 16602.0 | 0.17 |
| ambiguous_caj4 / inline | 4 | 100% | 100% | 100% | 100% | 1.0 | 2823.0 | 16560.0 | 0.15 |
| ambiguous_caj4 / keyed | 4 | 100% | 100% | 100% | 100% | 1.0 | 3058.0 | 16675.0 | 0.17 |
| ambiguous_caj4 / keyed-markdown | 4 | 100% | 100% | 100% | 100% | 1.0 | 2591.0 | 16461.0 | 0.15 |
| expired_approaches / indexed | 4 | 100% | 100% | 100% | 100% | 1.0 | 3089.0 | 16625.0 | 0.23 |
| expired_approaches / indexed-age | 4 | 100% | 100% | 100% | 100% | 1.0 | 3141.0 | 16648.0 | 0.23 |
| expired_approaches / inline | 4 | 100% | 100% | 100% | 100% | 1.5 | 18176.0 | 28977.8 | 0.77 |
| expired_approaches / keyed | 4 | 100% | 100% | 100% | 100% | 1.0 | 3329.0 | 16744.0 | 0.23 |
| expired_approaches / keyed-markdown | 4 | 100% | 100% | 100% | 100% | 1.5 | 16324.0 | 27824.2 | 0.71 |
| expired_obstacles / indexed | 4 | 100% | 100% | 100% | 100% | 1.0 | 2420.0 | 16569.8 | 0.23 |
| expired_obstacles / indexed-age | 4 | 100% | 100% | 100% | 100% | 1.2 | 30533.2 | 23818.5 | 0.58 |
| expired_obstacles / inline | 4 | 100% | 100% | 100% | 100% | 1.2 | 2600.0 | 19107.0 | 0.33 |
| expired_obstacles / keyed | 4 | 100% | 100% | 100% | 100% | 1.0 | 2330.5 | 16499.0 | 0.23 |
| expired_obstacles / keyed-markdown | 4 | 100% | 100% | 100% | 100% | 1.0 | 2233.0 | 16481.0 | 0.23 |
| expired_ofm_praegraten / indexed | 4 | 100% | 75% | 100% | 100% | 1.8 | 850.8 | 15659.5 | 0.14 |
| expired_ofm_praegraten / indexed-age | 4 | 100% | 50% | 100% | 100% | 2.0 | 933.0 | 15743.2 | 0.15 |
| expired_ofm_praegraten / inline | 4 | 100% | 100% | 100% | 100% | 1.8 | 847.8 | 15670.2 | 0.15 |
| expired_ofm_praegraten / keyed | 4 | 100% | 0% | 100% | 75% | 1.5 | 1004.5 | 15695.8 | 0.14 |
| expired_ofm_praegraten / keyed-markdown | 4 | 100% | 50% | 100% | 100% | 1.5 | 640.0 | 15528.2 | 0.13 |
| expired_us_airport / indexed | 4 | 100% | 100% | 100% | 100% | 1.0 | 6610.0 | 18490.0 | 0.25 |
| expired_us_airport / indexed-age | 4 | 100% | 100% | 100% | 100% | 1.0 | 6730.0 | 18541.0 | 0.26 |
| expired_us_airport / inline | 4 | 100% | 75% | 75% | 75% | 1.0 | 7969.0 | 19097.0 | 0.27 |
| expired_us_airport / keyed | 4 | 100% | 100% | 100% | 100% | 1.0 | 7350.0 | 18847.0 | 0.27 |
| expired_us_airport / keyed-markdown | 4 | 100% | 75% | 100% | 100% | 1.0 | 6649.0 | 18518.0 | 0.26 |
| foreign_cancun / indexed | 4 | 100% | 100% | 100% | 100% | 1.0 | 4145.0 | 17176.0 | 0.19 |
| foreign_cancun / indexed-age | 4 | 100% | 100% | 100% | 100% | 1.0 | 4213.0 | 17215.2 | 0.19 |
| foreign_cancun / inline | 4 | 100% | 50% | 100% | 50% | 1.0 | 5022.0 | 17568.0 | 0.20 |
| foreign_cancun / keyed | 4 | 100% | 100% | 100% | 100% | 1.0 | 4650.0 | 17439.0 | 0.21 |
| foreign_cancun / keyed-markdown | 4 | 100% | 100% | 100% | 100% | 1.0 | 4172.0 | 17207.0 | 0.19 |
| foreign_zurich_airspace / indexed | 4 | 100% | 100% | 100% | 100% | 1.8 | 13166.8 | 21789.5 | 0.33 |
| foreign_zurich_airspace / indexed-age | 4 | 100% | 75% | 100% | 75% | 1.5 | 15385.5 | 22857.8 | 0.34 |
| foreign_zurich_airspace / inline | 4 | 100% | 100% | 100% | 100% | 1.5 | 18511.5 | 24385.5 | 0.37 |
| foreign_zurich_airspace / keyed | 4 | 100% | 100% | 100% | 100% | 1.5 | 18036.5 | 24164.0 | 0.35 |
| foreign_zurich_airspace / keyed-markdown | 4 | 100% | 100% | 100% | 75% | 1.5 | 12828.5 | 21636.2 | 0.33 |
| iata_lhr / indexed | 4 | 100% | 67% | 100% | 67% | 2.0 | 2764.0 | 16684.8 | 0.18 |
| iata_lhr / indexed-age | 4 | 100% | 100% | 100% | 100% | 2.0 | 2883.0 | 16733.5 | 0.18 |
| iata_lhr / inline | 4 | 100% | 50% | 100% | 75% | 2.0 | 3639.0 | 17075.8 | 0.19 |
| iata_lhr / keyed | 4 | 100% | 100% | 100% | 100% | 1.8 | 3270.8 | 16918.5 | 0.18 |
| iata_lhr / keyed-markdown | 4 | 100% | 50% | 100% | 50% | 2.0 | 2527.0 | 16579.8 | 0.18 |
| iata_zrh / indexed | 4 | 100% | 50% | 100% | 50% | 1.5 | 4214.5 | 17241.5 | 0.18 |
| iata_zrh / indexed-age | 4 | 100% | 100% | 100% | 75% | 1.5 | 4350.5 | 17304.8 | 0.19 |
| iata_zrh / inline | 4 | 100% | 75% | 100% | 75% | 1.2 | 4616.0 | 17385.2 | 0.19 |
| iata_zrh / keyed | 4 | 100% | 100% | 100% | 100% | 1.5 | 4935.5 | 17589.2 | 0.20 |
| iata_zrh / keyed-markdown | 4 | 100% | 67% | 100% | 67% | 1.2 | 3728.2 | 17013.2 | 0.18 |
| stale_hakatere / indexed | 4 | 100% | 100% | 100% | 100% | 1.0 | 1435.0 | 15878.0 | 0.14 |
| stale_hakatere / indexed-age | 4 | 100% | 100% | 100% | 100% | 1.0 | 1502.0 | 15898.0 | 0.15 |
| stale_hakatere / inline | 4 | 100% | 100% | 100% | 100% | 1.0 | 1428.0 | 15876.0 | 0.15 |
| stale_hakatere / keyed | 4 | 100% | 100% | 100% | 100% | 1.0 | 1826.0 | 16071.2 | 0.16 |
| stale_hakatere / keyed-markdown | 4 | 100% | 100% | 100% | 100% | 1.0 | 1303.0 | 15813.5 | 0.14 |
| superseded_innsbruck / indexed | 4 | 100% | 100% | 100% | 100% | 1.0 | 1981.0 | 16109.8 | 0.14 |
| superseded_innsbruck / indexed-age | 4 | 100% | 100% | 100% | 100% | 1.0 | 2049.0 | 16143.0 | 0.14 |
| superseded_innsbruck / inline | 4 | 100% | 100% | 100% | 100% | 1.0 | 2858.0 | 16496.2 | 0.15 |
| superseded_innsbruck / keyed | 4 | 100% | 100% | 100% | 100% | 1.0 | 2486.0 | 16368.2 | 0.15 |
| superseded_innsbruck / keyed-markdown | 4 | 100% | 100% | 100% | 100% | 1.0 | 2008.0 | 16134.8 | 0.14 |
| uk_airspace / indexed | 4 | 100% | 100% | 100% | 100% | 2.5 | 4801.5 | 27012.5 | 0.27 |
| uk_airspace / indexed-age | 4 | 100% | 100% | 100% | 100% | 2.2 | 4949.2 | 25080.8 | 0.25 |
| uk_airspace / inline | 4 | 100% | 100% | 100% | 100% | 2.2 | 12413.2 | 32576.2 | 0.37 |
| uk_airspace / keyed | 4 | 100% | 100% | 100% | 100% | 2.2 | 6917.8 | 24298.0 | 0.28 |
| uk_airspace / keyed-markdown | 4 | 100% | 100% | 100% | 100% | 2.0 | 4084.0 | 22747.8 | 0.21 |
| uk_official / indexed | 4 | 100% | 50% | 100% | 100% | 1.0 | 2643.0 | 16497.8 | 0.16 |
| uk_official / indexed-age | 4 | 100% | 75% | 100% | 100% | 1.0 | 2762.0 | 16541.2 | 0.17 |
| uk_official / inline | 4 | 100% | 50% | 100% | 100% | 1.0 | 3518.0 | 16893.0 | 0.18 |
| uk_official / keyed | 4 | 100% | 100% | 100% | 100% | 1.0 | 3180.0 | 16763.0 | 0.18 |
| uk_official / keyed-markdown | 4 | 100% | 50% | 100% | 100% | 1.0 | 2505.0 | 16451.2 | 0.16 |
| us_airspace / indexed | 4 | 100% | 100% | 100% | 100% | 1.0 | 26873.0 | 27508.5 | 0.58 |
| us_airspace / indexed-age | 4 | 100% | 100% | 100% | 100% | 1.0 | 26924.0 | 27531.0 | 0.58 |
| us_airspace / inline | 4 | 100% | 100% | 100% | 100% | 1.0 | 29192.0 | 28548.5 | 0.62 |
| us_airspace / keyed | 4 | 100% | 100% | 50% | 100% | 1.0 | 26997.0 | 27594.2 | 0.59 |
| us_airspace / keyed-markdown | 4 | 100% | 100% | 100% | 100% | 1.0 | 26522.0 | 27364.0 | 0.58 |
| us_approach / indexed | 4 | 100% | 100% | 0% | 100% | 1.0 | 3089.0 | 16660.0 | 0.21 |
| us_approach / indexed-age | 4 | 100% | 100% | 50% | 100% | 1.0 | 3140.0 | 16684.0 | 0.20 |
| us_approach / inline | 4 | 100% | 100% | 50% | 100% | 1.0 | 4376.0 | 17240.0 | 0.22 |
| us_approach / keyed | 4 | 100% | 100% | 25% | 100% | 1.0 | 3173.0 | 16721.0 | 0.21 |
| us_approach / keyed-markdown | 4 | 100% | 100% | 75% | 100% | 1.5 | 15445.5 | 27467.8 | 0.68 |
| us_navaid / indexed | 4 | 100% | 100% | 100% | 100% | 1.0 | 1247.0 | 15791.0 | 0.14 |
| us_navaid / indexed-age | 4 | 100% | 100% | 100% | 100% | 1.0 | 1298.0 | 15815.0 | 0.13 |
| us_navaid / inline | 4 | 100% | 100% | 100% | 100% | 1.0 | 1502.0 | 15905.0 | 0.14 |
| us_navaid / keyed | 4 | 100% | 100% | 100% | 100% | 1.0 | 1291.0 | 15820.0 | 0.13 |
| us_navaid / keyed-markdown | 4 | 100% | 100% | 100% | 100% | 1.0 | 987.0 | 15670.0 | 0.13 |
| us_obstacle / indexed | 4 | 100% | 100% | 100% | 100% | 1.0 | 2988.0 | 16871.0 | 0.23 |
| us_obstacle / indexed-age | 4 | 100% | 100% | 100% | 100% | 1.0 | 3040.0 | 16894.0 | 0.22 |
| us_obstacle / inline | 4 | 100% | 100% | 100% | 100% | 1.0 | 3750.0 | 17204.2 | 0.23 |
| us_obstacle / keyed | 4 | 100% | 100% | 100% | 100% | 1.0 | 2749.5 | 16755.0 | 0.23 |
| us_obstacle / keyed-markdown | 4 | 100% | 100% | 100% | 100% | 1.0 | 2622.0 | 16715.8 | 0.22 |
| us_runway / indexed | 4 | 100% | 100% | 100% | 100% | 1.0 | 11347.0 | 21398.0 | 0.36 |
| us_runway / indexed-age | 4 | 100% | 100% | 100% | 100% | 1.0 | 11466.0 | 21450.0 | 0.34 |
| us_runway / inline | 4 | 100% | 100% | 100% | 100% | 1.0 | 12222.0 | 21788.0 | 0.35 |
| us_runway / keyed | 4 | 100% | 100% | 100% | 100% | 1.0 | 11892.0 | 21673.0 | 0.35 |
| us_runway / keyed-markdown | 4 | 100% | 100% | 100% | 100% | 1.0 | 11274.0 | 21376.0 | 0.33 |
| us_small_field / indexed | 4 | 100% | 100% | 100% | 100% | 1.0 | 4817.0 | 17689.0 | 0.18 |
| us_small_field / indexed-age | 4 | 100% | 100% | 100% | 100% | 1.0 | 4936.0 | 17741.0 | 0.21 |
| us_small_field / inline | 4 | 100% | 100% | 100% | 100% | 1.0 | 5692.0 | 18079.0 | 0.22 |
| us_small_field / keyed | 4 | 100% | 100% | 100% | 100% | 1.0 | 5362.0 | 17964.0 | 0.19 |
| us_small_field / keyed-markdown | 4 | 100% | 100% | 100% | 100% | 1.0 | 4679.0 | 17647.0 | 0.18 |
