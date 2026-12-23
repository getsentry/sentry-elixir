## 14.3.0

This release restores Bandit crash reporting for apps that manually register `Sentry.LoggerHandler` and use the default `:capture_excluded_domains` setting. The handler now excludes only the `:cowboy` domain by default, so Bandit request crashes can reach Sentry again.

**If your Bandit app also uses `Sentry.PlugCapture`, the same crash can be reported twice via logger handler**. Remove `Sentry.PlugCapture` from your Bandit endpoint or router and keep `Sentry.PlugContext` for request metadata. **Cowboy apps should keep `Sentry.PlugCapture`**.

### Bug Fixes 🐛

- (logger) Stop excluding the `:bandit` domain in `Sentry.LoggerHandler` by default by @dinokovac-river in [#1321](https://github.com/getsentry/sentry-elixir/pull/1321)
- (logs) Keep `%{key}` placeholders that have no matching parameter by @pcbeingused33 in [#1291](https://github.com/getsentry/sentry-elixir/pull/1291)
- (quantum) Send 5-field crontab expressions in monitor schedules by @pcbeingused33 in [#1290](https://github.com/getsentry/sentry-elixir/pull/1290)
- (scrubbing) Apply the default sensitive denylist to headers by substring by @rubas in [#1288](https://github.com/getsentry/sentry-elixir/pull/1288)
- (tracing) Parse W3C baggage whitespace and properties in `org_id` and sampling values by @pcbeingused33 in [#1316](https://github.com/getsentry/sentry-elixir/pull/1316)

### Documentation 📚

- Fix stale docs, comments, error messages, and typespecs by @whatyouhide in [#1324](https://github.com/getsentry/sentry-elixir/pull/1324)

### Other Changes 🔧

#### User-facing changes

- SDK diagnostics for unnamed Quantum jobs and errors in the LiveView `on_mount` hook no longer include the `event_source: :logger` metadata by @whatyouhide in [#1299](https://github.com/getsentry/sentry-elixir/pull/1299)

#### Internal cleanups

##### Config

- Remove dead logger handler and redundant client in `config/config.exs` by @whatyouhide in [#1313](https://github.com/getsentry/sentry-elixir/pull/1313)
- Remove unused `__validate_struct__/3` by @whatyouhide in [#1312](https://github.com/getsentry/sentry-elixir/pull/1312)
- Remove unused `__validate_path__/1` by @whatyouhide in [#1302](https://github.com/getsentry/sentry-elixir/pull/1302)

##### Other components

- (client) Remove unreachable `:async` clause in `encode_and_send/4` by @whatyouhide in [#1300](https://github.com/getsentry/sentry-elixir/pull/1300)
- (client-report) Drop unused default for enforced `:discarded_events` key by @whatyouhide in [#1304](https://github.com/getsentry/sentry-elixir/pull/1304)
- (context) Remove redundant `Enum.to_list/1` calls by @whatyouhide in [#1294](https://github.com/getsentry/sentry-elixir/pull/1294)
- (cron) Remove unreachable `schedule_opts/1` clauses by @whatyouhide in [#1297](https://github.com/getsentry/sentry-elixir/pull/1297)
- (deps) Remove unused `CAStore` entry from the Phoenix test lockfile by @rubas with @codex in [#1310](https://github.com/getsentry/sentry-elixir/pull/1310)
- (logger) Simplify `LoggerHandler` config casting and `RateLimiter` tick state by @whatyouhide in [#1319](https://github.com/getsentry/sentry-elixir/pull/1319)
- (logs) Simplify logger metadata extraction and OpenTelemetry dependency version checks by @whatyouhide in [#1315](https://github.com/getsentry/sentry-elixir/pull/1315)
- (mix) Remove redundant `loadconfig` in `sentry.send_test_event` by @whatyouhide in [#1295](https://github.com/getsentry/sentry-elixir/pull/1295)
- (scrubber) Collapse redundant struct clauses in `scrub/1` by @whatyouhide in [#1301](https://github.com/getsentry/sentry-elixir/pull/1301)
- (telemetry-processor) Remove duplicate `is_atom(processor)` clauses in `add/2` by @whatyouhide in [#1311](https://github.com/getsentry/sentry-elixir/pull/1311)
- (test) Remove unused functions in `Sentry.Test.Scope.Registry` by @whatyouhide in [#1303](https://github.com/getsentry/sentry-elixir/pull/1303)
- (tracing) Remove small no-ops in `Sampler`, `SpanRecord`, and `LiveViewContext` by @whatyouhide in [#1308](https://github.com/getsentry/sentry-elixir/pull/1308)
- (transport) Remove write-only transaction counter and dead options in `SenderPool` and `Sender` by @whatyouhide in [#1306](https://github.com/getsentry/sentry-elixir/pull/1306)
- Remove unreachable `compile_patterns(nil)` and redundant `nil` clause by @whatyouhide in [#1314](https://github.com/getsentry/sentry-elixir/pull/1314)
- Remove unused `SENTRY_INTEGRATION` test paths in `mix.exs` by @whatyouhide in [#1307](https://github.com/getsentry/sentry-elixir/pull/1307)
- Remove unused `all_config/0` and `SpanStorage.remove_child_span/3` by @whatyouhide in [#1305](https://github.com/getsentry/sentry-elixir/pull/1305)
- Remove leftover optional dependency guards for `NimbleOwnership` by @whatyouhide in [#1298](https://github.com/getsentry/sentry-elixir/pull/1298)

## 14.2.0

### New Features ✨

- (tracing) Send the dynamic sampling context as the envelope's trace header by @dirkholzapfel in [#1275](https://github.com/getsentry/sentry-elixir/pull/1275)

### Bug Fixes 🐛

#### Logs

- Format non-ASCII binary formats in the error backend by @pcbeingused33 in [#1283](https://github.com/getsentry/sentry-elixir/pull/1283)
- Format :logger messages with binary format strings by @pcbeingused33 in [#1281](https://github.com/getsentry/sentry-elixir/pull/1281)
- Keep %s markers inside log parameter values by @pcbeingused33 in [#1280](https://github.com/getsentry/sentry-elixir/pull/1280)

#### Tracing

- Respect continuation rules for W3C sampling by @solnic in [#1284](https://github.com/getsentry/sentry-elixir/pull/1284)
- Inherit incoming sampling decision by @solnic in [#1279](https://github.com/getsentry/sentry-elixir/pull/1279)

#### Other

- (docs) Correct comment about version after which finch becomes the default HTTP client by @rudiejd in [#1277](https://github.com/getsentry/sentry-elixir/pull/1277)
- (oban) Report @midnight cron jobs as a daily interval by @pcbeingused33 in [#1278](https://github.com/getsentry/sentry-elixir/pull/1278)

### Documentation 📚

- (readme) Bump install snippets to sentry 14.1 by @dingsdax in [#1276](https://github.com/getsentry/sentry-elixir/pull/1276)

## 14.1.0

This release adds support for **Runtime Metrics**: the SDK can now report BEAM runtime health to Sentry on its own, without any calls to `Sentry.Metrics`. It is opt-in:

```elixir
config :sentry,
  metrics: [runtime: [enabled: true]]
```

Once enabled, the SDK reports gauges for VM memory by type, run queue lengths, process, atom and port counts, and scheduler utilization, using the `process.runtime.elixir.*` names from Sentry conventions. It reads them from the events `telemetry_poller` emits, so add `{:telemetry_poller, "~> 1.3"}` to your dependencies if you do not have it already. Both 0.5 and 1.x work; 1.3.0 or later is needed for the `limit` and `utilization` gauges. See [Automatically Collected Metrics](https://hexdocs.pm/sentry/Sentry.Metrics.html#module-automatically-collected-metrics) for details.

### New Features ✨

#### Runtime Metrics

- Add opt-in BEAM runtime metrics collector by @solnic in [#1188](https://github.com/getsentry/sentry-elixir/pull/1188)
- Report scheduler utilization in runtime metrics by @solnic in [#1189](https://github.com/getsentry/sentry-elixir/pull/1189)
- Report run queue depth in runtime metrics by @solnic in [#1212](https://github.com/getsentry/sentry-elixir/pull/1212)
- Report process, atom and port counts in runtime metrics by @solnic in [#1213](https://github.com/getsentry/sentry-elixir/pull/1213)
- Align runtime metrics with sentry-conventions by @solnic in [#1235](https://github.com/getsentry/sentry-elixir/pull/1235)

### Bug Fixes 🐛

- (logger) Read only the logger metadata key from callers by @saveman71 in [#1267](https://github.com/getsentry/sentry-elixir/pull/1267)
- (logs) Preserve false in named parameters by @pcbeingused333 in [#1264](https://github.com/getsentry/sentry-elixir/pull/1264)
- (quantum) Apply monitor_config_defaults to cron check-ins by @pcbeingused333 in [#1265](https://github.com/getsentry/sentry-elixir/pull/1265)
- (tracing) Preserve OpenTelemetry span statuses by @dnsbty in [#1261](https://github.com/getsentry/sentry-elixir/pull/1261)
- Hibernate sources after loading the source map by @pcbeingused333 in [#1262](https://github.com/getsentry/sentry-elixir/pull/1262)

### Documentation 📚

- Use dark-mode-aware Sentry logo in READMEs by @szokeasaurusrex with @sentry-junior in [#1255](https://github.com/getsentry/sentry-elixir/pull/1255)

#### Other

- Add CODEOWNERS by @dingsdax with @sentry-junior in [#1263](https://github.com/getsentry/sentry-elixir/pull/1263)

## 14.0.1

### Bug Fixes 🐛

- Correctly classify HTTP statuses in spans by @whatyouhide in [#1245](https://github.com/getsentry/sentry-elixir/pull/1245)
- Only create new check in IDs on "start" by @whatyouhide in [#1252](https://github.com/getsentry/sentry-elixir/pull/1252)
- Stop dropping transaction root status by @whatyouhide in [#1244](https://github.com/getsentry/sentry-elixir/pull/1244)
- Don't discard client reports on every single request error by @whatyouhide in [#1246](https://github.com/getsentry/sentry-elixir/pull/1246)
- Correct RateLimiter.start_under_sentry_supervisor/2 spec by @lukaszsamson in [#1248](https://github.com/getsentry/sentry-elixir/pull/1248)
- (docs) Point to the correct migration guide URLs by @solnic in [#1241](https://github.com/getsentry/sentry-elixir/pull/1241)
- (test) Skip unrelated envelopes in typed collectors by @whatyouhide in [#1253](https://github.com/getsentry/sentry-elixir/pull/1253)

### Other

- Fix compilation warning on Elixir 1.20+ by @whatyouhide in [#1243](https://github.com/getsentry/sentry-elixir/pull/1243)

## 14.0.0

The `:enable_logs` and `:enable_metrics` options have been removed. Structured logs are now enabled by setting `:level` inside the `:logs` option (for example, `logs: [level: :info]`). The `:level` key defaults to `nil`, so if you only delete `enable_logs: true` and keep a `:logs` block without `:level`, the SDK still reports crashes but stops sending structured logs. Metrics are always on and are sent unconditionally. To stop metrics from being sent, drop them in a `:before_send_metric` callback. See the [13.x to 14.x upgrade guide](https://hexdocs.pm/sentry/upgrade-14-x.html) for details.

### Breaking Changes 🛠

#### Config

- Remove `enable_metrics` toggle by @solnic in [#1187](https://github.com/getsentry/sentry-elixir/pull/1187)
- Remove `enable_logs` toggle by @solnic in [#1186](https://github.com/getsentry/sentry-elixir/pull/1186)

#### Data Collection

- (scrubber) Replace redacted values with [Filtered] by @solnic in [#1227](https://github.com/getsentry/sentry-elixir/pull/1227)

### New Features ✨

- (scrubbing) Adopt denylist defined by Data Collection spec by @solnic in [#1198](https://github.com/getsentry/sentry-elixir/pull/1198)
- (telemetry_processor) Enable all categories by default by @solnic in [#1208](https://github.com/getsentry/sentry-elixir/pull/1208)
- (tracing) Add option to exclude certain http statuses from tracing by @solnic in [#1217](https://github.com/getsentry/sentry-elixir/pull/1217)

### Bug Fixes 🐛

#### Callbacks

- Wrap Oban callbacks by @solnic in [#1224](https://github.com/getsentry/sentry-elixir/pull/1224)
- Wrap plug and phoenix callbacks by @solnic in [#1223](https://github.com/getsentry/sentry-elixir/pull/1223)
- Wrap traces sampler callback by @solnic in [#1222](https://github.com/getsentry/sentry-elixir/pull/1222)
- Wrap log and metric callbacks by @solnic in [#1221](https://github.com/getsentry/sentry-elixir/pull/1221)
- Wrap event pipeline callbacks by @solnic in [#1220](https://github.com/getsentry/sentry-elixir/pull/1220)

#### Data Collection

- Scrub referer URLs too by @solnic in [#1201](https://github.com/getsentry/sentry-elixir/pull/1201)
- Leave query params the SDK does not redact untouched by @solnic in [#1200](https://github.com/getsentry/sentry-elixir/pull/1200)
- Scrub conn path params (#1195) by @solnic in [#1197](https://github.com/getsentry/sentry-elixir/pull/1197)
- Apply the url scrubber to conn path and query fields … by @solnic in [#1196](https://github.com/getsentry/sentry-elixir/pull/1196)

#### Telemetry Processor

- Flush buffered telemetry on shutdown by @solnic in [#1204](https://github.com/getsentry/sentry-elixir/pull/1204)
- Wake scheduler for pending buffer deadlines by @solnic in [#1203](https://github.com/getsentry/sentry-elixir/pull/1203)

#### Sentry SDK Specification Alignments

- (metrics) Attach sentry.timestamp.sequence by @solnic in [#1215](https://github.com/getsentry/sentry-elixir/pull/1215)
- (tracing) Discard ignored-status transactions as event_processor by @solnic in [#1226](https://github.com/getsentry/sentry-elixir/pull/1226)

#### Test API

- (client-reports) Disable the periodic flush in test mode by @solnic in [#1193](https://github.com/getsentry/sentry-elixir/pull/1193)

## 13.5.1

### Bug Fixes 🐛

- (rate-limits) Align the SDK with Sentry logging specs by @solnic in [#1180](https://github.com/getsentry/sentry-elixir/pull/1180)

## 13.5.0

### New Features ✨

- (oban/cron) introduce `should_report_error_check_in_callback` config option by @solnic in [#1173](https://github.com/getsentry/sentry-elixir/pull/1173)

### Bug Fixes 🐛

#### Tracing

- Report spans whose parent lives on another node by @solnic in [#1171](https://github.com/getsentry/sentry-elixir/pull/1171)
- Report spans that outlive their sent parent by @solnic in [#1163](https://github.com/getsentry/sentry-elixir/pull/1163)
- Attach trace context to captured events by @solnic in [#1176](https://github.com/getsentry/sentry-elixir/pull/1176)

## 13.4.2

### Bug Fixes 🐛

#### Rate Limiting

- Keep the longest expiry for a rate-limited category by @solnic in [#1150](https://github.com/getsentry/sentry-elixir/pull/1150)
- Honor fractional retry delays by @solnic in [#1156](https://github.com/getsentry/sentry-elixir/pull/1156)
- Drop only the rate-limited attachments from an envelope by @solnic in [#1151](https://github.com/getsentry/sentry-elixir/pull/1151)

#### Other

- (client-reports) Report every buffered attachment a rate limit discards by @solnic in [#1152](https://github.com/getsentry/sentry-elixir/pull/1152)
- (deps) Make igniter test only + locked dependencies cleanup by @lobo-tuerto in [#1146](https://github.com/getsentry/sentry-elixir/pull/1146)

## 13.4.1

### Bug Fixes 🐛

- (deps) Remove rewrite from optional deps by @solnic in [#1140](https://github.com/getsentry/sentry-elixir/pull/1140)

## 13.4.0

### New Features ✨

- Support for log_byte and trace_metric_byte by @solnic in [#1134](https://github.com/getsentry/sentry-elixir/pull/1134)

### Bug Fixes 🐛

- Use LoggerUtils for diagnostics by @solnic in [#1136](https://github.com/getsentry/sentry-elixir/pull/1136)
- Handle header casing correctly by @solnic in [#1133](https://github.com/getsentry/sentry-elixir/pull/1133)

### Internal Changes 🔧

#### Deps

- Bump postcss from 8.5.15 to 8.5.25 in /test_integrations/tracing/svelte_mini by @dependabot in [#1137](https://github.com/getsentry/sentry-elixir/pull/1137)
- Bump lockfiles by @solnic in [#1115](https://github.com/getsentry/sentry-elixir/pull/1115)

#### Other

- (igniter) Use latest igniter and drop jason when it's not needed by @solnic in [#1113](https://github.com/getsentry/sentry-elixir/pull/1113)

## 13.3.0

### New Features ✨

- (logs) Support for `capture_*` config by @solnic in [#1077](https://github.com/getsentry/sentry-elixir/pull/1077)
- Add spans to client reports by @whatyouhide in [#1104](https://github.com/getsentry/sentry-elixir/pull/1104)
- Remove SDK-side data truncation, defer to Relay by @dingsdax in [#1093](https://github.com/getsentry/sentry-elixir/pull/1093)

#### Other

- (deps) Cap various deps depending on Elixir version by @solnic in [#1109](https://github.com/getsentry/sentry-elixir/pull/1109)
- (live_view) Limit trace context to only what's needed by @solnic in [#1095](https://github.com/getsentry/sentry-elixir/pull/1095)
- (oban) Scrub sensitive info from errors by @solnic in [#1096](https://github.com/getsentry/sentry-elixir/pull/1096)
- (plug) Scrub query string by default by @solnic in [#1100](https://github.com/getsentry/sentry-elixir/pull/1100)
- (tracing) Stricter handling of trace/span format by @solnic in [#1097](https://github.com/getsentry/sentry-elixir/pull/1097)
- Improve Ranch errors in Sentry.LoggerHandler by @whatyouhide in [#1088](https://github.com/getsentry/sentry-elixir/pull/1088)

### Internal Changes 🔧

#### CI

- Add update-lockfiles automation wf by @solnic in [#1081](https://github.com/getsentry/sentry-elixir/pull/1081)
- Ensure mix.lock was not changed under 1.13 by @solnic in [#1082](https://github.com/getsentry/sentry-elixir/pull/1082)

#### Deps

- Bump lockfile dependencies by @solnic in [#1106](https://github.com/getsentry/sentry-elixir/pull/1106)
- Pinning hardening by @solnic in [#1080](https://github.com/getsentry/sentry-elixir/pull/1080)

#### Other

- Update Igniter install task by @andreas-ementio in [#1079](https://github.com/getsentry/sentry-elixir/pull/1079)
- Exclude AGENTS.md/CLAUDE.md from the package by @solnic in [#1086](https://github.com/getsentry/sentry-elixir/pull/1086)

## 13.2.0

### New Features ✨

- (scrubbing) Implement PII scrubbing for stacktrace args by @solnic in [#1068](https://github.com/getsentry/sentry-elixir/pull/1068)

### Bug Fixes 🐛

- (oban) Handle non-list stacktraces in Oban error reporter by @whatyouhide in [#1071](https://github.com/getsentry/sentry-elixir/pull/1071)
- (plug) Broader scrubbing by @solnic in [#1070](https://github.com/getsentry/sentry-elixir/pull/1070)

### Internal Changes 🔧

- (ci) Add Elixir 1.20.0-OTP-29 to the matrix by @solnic in [#1075](https://github.com/getsentry/sentry-elixir/pull/1075)
- Allow usage of hackney 4.x by @sax in [#1054](https://github.com/getsentry/sentry-elixir/pull/1054)

### Other

- Prep 13.2.0 by @solnic in [#1078](https://github.com/getsentry/sentry-elixir/pull/1078)
- refa(plug): consolidate access to the plug scrubber by @solnic in [#1069](https://github.com/getsentry/sentry-elixir/pull/1069)
- Bump inspect limit for stacktrace args by @whatyouhide in [#1076](https://github.com/getsentry/sentry-elixir/pull/1076)
- Fix all Elixir 1.20 warnings by @whatyouhide in [#1074](https://github.com/getsentry/sentry-elixir/pull/1074)
- Exclude :bandit domain by default by @dinokovac-river in [#1073](https://github.com/getsentry/sentry-elixir/pull/1073)

## 13.1.0

### New Features ✨

#### Tests

- More test helpers and features by @solnic in [#1060](https://github.com/getsentry/sentry-elixir/pull/1060)
- Support async tests with Telemetry Processor by @solnic in [#1055](https://github.com/getsentry/sentry-elixir/pull/1055)
- Restore manual pid allowance for capturing events by @solnic in [#1053](https://github.com/getsentry/sentry-elixir/pull/1053)

### Bug Fixes 🐛

- (live_view) Scrub sensitive data from LiveView breadcrumbs by @solnic in [#1051](https://github.com/getsentry/sentry-elixir/pull/1051)
- (live_view_hook) Handle Bandit.TransportError and URI struct in connect_info by @dl-alexandre in [#1062](https://github.com/getsentry/sentry-elixir/pull/1062)
- (test) Handle deduped events when collecting by @solnic in [#1066](https://github.com/getsentry/sentry-elixir/pull/1066)

### Internal Changes 🔧

#### Deps Dev

- Bump postcss from 8.5.6 to 8.5.14 in /test_integrations/tracing/svelte_mini by @dependabot in [#1061](https://github.com/getsentry/sentry-elixir/pull/1061)
- Bump svelte from 5.53.6 to 5.55.7 in /test_integrations/tracing/svelte_mini by @dependabot in [#1059](https://github.com/getsentry/sentry-elixir/pull/1059)

#### Other

- (deps) Bump devalue from 5.6.4 to 5.8.1 in /test_integrations/tracing/svelte_mini by @dependabot in [#1058](https://github.com/getsentry/sentry-elixir/pull/1058)
- (docs) Prep for 13.1.0 by @solnic in [#1067](https://github.com/getsentry/sentry-elixir/pull/1067)

### Other

- refa: extract scrubber by @solnic in [#1050](https://github.com/getsentry/sentry-elixir/pull/1050)

## 13.0.1

### Bug Fixes 🐛

- (logs) Remove auto-registered handler when user adds custom handler by @solnic in [#1046](https://github.com/getsentry/sentry-elixir/pull/1046)
- (tests) Accept `nil` as the DSN value again by @solnic in [#1044](https://github.com/getsentry/sentry-elixir/pull/1044)

## 13.0.0

### New Features ✨

#### Tests

- Auto-start TelemetryProcessor in setup_sentry by @solnic in [#1039](https://github.com/getsentry/sentry-elixir/pull/1039)
- Automatic await in test helpers by @solnic in [#1037](https://github.com/getsentry/sentry-elixir/pull/1037)
- Add test helpers by @solnic in [#1034](https://github.com/getsentry/sentry-elixir/pull/1034)

#### Tracing

- First class support for Oban by @solnic in [#1020](https://github.com/getsentry/sentry-elixir/pull/1020)
- Add support for OTel span links by @solnic in [#1019](https://github.com/getsentry/sentry-elixir/pull/1019)

#### Other

- (metrics) Support for Metrics by @solnic in [#1018](https://github.com/getsentry/sentry-elixir/pull/1018)
- (test) Add assert_sentry_metric/2 assertion helper by @solnic in [#1042](https://github.com/getsentry/sentry-elixir/pull/1042)
- Add strict trace continuation support by @giortzisg in [#1016](https://github.com/getsentry/sentry-elixir/pull/1016)

### Bug Fixes 🐛

- (ci) Update validate-pr action to remove draft enforcement by @stephanie-anderson in [#1027](https://github.com/getsentry/sentry-elixir/pull/1027)
- (tests) Proper TP setup for phx process in tests by @solnic in [#1041](https://github.com/getsentry/sentry-elixir/pull/1041)

### Internal Changes 🔧

#### Deps Dev

- Bump vite from 6.4.1 to 6.4.2 in /test_integrations/tracing/svelte_mini by @dependabot in [#1032](https://github.com/getsentry/sentry-elixir/pull/1032)
- Bump picomatch from 4.0.3 to 4.0.4 in /test_integrations/tracing/svelte_mini by @dependabot in [#1021](https://github.com/getsentry/sentry-elixir/pull/1021)

#### Tests

- More test stability fixes and improvements by @solnic in [#1035](https://github.com/getsentry/sentry-elixir/pull/1035)
- Proper config isolation by @solnic in [#1031](https://github.com/getsentry/sentry-elixir/pull/1031)

#### Other

- (deps) Bump devalue from 5.6.3 to 5.6.4 in /test_integrations/tracing/svelte_mini by @dependabot in [#1017](https://github.com/getsentry/sentry-elixir/pull/1017)
- (test) Rework Sentry.Test to use Bypass-based HTTP testing by @solnic in [#1030](https://github.com/getsentry/sentry-elixir/pull/1030)
- Update @doc since version to 13.0.0 in test modules by @solnic in [#1038](https://github.com/getsentry/sentry-elixir/pull/1038)
- Update GitHub Actions setup to use latest action versions by @solnic in [#1033](https://github.com/getsentry/sentry-elixir/pull/1033)
- Update validate-pr workflow by @stephanie-anderson in [#1028](https://github.com/getsentry/sentry-elixir/pull/1028)
- Add PR validation workflow by @stephanie-anderson in [#1023](https://github.com/getsentry/sentry-elixir/pull/1023)

## 12.0.3

### New Features ✨

- (agents) Add AGENTS.md by @solnic in [#1013](https://github.com/getsentry/sentry-elixir/pull/1013)
- (logs) Support non-primitives in the attributes by @solnic in [#1014](https://github.com/getsentry/sentry-elixir/pull/1014)

### Bug Fixes 🐛

- Set release metadata for traces by @FugiTech in [#1009](https://github.com/getsentry/sentry-elixir/pull/1009)

### Internal Changes 🔧

#### Deps Dev

- Bump svelte from 5.53.0 to 5.53.6 in /test_integrations/tracing/svelte_mini by @dependabot in [#1006](https://github.com/getsentry/sentry-elixir/pull/1006)
- Bump rollup from 4.53.5 to 4.59.0 in /test_integrations/tracing/svelte_mini by @dependabot in [#1007](https://github.com/getsentry/sentry-elixir/pull/1007)

## 12.0.2

### Bug Fixes 🐛

- (tp) Skip sending if DSN is not set by @solnic in [#1008](https://github.com/getsentry/sentry-elixir/pull/1008)

## 12.0.1

### Internal Changes 🔧

- (deps) Update ver spec for finch by @solnic in [#1003](https://github.com/getsentry/sentry-elixir/pull/1003)

## 12.0.0

### Logs & Telemetry Processor

Support for Structured Logs is here! 🎉 To enable:

```elixir
config :sentry,
  # your config...
  enable_logs: true # <- add this!
```

Log events are sent to Sentry using the new `TelemetryProcessor` backend. You can enable it for other types of events via configuration:

```elixir
config :sentry,
  # your config...
  enable_logs: true,
  telemetry_processor_categories: [:log, :error, :check_in, :transaction] # <- add this
```

This will become the default backend eventually, please try it out and report any issues!

You can learn more about the Telemetry Processor in our [official documentation](https://develop.sentry.dev/sdk/foundations/processing/telemetry-processor/#telemetry-buffer).

#### Related Pull Requests

- Support for Structured Logs ([#969](https://github.com/getsentry/sentry-elixir/pull/969))
- `TelemetryProcessor` based on [the spec](https://develop.sentry.dev/sdk/telemetry/telemetry-processor/) [#987](https://github.com/getsentry/sentry-elixir/pull/987))

#### Other new features

- Support for Distributed Tracing ([957](https://github.com/getsentry/sentry-elixir/pull/957))
- Support for LiveView spans captured under single trace root ([#977](https://github.com/getsentry/sentry-elixir/pull/977))
- Add `should_report_error_callback` option to `Oban.ErrorReporter` for flexible error reporting logic ([#832](https://github.com/getsentry/sentry-elixir/pull/832))
- Handle HTTP 413 responses for oversized envelopes ([#982](https://github.com/getsentry/sentry-elixir/pull/982))

### Bug Fixes

- Wrong app_name used by Igniter in prod.exs ([#972](https://github.com/getsentry/sentry-elixir/pull/972))

  This requires configuring a custom propagator:

  ```elixir
  # Configure OpenTelemetry to use Sentry propagator for distributed tracing
  config :opentelemetry,
    text_map_propagators: [
      :trace_context,
      :baggage,
      Sentry.OpenTelemetry.Propagator
    ]
  ```

#### Various improvements

- Switch default HTTP client from Hackney to Finch ([#897](https://github.com/getsentry/sentry-elixir/pull/897))
- `:source_code_exclude_patterns` support for OTP-28.0 ([#965](https://github.com/getsentry/sentry-elixir/pull/965))
  ##### For people on OTP 28.1

  All you need is to use `~r/foo/E` instead of `~r/foo/` in your config files. For example:

  ```elixir
  config :sentry,
    enable_source_code_context: true,
    root_source_code_paths: [File.cwd!()],
    source_code_exclude_patterns: [~r/_build/E, ~r/deps/E, ~r/priv/E, ~r/test/E]
  ```

  ##### For people on OTP 28.0

  You can convert your regexps for `source_code_exclude_patterns` config to strings:

  ```elixir
  config :sentry,
    enable_source_code_context: true,
    root_source_code_paths: [File.cwd!()],
    source_code_exclude_patterns: ["/_build/", "/deps/", "/priv/", "/test/"]
  ```

## 11.0.4

- Fix safe JSON encoding of improper lists ([#938](https://github.com/getsentry/sentry-elixir/pull/938))

## 11.0.3

#### Various improvements

- Allow any version of opentelemetry deps and verify minimum versions internally - this makes it possible to use `sentry` *with tracing disabled* along with older versions of opentelemetry deps ([#931](https://github.com/getsentry/sentry-elixir/pull/931))

## 11.0.2

### Bug fixes

- Deeply nested spans are handled now when building up traces in `SpanProcessor` ([#924](https://github.com/getsentry/sentry-elixir/pull/924))

#### Various improvements

- Span's attributes no longer include `db.url: "ecto:"` entries as they are now filtered out ([#925](https://github.com/getsentry/sentry-elixir/pull/925))

## 11.0.1

#### Various improvements

- `Sentry.OpenTelemetry.Sampler` now works with an empty config ([#915](https://github.com/getsentry/sentry-elixir/pull/915))

## 11.0.0

This release comes with a beta support for Traces using OpenTelemetry - please test it out and report any issues you find.

### New features

- Beta support for Traces using OpenTelemetry ([#902](https://github.com/getsentry/sentry-elixir/pull/902))

  To enable Tracing in your Phoenix application, you need to add the following to your `mix.exs`:

  ```elixir
  def deps do
    [
      # ...
      {:sentry, "~> 11.0.0"},
      {:opentelemetry, "~> 1.5"},
      {:opentelemetry_api, "~> 1.4"},
      {:opentelemetry_exporter, "~> 1.0"},
      {:opentelemetry_semantic_conventions, "~> 1.27"},
      {:opentelemetry_phoenix, "~> 2.0"},
      {:opentelemetry_ecto, "~> 1.2"},
      # ...
    ]
  ```

  And then configure Tracing in Sentry and OpenTelemetry in your `config.exs`:

  ```elixir
  config :sentry,
    # ...
    traces_sample_rate: 1.0 # any value between 0 and 1.0 enables tracing

  config :opentelemetry, span_processor: {Sentry.OpenTelemetry.SpanProcessor, []}
  config :opentelemetry, sampler: {Sentry.OpenTelemetry.Sampler, []}
  ```
- Add installer (based on Igniter) ([#876](https://github.com/getsentry/sentry-elixir/pull/876))

### Various improvements

- Tweak credit card regex handling for OTP-28 ([#898](https://github.com/getsentry/sentry-elixir/pull/898))

# Changelog

## 10.10.0

This release adds Telemetry crash reporting, fixes compatibility with Erlang/OTP 28, and includes several bug fixes.

### New features

- Add Telemetry integration for capturing Telemetry crash events in Sentry (#887 by @whatyouhide)
- Add `:owner` option for check-ins, providing more control over cron monitoring (#879 by @Miradorn)

### Bug fixes

- Fix regexes on Erlang/OTP 28 (#889 by @josevalim)
- Fix ignored exception in the default filter by correcting `Plug.Parsers.RequestTooLarge` reference (#884 by @mbaleczny)
- Fix hyperlink tag in `Sentry.LoggerBackend` moduledoc (#880 by @bjacquet)
- Remain compatible with new translation format to be introduced in Elixir 1.19 (#885 by @martosaur)

### Various improvements

- Update OTP and OS in CI (#882 by @solnic)

## 10.9.0

This release adds a bunch of new features and fixes a few papercut bugs.

### New features

- Add `:tags_from_metadata` option to `Sentry.LoggerHandler`. Use this to better structure reports that come from logs (#840 by @icehaunter).
- Add `:discard_threshold` option to `Sentry.LoggerHandler` to implement load shedding when the logger gets overloaded.
- If you want to use Elixir 1.18's new `JSON` module, now you can (#845).
- Add `:in_app_otp_apps` configuration option. This should replace `:in_app_module_allow_list` for most use cases, making configuration simpler (#854 by @solnic).
- Add support for per-module custom options for check ins. This means you can now configure single Oban (or Quantum) jobs with per-worker options such as timezones and more (#833 by @savhappy).
- Add a global `:extra` config that can be set at the `:sentry` application level (akin to `:tags` today).
- Improve Oban error reporting.

### Bug fixes

- We now deduplicate identical events significantly less, reducing the risk of not reporting events that are not duplicates.
- When dropping breadcrumbs (because of the limit being reached), we now retain *newest* breadcrumbs instead of older ones (#858 by @dajinchu).
- Ensure log messages are not captured with `:capture_log_messages` is `false` (#865 by @joladev).
- Normalize Oban exception reasons for better reports.

## 10.8.1

### Various fixes & improvements

- Update to LiveView 1.0 🎉 (#826) by @solnic
- Replace release bot with GH app (#828) by @Jeffreyhung

## 10.8.0

This release bumps the minimum Elixir requirement to 1.13, fixes a few bugs, and introduces **client reports**. Client reports will be sent to Sentry by default, but you can disable them with:

```elixir
config :sentry,
  # ...,
  send_client_reports: false
```

### Improvements and new features

- Add support for [client reports](https://develop.sentry.dev/sdk/telemetry/client-reports/) (#801) by @savhappy
- Add option for generating custom cron monitor slugs (#803) by @iautom8things
- Improvements to documentation
- Require Elixir 1.13+ (21f0f77e) by @whatyouhide
- Validate that custom HTTP clients return correct stuff (#794) by @savhappy

### Bug fixes

- Fix stacktraces with no frames (#787) by @savhappy
- Special-case Ranch errors in the logger handler for OTP 25 (#818) by @whatyouhide
- Few fixes to `mix sentry.send_test_event`
- Handle Bandit exception when fetching peer data (#814) by @ardhitama
- Support non-exception error values from Oban jobs (#807) by @savhappy

## 10.7.1

### Various fixes & improvements

- Add `:monitor_config_defaults` integrations option (#782). — *@whatyouhide*
- Allow `--no-compile`/`--no-check-deps` flags for `mix sentry.package_source_code` (#776). — *@razielgn*
- Accept structs as structured logs in `Sentry.LoggerHandler` (#780). — *@mrdotb*
- Fix a bug where we were accidentally sending the `:integration_meta` field (116140d6). — *@whatyouhide*
- Reduce memory usage of source code maps (#777). — *@whatyouhide*

## 10.7.0

### Various fixes & improvements

New features:

- Add `Sentry.ClientError` for more structured client errors. You can use this to programmatically deal with errors when reporting events, if you need to. — *@savhappy*
- Add `:integration_meta` key to `Sentry.Event`. — *(#771) by @savhappy*
- Validate Sentry options even if DSN is not set. — *(#772) by @savhappy*

Bug fixes:

- Fix Sentry check-ins by internally mapping check-in IDs for "start" and "stop" events. — *@savhappy*
- Fix `mix sentry.package_source_code` edge cases by compiling code before running the task. — *@whatyouhide*
- Support structured logs in `Sentry.LoggerHandler`. — *(#765) by @martosaur*
- Handle `nil` environment correctly in Sentry config — *(#753) by @fahchen*
- Fix exceptions with an empty stacktrace. — *(#755) by @savhappy*

## 10.6.2

### Various fixes & improvements

- Fix on_mount LiveView hook when given :not_mounted_at_router (#742) by @savhappy
- Strengthen some Logger tests (#743) by @whatyouhide
- Show contributors on README (#741) by @stephanie-anderson
- Add :bandit to list of ignored logger domains (#739) by @mtrudel

## 10.6.1

### Various fixes & improvements

- Only fetch LiveView socket info if root (#734) by @whatyouhide

## 10.6.0

### Various fixes & improvements

- Add overload protection to `:logger` handler (#727).
- Expose DSN via new `Sentry.get_dsn/0` (#731).
- Fix a bug with nameless Quantum cron jobs support in the Quantum integration.

## 10.5.0

### Various fixes & improvements

- Improve resilience of looking at Retry-After (ab7fbb96) by @whatyouhide
- Fix compilation error (cf93d226) by @whatyouhide
- Honor Retry-After responses from Sentry (5bad4b56) by @whatyouhide
- Improve "GenServer terminating" reports (#723) by @whatyouhide
- Don't report empty stacktraces (bed583f5) by @whatyouhide
- Add LiveView hook (#722) by @whatyouhide
- FIx monitor slug in Oban + Quantum integrations (#721) by @whatyouhide

## 10.4.0

### Various fixes & improvements

- Add rate-limiting to `Sentry.LoggerHandler`.
- Improve reporting of process crashes in `Sentry.LoggerHandler`.
- Fix loading configuration in `mix sentry.send_test_event`.
- Fix JSON libraries that raise errors when encoding.
- Allow `Sentry.LoggerBackend` and `Sentry.LoggerHandler` to use Sentry metadata.
- Validate configuration passed to `Sentry.LoggerHandler`.

## 10.3.0

### Various fixes & improvements

- Fix compilation warning (83a727a3) by @whatyouhide
- Move some integrations-related modules around (8eeca145) by @whatyouhide
- Add integrated support for capturing Oban errors (#705) by @whatyouhide

## 10.2.1

### Various fixes & improvements

- Fix automatic start integrations (#704) by @vshev4enko
- Fix wrong CLI argument in CI (#701) by @vshev4enko
- Update changelog (d6da0fbe) by @whatyouhide

## 10.2.0

### New features

- Add support for [Sentry Cron](https://docs.sentry.io/product/crons/) monitoring, with built-in support for [Oban](https://github.com/sorentwo/oban) and [Quantum](https://github.com/quantum-elixir/quantum-core).
- Add `Sentry.capture_check_in/1`, which can be used to manually check-in crons.
- Add `--output` flag for the `mix sentry.package_source_code` task. This can be useful for read-only build environments.
- Introduce testing helpers in `Sentry.Test`.
- Add the `:url_scrubber` option to `Sentry.PlugContext`.

### Various fixes & improvements

- Improve error message on unavailable config.

## 10.1.0

### Various fixes & improvements

- Add `Sentry.Interfaces.Thread` to fix stacktraces in messages.
- Add the `--type` and `--no-stacktrace` flags to `mix sentry.send_test_message`.
- Add support for interpolating messages (with `%s`) placeholders. See `Sentry.capture_message/2`.
- Add support for attachments; see `Sentry.Attachment` and `Sentry.Context.add_attachment/1`.

## 10.0.3

### Various fixes & improvements

- No "app.config" in "mix sentry.package_source_code" (#661) by @whatyouhide
- Add upgrade guide links to the changelog (#659) by @axelson

## 10.0.2

### Various fixes & improvements

- Fix infinite logging loop (#657) by @whatyouhide
- Remove reference to "before_send_event" in README (f1650502) by @whatyouhide
- Don't report events if DSN is not configured (#655) by @whatyouhide

## 10.0.1

### Various fixes & improvements

- Fix reading of config in "mix sentry.package_source_code" (#653)
- Don't ship Dialyzer PLTs with releases (#654)

## 10.0.0

[9.x -> 10.0 Upgrade Guide](https://hexdocs.pm/sentry/upgrade-10-x.html)

- `:report_deps` now reports all loaded applications at the time the `:sentry` application starts. This is not a compile-time configuration option anymore.
- Add the `mix sentry.package_source_code` Mix task. See the upgrade guide for more information.
- Add `~r"/test/"` to the default source code exclude patterns (see the `:source_code_exclude_patterns` option).
- `:environment_name` now defaults to `production` (if it wasn't configured explicitly and if the `SENTRY_ENVIRONMENT` environment variable is not set).
- Hard-deprecate `:included_environments`. To control whether to send events to Sentry, use the `:dsn` configuration option instead. `:included_environments` now emits a warning if used, but will still work until v11.0.0 of this library.
- Hard-deprecate `:before_send_event` in favor of the new `:before_send`. This brings this SDK in line with all other Sentry SDKs.

## 9.1.0

### Various fixes & improvements

- Attempt to scrub all `Plug.Conn`s in `Sentry.PlugCapture` (#619) by @whatyouhide
- Fix typespec for the `Sentry.Context.t/0` type (#618) by @whatyouhide
- Apply `:sample_rate` *after* event callbacks, rather than *before* (ab5c7485) by @whatyouhide

## 9.0.0

[8.x -> 9.0 Upgrade Guide](https://hexdocs.pm/sentry/upgrade-9-x.html)

### Breaking changes

- Removed `Sentry.Sources`
- Removed `Sentry.Client`, as it's an internal module
- Removed the `Sentry.Event.sentry_exception/0` type
- Removed `Sentry.Event.add_metadata/1`
- Removed `Sentry.Event.culprit_from_stacktrace/1`
- Removed `Sentry.Event.do_put_source_context/3`
- Removed the `:async` value for the `:result` option in `Sentry.send_event/2` (and friends)
- Removed `Sentry.CrashError` — now, crash reports (detected through `Sentry.LoggerBackend`) that do not contain exceptions are reported as *messages* in Sentry
- Changed the shape of the `Sentry.Event` struct - check out the new fields (and typespec for `Sentry.Event.t/0`)

### Various fixes & improvements

- Add `Sentry.LoggerHandler`, which is a `:logger` handler rather than a `Logger` backend
- Make the `Sentry.HTTPClient.child_spec/0` callback optional
- Add `:all` as a possible value of the `:metadata` configuration option for `Sentry.LoggerBackend`
- Add `:all` as a possible value for the `:included_environment` configuration option
- Add `Sentry.Interfaces` with all the child modules, which are useful if you're working directly with the Sentry API
- Fix an issue with JSON-encoding non-encodable terms (such as PIDs, which are pretty common)

### Deprecations

- Soft-deprecate `Sentry.EventFilter` in favour of `:before_send_event` callbacks.

### Various fixes & improvements

- Remove manually-entered entries from the CHANGELOG (48cf37d9) by @whatyouhide
- Don't cover test/support in tests (8cfe14b1) by @whatyouhide
- Make two more funs private in Sentry.Event (340ba143) by @whatyouhide
- Add excoveralls for code coverage (58d94cf2) by @whatyouhide
- Clean up Sentry.Config (f996c7d3) by @whatyouhide
- Revert default :included_environments to [:prod] (d33bf19d) by @whatyouhide
- Send async events right away without queueing (#612) by @whatyouhide
- Make Sentry.Interfaces.Request a struct (#611) by @whatyouhide
- Improve some tests (59e8ebb0) by @whatyouhide
- Add Sentry logo to the docs (6d27eacf) by @whatyouhide
- Polish docs for "mix sentry.send_test_event" (903aeb93) by @whatyouhide
- Update changelog and error messages (f6f577f4) by @whatyouhide
- Soft-deprecate Sentry.EventFilter (#608) by @whatyouhide
- Improve Sentry.Event struct definition (#609) by @whatyouhide
- Clean up docs and tests for "mix sentry.send_test_event" (#610) by @whatyouhide
- Add Sentry.LoggerHandler (#607) by @whatyouhide
- Remove Sentry.CrashError and improve EXIT reporting (#606) by @whatyouhide
- Support :all in Sentry.LoggerBackend's :metadata (#605) by @whatyouhide
- Optimize JSON sanitization step (b96d6cfd) by @whatyouhide
- Accept all environments by default (#604) by @whatyouhide
- Add example about alternative HTTP client to docs (38e80edf) by @whatyouhide
- Make Sentry.HTTPClient.child_spec/0 optional (#603) by @whatyouhide
- Clean up a bunch of little non-important things (18e83ae9) by @whatyouhide
- Simplify test GenServer (30a9828e) by @whatyouhide

## 8.1.0

### Various fixes & improvements

- Bump min craft version to 1.4.2 (795bfd12) by @sl0thentr0py
- Add github target to craft (ef563cc5) by @sl0thentr0py
- Bump min craft version (56516be2) by @sl0thentr0py
- Improve deprecation of Sentry.Config.root_source_code_path/0 (#558) by @whatyouhide
- Wrap HTTP requests in try/catch (#515) by @ruslandoga
- Remove extra config files (#556) by @yordis
- Remove use of deprecated Mix.Config (#555) by @whatyouhide
- Add release/** branches to ci for craft (dfaffb9f) by @sl0thentr0py
- Fix typo in moduledoc (#534) by @louisvisser
- Check :hackney application when starting (#554) by @whatyouhide
- feat(event): filter more exceptions by default (#550) by @gpouilloux
- Fix example configuration for Sentry.Sources (#543) by @scudelletti
- Use module attribute for dictionary key consistently (#537) by @tmecklem
- Fix send_event/2 typespec (#545) by @ruslandoga
- Update badges in the README (#548) by @ruslandoga
- Update ex_docs to 0.29+ (#549) by @ruslandoga
- Fix Elixir 1.15 warnings (#553) by @dustinfarris
- Add :remote_address_reader PlugContext option (#519) by @michallepicki
- Traverse full domain list when checking for excluded domains (#508) by @martosaur
- Add craft with target hex (#532) by @sl0thentr0py
- Add Sentry to LICENSE (#530) by @sl0thentr0py
- Update ci setup-beam action name (#531) by @sl0thentr0py
- allow logging from tasks (#517) by @ruslandoga
- Improve DSN parsing and Endpoint building (#507) by @AtjonTV

_Plus 14 more_

## 8.0.6 (2021-09-28)

* Bug Fixes
  * Remove function that disables non-group leader logging (#467)
  * Handle :unsampled events in `Sentry.send_test_event` (#474)
  * Fix dialyzer reporting unmatched\_return for Sentry.PlugCapture (#475)
  * Use correct `Plug.Parsers` exception module (#482)

## 8.0.5 (2021-02-14)

* Enhancements
  * Support lists in scrubbing (#442)
  * Send Sentry reports on uncaught throws/exits (#447)

* Bug Fixes
  * Deprecate `Sentry.Config.in_app_module_whitelist` in favor of `Sentry.Config.in_app_module_allow_list` (#450)
  * Update outdated `Sentry.Plug` documentation (#452)
  * Update `Sentry.HTTPClient` documentation (#456)

## 8.0.4 (2020-11-16)

* Bug Fixes
  * Do not read DSN config at compile time (#441)

## 8.0.3 (2020-11-11)

* Enhancements
  * Update package & docs configuration (#432)
  * Add Plug.Status filter example (#433)
  * Support multiple source code root paths in Sentry.Sources (#437)

* Bug Fixes
  * Fix dialyzer reporting unmatched_return for Sentry.PlugCapture (#436)
  * Align Sentry event levels with Elixir logging levels (#439)

## 8.0.2 (2020-09-06)

* Enhancements
  * Log error when JSON is unencodable (#429)
  * Set logger event level to logger message level (#430)
  * Limit breadcrumbs on add_breadcrumb (#431)

## 8.0.1 (2020-08-08)

* Enhancements
  * Add plug parsing errors to list of default excluded params (#414)
  * Make Sentry.PlugContext.scrub\_map public (#417)
  * Allow users to configure maximum number of breadcrumbs (#418)

## 8.0.0 (2020-07-13)
[7.x -> 8.0 Upgrade Guide](https://gist.github.com/mitchellhenke/dce120a5515565076b13962ee0be749b)

* Bug Fixes
  * Fix documentation for `Sentry.PlugContext` (#410)

## 8.0.0-rc.2 (2020-07-01)
* Bug Fixes
  * Fix trying to transform erlang error coming from PlugCapture (#406)

## 8.0.0-rc.1 (2020-06-29)

* Bug Fixes
  * Remove changes that were unintentionally included in build

## 8.0.0-rc.0 (2020-06-24)

* Enhancements
  * Cache environment config in application config (#393)
  * Allow configuring LoggerBackend to send all messages, not just exceptions (e.g. `Logger.error("I am an error message")`)

* Bug Fixes
  * fix request url port in payloads for HTTPS requests  (#391)

* Breaking Changes
  * Change default `included_environments` to only include `:prod` by default (#370)
  * Change default event send type to :none instead of :async (#341)
  * Make hackney an optional dependency, and simplify Sentry.HTTPClient behaviour (#400)
  * Use Logger.metadata for Sentry.Context, no longer return metadata values on set_* functions, and rename `set_http_context` to `set_request_context` (#401)
  * Move excluded exceptions from Sentry.Plug to Sentry.DefaultEventFilter (#402)
  * Remove Sentry.Plug and Sentry.Phoenix.Endpoint in favor of Sentry.PlugContext and Sentry.PlugCapture (#402)
  * Remove feedback form rendering and configuration (#402)
  * Logger metadata is now specified by key in LoggerBackend instead of enabled/disabled (#403)
  * Require Elixir 1.10 and optionally plug_cowboy 2.3 (#403)
  * `Sentry.capture_exception/1` now only accepts exceptions (#403)

## 7.2.4 (2020-03-09)

* Enhancements
  * Allow configuring gather feedback form for Sentry.Plug errors (#387)

## 7.2.3 (2020-02-27)

* Enhancements
  * Allow gathering feedback from Sentry.Plug errors (#385)

## 7.2.2 (2020-02-13)

* Bug Fixes
  * Ensure stacktrace is list in LoggerBackend (#380)

## 7.2.1 (2019-12-05)

* Bug Fixes
  * Improve documentation for `Sentry.Client.send_event/2` (#367)
  * Fix potential Logger deadlock (#372)
  * Pass the same exception for NoRouteError in `Sentry.Phoenix.Endpoint` (#376)
  * Handle new MFA for duplicate Plug errors (#377)
  * Update docs to recommend using application environment config for adding `Sentry.LoggerBackend` (#379)

## 7.2.0 (2019-10-23)

* Enhancements
  * Allow filtering of Events using `before_send_event` (#364)

* Bug Fixes
  * Remove newline from Logger for API error (#351)
  * Add docs for Sentry.Context (#352)
  * Avoid error duplication for Plug errors (#355)
  * Fix issue in Sentry.Sources docs around recompilation (#357)

## 7.1.0 (2019-06-11)

* Enhancements
  * Option to include `Logger.metadata` in `Sentry.LoggerBackend` (#338)
  * Send maximum length of args in stacktrace (#340)
  * Fix dialyzer warning when using Sentry.Phoenix.Endpoint (#344)

* Bug Fixes
  * Fix documentation error relating to File.cwd!() (#346)
  * Add parens to File.cwd!() in documentation (#347)
  * Check that DSN is binary (#348)

## 7.0.6 (2019-04-17)

* Enhancements
  * Allow configuring Sentry log level (#334)

## 7.0.5 (2019-04-05)

* Bug Fixes
  * Strip leading "Elixir." from module name on error type (#330)

## 7.0.4 (2019-02-12)

* Bug Fixes
  * Do not error if you cannot format the remote IP or port (#326)

## 7.0.3 (2018-11-14)

* Bug Fixes
  * Fix issue from using spawn\_link stacktrace (#315)
  * Relax plug\_cowboy versions (#314)

## 7.0.2 (2018-11-01)

* Bug Fixes
  * Fix sending Phoenix.Router.NoRouteError when using Sentry.Phoenix.Endpoint (#309)

## 7.0.1 (2018-10-01)

* Enhancements
  * Remove Poison from applications list (#306)

## 7.0.0 (2018-09-07)

* Enhancements
  * Implement `Sentry.LoggerBackend`

* Breaking Changes
  * Replace Poison with configurable JSON library
  * Require Elixir 1.7+
  * Remove `Sentry.Logger`

## 6.4.2 (2018-09-05)

* Enhancements
  * Add deps reporting back (#305 / #301)

## 6.4.1 (2018-07-26)

* Bug Fixes
  * Remove UUID dependency (#298)
  * Fix link in documentation (#300)

## 6.4.0 (2018-07-02)

* Enhancements
  * Add documentation detail around including source code (#287)
  * Document fingerprinting (#288)
  * Document `Sentry.Context` (#289)
  * Add CONTRIBUTING.md (#290)
  * Document cookie scrubber (#291)
  * Document testing with Sentry (#292)

* Bug Fixes
  * Change `report_deps` default value to false to avoid compiler bug (#285)
  * Limit size of messages (#293)
  * Use `elixir_uuid` instead of `uuid` (#295)

## 6.3.0 (2018-06-26)

* Enhancements
  * Use the stacktrace passed to Sentry.Event.transform_exception/2 when calling Exception.normalize/3 (#266)
  * Reduce Logger noise in HTTP Client (#274)
  * Use `Plug.Conn.get_peer_data/1` (#273)

* Bug Fixes
  * Add documentation for capturing arbitrary events (#272)
  * Fix typo in README.md (#277)

## 6.2.1 (2018-04-24)

* Enhancements
  * Accept public key DSNs (#263)

## 6.2.0 (2018-04-04)

* Enhancements
  * Allow overriding in Sentry.Plug (#261)
  * Implement Sentry.Phoenix.Endpoint to capture errors in Phoenix.Endpoint (#259)
* Bug Fixes
  * Fix sending events from remote\_console (#262)
  * Add filter option to configuration table in README (#255)
  * Default to not sending cookies, but allow configuration to send (#254)
  * Do not raise on invalid DSN (#218)

## 6.1.0 (2017-12-07)

* Enhancements
  * Elixir 1.6.0 formatted (#246)
  * Improve documentation around source code compilation (#242)
  * Update typespecs (#249)
  * Report errors from :kernel.spawn processes (#251)
* Bug Fixes
  * Fix doc typos (#245)
  * Remove Sentry.Event compile warning (#248)
  * Fix enable\_source\_code\_context configuration (#247)

## 6.0.5 (2017-12-07)

* Enhancements
  * Improve README documentation (#236)
  * Fix GenEvent warning (#237, #239)
* Bug Fixes
  * Fix error\_type reported in Sentry.Plug (#238)

## 6.0.4 (2017-11-20)

* Enhancements
  * Allow string for included_environments by splitting on commas (#234)
* Bug Fixes
  * Handle :error when sending test event (#228)

## 6.0.3 (2017-11-01)

* Enhancements
  * Fix tests for differing versions of Erlang/Elixir (#221)
* Bug Fixes
  * Fix invalid value for stacktrace via Event rendering layer (#224)

## 6.0.2 (2017-10-03)

* Enhancements
  * Improve Sentry.Logger documentation (#217)
* Bug Fixes
  * Handle Plug.Upload during scrubbing (#208)
  * Do not check DSN for source\_code\_path_pattern configuration (#211)
  * Fix culprit ambiguity (#214)

## 6.0.1 (2017-09-06)

* Bug Fixes
  * Fix filters and test mix task (#206)
* Enhancements
  * Improve README clarity (#202)

## 6.0.0 (2017-08-29)

See these [`5.0.0` to `6.0.0` upgrade instructions](https://gist.github.com/mitchellhenke/ffe2048e708fd7dd32d8d0a843daddf3) to update your existing app.

* Breaking Changes
  * Remove use\_error\_logger configuration (#196)
  * enable\_source\_code\_context is no longer required configuration (#201)
* Bug Fixes
  * Fix README error (#197)
  * Prevent overwriting server\_name option (#200)
* Enhancements
  * Scrubbing of nested maps (#192)
  * Allow Hackney 1.9 and later (#199)

## 5.0.1 (2017-07-18)
* Bug Fixes
  * Fix logger and context usage (#185)

## 5.0.0 (2017-07-10)
* Backward incompatible changes
  * Allow specifying sync/async/none when getting result of sending event (#174)
* Enhancements
  * Modules (#182)
  * Config from system and DSN (#180)
  * App Frames (#177)
  * Sampling (#176)
  * Post event hook (#175)
  * Improve documentation around recompilation for source code context (#171)
  * Use better arity logic in stacktraces (#170)
  * Allow custom fingerprinting (#160)
* Bug Fixes
  * Fix README typo (#159)
  * Fix the backoff to really be exponential (#162)

## 4.0.3 (2017-05-17)

* Enhancements
  * Update and improve Travis build matrix (#155)
  * Specify behaviour for Sentry HTTP clients (#158)

## 4.0.2 (2017-04-26)

* Enhancements
  * Relax hackney requirements

## 4.0.1 (2017-04-25)

* Enhancements
  * Bump hackney to a version that fixes major bug (#153)

## 4.0.0 (2017-04-20)

See these [`3.0.0` to `4.0.0` upgrade instructions](https://gist.github.com/mitchellhenke/5248b3073f113309fa25550a0e4126d4) to update your existing app.

* Enhancements
  * Bump hackney to a version that isn't retired (#135)
  * Improve Logger reporting (#136)
  * Accept keyword lists in `Sentry.Context.add_breadcrumb/1` (#139)
  * Add elements to beginning of breadcrumbs list for performance (#141)
  * Close unread hackney responses properly (#149)
  * Improve `Sentry.Client` code style (#147)
  * Fix invalid specs in `Sentry` methods (#146)
  * Allow setting client at runtime (#150)
* Backward incompatible changes
  * Return `:ignored` instead of `{:ok, ""}` when event is not sent because environment\_name is not in included\_environments in `Sentry.send_event`, `Sentry.capture_exception`, or `Sentry.capture_message` (#146)
  * Return `:ignored` and log warning instead of returning `{:ok, "Sentry: unable to parse exception"}` when unable to parse exception in `Sentry.send_event`, `Sentry.capture_exception`, or `Sentry.capture_message` (#146)
  * Return `{:ok, Task}` instead of `Task` when an event is successfully sent with `Sentry.send_event`, `Sentry.capture_exception`, or `Sentry.capture_message` (#146)
  * Ignore non-existent route exceptions (#110)
  * Sending source code as context when reporting errors (#138)

## 3.0.0 (2017-03-02)
* Enhancements
  * Add dialyzer support (#128)
* Backward incompatible changes
  * Fix default configuration (#124)
  * Start and use separate Sentry hackney pool instead of default (#130)
  * Return `:error` instead of raising when encoding invalid JSON (#131)

## 2.2.0 (2017-02-15)

* Enhancements
  * Allow setting `hackney_opts`
  * Add `Sentry.capture_message/1`
  * Allow reading `:dsn` from System at runtime by configuring as `{:system, "ENV_VAR"}`

## 2.1.0 (2016-12-17)

* Enhancements
  * Allow filtering which exceptions are sent via `Sentry.EventFilter` behaviour
  * Add `Sentry.Context.set_http_context/1`

* Bug Fixes
  * Fix usage of deprecated modules
  * Fix README documentation
  * Fix timestamp parameter format

## 2.0.2 (2016-12-08)

* Bug Fixes
  * Fix regex checking of non-binary values

## 2.0.1 (2016-12-05)

* Bug Fixes
  * Fix compilation error when Plug is not available

## 2.0.0 (2016-11-28)

* Enhancements
  * Return a task when sending a Sentry event
  * Provide default scrubber for request body and headers (`Sentry.Plug.default_body_scrubber` and `Sentry.Plug.default_header_scrubber`)
  * Header scrubbing can now be configured with `:header_scrubber`

* Bug Fixes
  * Ensure `mix sentry.send_test_event` finishes sending event before ending Mix task

* Backward incompatible changes
  * `Sentry.capture_exception/1` now returns a `Task` instead of `{:ok, PID}`
  * Sentry.Plug `:scrubber` option has been removed in favor of the more descriptive `:body_scrubber`option, which defaults to newly added `Sentry.Plug.default_scrubber/1`
  * New option for Sentry.Plug `:header_scrubber` defaults to newly added `Sentry.Plug.default_header_scrubber/1`
  * Request bodies were not previously sent by default.  Because of above change, request bodies are now sent by default after being scrubbed by default scrubber.  To prevent sending any data, `:body_scrubber` should be set to `nil`
