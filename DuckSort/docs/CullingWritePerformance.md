# Local culling write performance

Run from the Swift package directory on an idle Mac.

```sh
DUCKSORT_BENCHMARK=1 swift test -c release --filter CullingWriteBenchmark
```

Run three times. The benchmark uses 5,000 local hard links to one synthetic
1×1 JPEG. Each trial rates two groups of 60 photos with no sidecars, then
picks the first group with cached metadata, then rates that group in one batch.
The input rates are targets. The test waits for the main actor between events.

Handler time covers synchronous key handling. Completion time runs from key
dispatch until the queued write returns to the main actor. It includes scheduling
delays. The disk probe checks the previous edit before each subsequent key.
All final ratings and picks are verified. This measures neither screen refresh
nor durability across power loss. Existing files in this test are small
DuckSort packets. Large third-party documents need separate testing.

## Regex baseline

Commit `8e9ab06`, local release build. Each cell lists trials in order.
Times are milliseconds. Both versions use atomic sidecar replacement.

| Workload | Handler p95 | Completion median | Completion p95 | Maximum completion | Previous edit missing at next key |
| --- | --- | --- | --- | --- | --- |
| New rating, 10/s | 6.8 / 7.0 / 7.1 | 27.3 / 21.4 / 25.4 | 33.2 / 34.3 / 78.7 | 70.5 / 74.3 / 186.9 | 0 + 0 + 2 of 177 |
| New rating, 30/s | 2.6 / 4.3 / 4.9 | 18.4 / 21.0 / 25.8 | 22.3 / 66.6 / 74.7 | 23.9 / 74.3 / 90.7 | 0 + 5 + 10 of 177 |
| Existing pick, 30/s | 3.0 / 3.4 / 4.2 | 19.4 / 18.5 / 21.8 | 25.1 / 26.8 / 30.1 | 68.6 / 64.7 / 33.6 | 1 + 1 + 0 of 177 |

The 60-photo batch took 62.9 / 40.9 / 64.8 ms to complete.
Final single-photo drain times ranged from 16.2 to 24.2 ms.

## First XML implementation

Commit `6a8cfd2`. This version indexed the input and rebuilt the index to
validate every changed packet. These trials followed the first release build.
The 30/s results prompted another comparison with alternating builds.

| Workload | Handler p95 | Completion median | Completion p95 | Maximum completion | Previous edit missing at next key |
| --- | --- | --- | --- | --- | --- |
| New rating, 10/s | 6.1 / 5.7 / 6.2 | 23.0 / 28.2 / 30.2 | 30.9 / 53.7 / 83.7 | 78.5 / 88.3 / 181.7 | 0 + 0 + 3 of 177 |
| New rating, 30/s | 5.3 / 6.2 / 5.3 | 25.2 / 33.8 / 24.9 | 117.9 / 94.7 / 78.9 | 149.7 / 104.3 / 91.3 | 25 + 23 + 11 of 177 |
| Existing pick, 30/s | 4.7 / 5.0 / 4.6 | 24.0 / 31.9 / 22.5 | 77.7 / 83.2 / 74.8 | 88.1 / 101.6 / 83.6 | 8 + 21 + 9 of 177 |

The 60-photo batch took 64.1 / 92.5 / 42.0 ms to complete.
Final single-photo drain times ranged from 16.8 to 53.7 ms.

## Alternating release builds

I built the original benchmark commit in a separate directory and alternated
one regex run with one XML run three times on the same machine. Both versions
ran the same benchmark source. Each build passed the sidecar readback checks.
The final XML version validates output without rebuilding the source index.
It also validates new packets, so the new-rating workload exercises XML
validation but only the pick and batch workloads edit existing XML.

### Regex rerun at `8e9ab06`

| Workload | Handler p95 | Completion median | Completion p95 | Maximum completion | Previous edit missing at next key |
| --- | --- | --- | --- | --- | --- |
| New rating, 10/s | 6.5 / 5.4 / 7.6 | 30.2 / 34.3 / 26.4 | 91.9 / 53.0 / 36.9 | 173.7 / 140.2 / 86.9 | 3 + 1 + 0 of 177 |
| New rating, 30/s | 4.7 / 5.1 / 3.2 | 25.8 / 60.0 / 19.7 | 65.9 / 79.7 / 27.6 | 84.0 / 86.1 / 63.6 | 7 + 30 + 1 of 177 |
| Existing pick, 30/s | 5.0 / 5.3 / 3.1 | 32.0 / 31.7 / 21.3 | 79.8 / 85.5 / 25.4 | 129.5 / 89.2 / 29.1 | 19 + 14 + 0 of 177 |

The 60-photo batch took 78.0 / 65.9 / 43.7 ms to complete.
Final single-photo drain times ranged from 16.3 to 33.8 ms.

### XML at `3f1e1fb`

| Workload | Handler p95 | Completion median | Completion p95 | Maximum completion | Previous edit missing at next key |
| --- | --- | --- | --- | --- | --- |
| New rating, 10/s | 5.0 / 6.6 / 7.1 | 34.6 / 30.0 / 27.0 | 46.9 / 43.6 / 35.5 | 199.0 / 74.1 / 65.7 | 1 + 0 + 0 of 177 |
| New rating, 30/s | 5.2 / 5.4 / 5.2 | 65.5 / 21.4 / 26.0 | 109.0 / 45.0 / 70.0 | 114.8 / 123.6 / 85.2 | 32 + 3 + 9 of 177 |
| Existing pick, 30/s | 4.7 / 3.6 / 4.8 | 29.7 / 21.6 / 25.1 | 78.3 / 30.4 / 64.4 | 90.0 / 60.4 / 76.6 | 18 + 2 + 6 of 177 |

The 60-photo batch took 90.8 / 43.3 / 76.3 ms to complete.
Final single-photo drain times ranged from 18.7 to 47.1 ms.

### Interpretation

At 10 ratings per second the median of the three completion medians was
30.2 ms for regex and 30.0 ms for XML. One prior rating was still pending in
177 probes for XML, compared with four for regex. At the 30/s target the
previous edit was still pending for 44 new ratings and 26 picks with XML,
compared with 38 and 33 with regex. The XML batch was slower in two trials.
The run-to-run variation is large. These results support keeping XML for
interactive editing and do not establish a consistent speed advantage.

The benchmark probes the previous sidecar using each version's reader, so
it includes read overhead in the achieved input rate. Completion includes
main actor scheduling and other queued work. The longest XML completion
was 199 ms. A crash during a pending edit can still lose that edit.
