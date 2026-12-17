import Config

if config_env() == :test do
  config :sentry,
    environment_name: :test,
    tags: %{},
    enable_source_code_context: true,
    root_source_code_paths: [File.cwd!()],
    finch_request_opts: [receive_timeout: 50],
    send_result: :sync,
    send_max_attempts: 1,
    # Bypass handlers in the tests read raw request bodies.
    http_compression: false,
    dedup_events: false,
    test_mode: true,
    traces_sample_rate: 1.0

  config :sentry, request_retries: []

  if System.version() > "1.16.0" do
    config :logger, :default_handler, false

    config :sentry, :logger, [
      {:handler, :file_log, :logger_std_h,
       %{
         config: %{file: ~c"log/tests.log"},
         formatter: Logger.Formatter.new()
       }}
    ]
  else
    config :logger, backends: []
  end

  config :opentelemetry, span_processor: {Sentry.OpenTelemetry.SpanProcessor, []}

  config :opentelemetry,
    sampler: {Sentry.OpenTelemetry.Sampler, [drop: ["Elixir.Oban.Stager process"]]}
end

config :phoenix, :json_library, if(Code.ensure_loaded?(JSON), do: JSON, else: Jason)

config :sentry,
  client: Sentry.FinchClient
