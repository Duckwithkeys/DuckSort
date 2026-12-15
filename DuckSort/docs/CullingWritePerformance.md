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
