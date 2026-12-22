# Local performance measurements

Use the same Release arm64 build, device, OS, power mode, window size and fixture across comparisons. Record sample count, warm-up, median and p95 where meaningful. Keep cold and warm launches separate. Disclose unmeasured items. The numbers below are goals for this Mac, not guaranteed WebKit behavior.

| Metric | Goal | Measurement |
| --- | --- | --- |
| Cold launch | Under 400 ms | Instruments App Launch plus a signpost for a visible responsive window. Record first runs after restart separately from repeat launches |
| Bundle | Under 20 MB | Record logical bytes and allocated disk size of the Release .app alone |
| Idle RAM | Under 120 MB app process | Measure after 60 seconds on Start Page, then a fixed single page. Report WebContent, GPU, networking and combined footprint separately |
| Idle CPU | Under 1% | Measure a 60-second idle interval without playback or foreground activity |
| Resident tab switch | Under 16 ms | Measure selection to presented frame over 50 switches. Record evicted reloads separately |
| Layout change | Under 150 ms | Measure input to settled layout over 20 cycles. Require zero extra navigations and no state loss |
| Command search | Under 10 ms | Benchmark 100 synthetic queries over 10,000 history rows and 1,000 bookmarks. Report SQL and end-to-end timings separately |
| View lifetime | Zero leaked closed views or handlers | Open and close 30 fixture tabs, drain async work, inspect weak references, Allocations and Leaks |

Use Instruments, signposts, Activity Monitor and built-in tools. Timing the return of `open` alone does not measure interactivity. Do not claim cold samples by purging system caches. Check the system process list for other WebKit clients before attributing shared memory.

## Comparing reusable components

Use [the same selection criteria](AGENTS.md#reuse-before-implementation) for established projects and alternatives. Capture the current app or system baseline first. Compare the smallest useful integration against it using the same build configuration and synthetic workload. Report changes in resident memory, launch time, app size, relevant operation latency and transitive dependencies. Measure build time separately for development tools. Use a small representative fixture if the feature has no prior implementation.

For example, test a fuzzy matcher on the same saved queries, check result relevance before comparing latency and confirm that typing stays local. For audio, compare idle and playing CPU and listen for dropouts. Prefer the maintained option that meets the feature and resource goals with the least custom maintenance. Record tradeoffs and remove rejected trial packages.

Record the first baseline in Phase 1. Compare again after storage, blocking and media. For a miss, report the trace, suspected cause and user-visible impact. Fix regressions without dropping security, state preservation or test coverage. Reproducible leaks, lost data and unexpected reloads are functional failures. Discuss isolated timing misses with the owner before revising targets.
