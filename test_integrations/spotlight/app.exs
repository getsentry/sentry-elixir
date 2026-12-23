# Test app for .github/workflows/spotlight.yml
rate = "TEST_SAMPLE_RATE" |> System.fetch_env!() |> Float.parse() |> elem(0)

spotlight =
  case System.get_env("TEST_SPOTLIGHT") do
    "true" -> true
    "false" -> false
    url_or_nil -> url_or_nil
  end

Application.put_all_env(
  sentry: [
    sample_rate: rate,
    traces_sample_rate: rate,
    spotlight: spotlight,
    logs: [level: :info]
  ],
  opentelemetry: [
    span_processor: {Sentry.OpenTelemetry.SpanProcessor, []},
    sampler: {Sentry.OpenTelemetry.Sampler, []}
  ]
)

{:ok, _apps} = Application.ensure_all_started([:opentelemetry, :sentry])

require Logger
require OpenTelemetry.Tracer

for round <- 1..String.to_integer(System.fetch_env!("TEST_ROUNDS")) do
  if round > 1, do: Process.sleep(1_000)

  OpenTelemetry.Tracer.with_span "test-span" do
    Sentry.capture_message("test-error #{round}")
    Logger.info("test-log")
    Sentry.Metrics.count("test-metric", 1)
  end
end

Sentry.flush()
