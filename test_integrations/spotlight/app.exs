# Test app for .github/workflows/spotlight.yml
rates =
  case System.fetch_env("TEST_SAMPLE_RATE") do
    {:ok, value} ->
      {rate, ""} = Float.parse(value)
      [sample_rate: rate, traces_sample_rate: rate]

    :error ->
      []
  end

spotlight =
  case System.get_env("TEST_SPOTLIGHT") do
    "true" -> true
    "false" -> false
    url_or_nil -> url_or_nil
  end

Application.put_all_env(
  sentry: rates ++ [spotlight: spotlight, logs: [level: :info]],
  opentelemetry: [
    text_map_propagators: [Sentry.OpenTelemetry.Propagator],
    span_processor: {Sentry.OpenTelemetry.SpanProcessor, []},
    sampler: {Sentry.OpenTelemetry.Sampler, []}
  ]
)

{:ok, _apps} = Application.ensure_all_started([:inets, :opentelemetry, :sentry])

require Logger
require OpenTelemetry.Tracer

for round <- 1..String.to_integer(System.fetch_env!("TEST_ROUNDS")) do
  if round > 1, do: Process.sleep(1_000)

  OpenTelemetry.Tracer.with_span "test-span" do
    Sentry.capture_message("test-error #{round}")
    Logger.info("test-log")
    Sentry.Metrics.count("test-metric", 1)

    headers = for {name, value} <- :otel_propagator_text_map.inject([]), do: {~c"#{name}", value}
    url = String.to_charlist(System.fetch_env!("TEST_REQUEST_URL"))
    {:ok, _response} = :httpc.request(:get, {url, headers}, [], [])
  end
end

Sentry.flush()
