defmodule Sentry.LoggerHandler.LogsTest do
  use Sentry.Case, async: false

  import Sentry.TestHelpers
  import Sentry.Test.Assertions

  alias Sentry.Test, as: SentryTest
  alias Sentry.TelemetryProcessor

  require Logger
  require OpenTelemetry.Tracer, as: Tracer

  @moduletag :capture_log

  setup do
    SentryTest.setup_sentry(logs: [level: :info])
  end

  setup :add_logs_handler

  describe "adding handler" do
    test "accepts configuration", %{handler_name: handler_name} do
      assert {:ok, config} = :logger.get_handler_config(handler_name)
      assert is_struct(config.config, Sentry.LoggerHandler)
    end
  end

  describe "logging with handler" do
    test "creates log event and adds to buffer" do
      Logger.info("Test log message")

      log = assert_sentry_log(:info, "Test log message")
      assert is_number(log.timestamp)
    end

    test "filters logs below configured level", %{handler_name: handler_name} do
      reconfigure_logs_handler(handler_name, level: :warning)

      initial_size = TelemetryProcessor.buffer_size(:log)

      Logger.info("Info message should be filtered")
      Logger.debug("Debug message should be filtered")

      wait_for_buffer_stable(nil, initial_size)

      assert TelemetryProcessor.buffer_size(:log) == initial_size
    end

    test "accepts logs at or above configured level" do
      Logger.info("Info message")
      Logger.warning("Warning message")
      Logger.error("Error message")

      assert_sentry_log(:info, "Info message")
      assert_sentry_log(:warn, "Warning message")
      assert_sentry_log(:error, "Error message")
    end

    test "filters excluded domains", %{handler_name: handler_name} do
      reconfigure_logs_handler(handler_name, excluded_domains: [:cowboy])

      initial_size = TelemetryProcessor.buffer_size(:log)

      Logger.info("Cowboy message", domain: [:cowboy])

      wait_for_buffer_stable(nil, initial_size)

      assert TelemetryProcessor.buffer_size(:log) == initial_size
    end

    test "includes logs from non-excluded domains", %{handler_name: handler_name} do
      reconfigure_logs_handler(handler_name, excluded_domains: [:cowboy])

      initial_size = TelemetryProcessor.buffer_size(:log)

      Logger.info("Regular message")
      Logger.info("Phoenix message", domain: [:phoenix])

      assert_buffer_size(nil, initial_size + 2)
    end

    test "includes metadata as attributes", %{handler_name: handler_name} do
      reconfigure_logs_handler(handler_name, metadata: [:request_id, :user_id])

      Logger.metadata(request_id: "abc123", user_id: 42, other_meta: "should not be included")
      Logger.info("Request processed")

      log =
        assert_sentry_log(:info, "Request processed",
          attributes: %{request_id: "abc123", user_id: 42}
        )

      refute Map.has_key?(log.attributes, :other_meta)
    end

    test "safely serializes struct metadata as string attributes", %{handler_name: handler_name} do
      reconfigure_logs_handler(handler_name, metadata: [:my_uri])

      uri = URI.parse("https://example.com/path")
      Logger.metadata(my_uri: uri)
      Logger.info("Request with struct metadata")

      # Structs are stringified via inspect/1 when the envelope is built; the
      # collected LogEvent still holds the original struct.
      log = assert_sentry_log(:info, "Request with struct metadata")
      assert log.attributes[:my_uri] == uri
    end

    test "includes all metadata when configured with :all", %{handler_name: handler_name} do
      reconfigure_logs_handler(handler_name, metadata: :all)

      Logger.metadata(request_id: "abc123", user_id: 42, custom_field: "value")
      Logger.info("Request with metadata")

      assert_sentry_log(:info, "Request with metadata",
        attributes: %{request_id: "abc123", user_id: 42, custom_field: "value"}
      )
    end

    test "freezes structured-logs config at setup and ignores later config changes" do
      # The handler was attached in setup with logs level :info. Raising the level
      # afterwards must NOT affect the already-attached handler, because the logs
      # settings are frozen into the handler config when it is set up.
      put_test_config(logs: [level: :error])

      Logger.info("Frozen info message")

      assert_sentry_log(:info, "Frozen info message")
    end

    test "reconfiguring the handler through its own mechanism picks up new logs settings",
         %{handler_name: handler_name} do
      # The handler was attached in setup at logs level :info. Reconfiguring it through
      # the handler's own OTP mechanism with a new config updates the frozen settings.

      put_test_config(logs: [level: :warning])

      assert :ok =
               :logger.update_handler_config(
                 handler_name,
                 :config,
                 handler_config_from_logs()
               )

      initial_size = TelemetryProcessor.buffer_size(:log)

      # Below the new level: now filtered by the reconfigured handler.
      Logger.info("Info message should now be filtered")
      wait_for_buffer_stable(nil, initial_size)
      assert TelemetryProcessor.buffer_size(:log) == initial_size

      # At or above the new level: still captured, confirming the handler picked up
      # the new settings rather than being disabled.
      Logger.warning("Warning message should be captured")
      assert_sentry_log(:warn, "Warning message should be captured")
    end

    test "a manually-added handler sends structured logs", %{handler_name: handler_name} do
      :ok = :logger.remove_handler(handler_name)

      manual_handler_name = :"sentry_logs_handler_manual_#{System.unique_integer([:positive])}"

      assert :ok =
               :logger.add_handler(manual_handler_name, Sentry.LoggerHandler, %{config: %{}})

      on_exit(fn -> _ = :logger.remove_handler(manual_handler_name) end)

      Logger.info("Manually-added handler message")

      assert_sentry_log(:info, "Manually-added handler message")
    end

    test "does not send structured logs when logs.level is not set", %{
      handler_name: handler_name
    } do
      :ok = :logger.remove_handler(handler_name)

      put_test_config(logs: [capture_log_messages: true])

      disabled_handler_name =
        :"sentry_logs_handler_disabled_#{System.unique_integer([:positive])}"

      assert :ok =
               :logger.add_handler(disabled_handler_name, Sentry.LoggerHandler, %{config: %{}})

      on_exit(fn -> _ = :logger.remove_handler(disabled_handler_name) end)

      initial_size = TelemetryProcessor.buffer_size(:log)

      Logger.info("Message with logs disabled")

      wait_for_buffer_stable(nil, initial_size)
      assert TelemetryProcessor.buffer_size(:log) == initial_size
    end

    test "a manually-added handler sets its own logs level", %{handler_name: handler_name} do
      :ok = :logger.remove_handler(handler_name)

      put_test_config(logs: [capture_log_messages: true])

      own_level_handler_name = :"sentry_logs_handler_own_#{System.unique_integer([:positive])}"

      assert :ok =
               :logger.add_handler(own_level_handler_name, Sentry.LoggerHandler, %{
                 config: %{logs_level: :info}
               })

      on_exit(fn -> _ = :logger.remove_handler(own_level_handler_name) end)

      Logger.info("Handler-level logs level message")

      assert_sentry_log(:info, "Handler-level logs level message")
    end

    test "generates trace_id when no trace context is available" do
      Logger.info("Log without trace")

      log = assert_sentry_log(:info, "Log without trace")
      assert is_binary(log.trace_id)
      assert log.trace_id =~ ~r/^[0-9a-f]{32}$/
    end

    test "captures message template with %s parameters via Logger metadata" do
      Logger.info("User %s logged in from %s", parameters: ["jane_doe", "192.168.1.1"])

      log = assert_sentry_log(:info, "User jane_doe logged in from 192.168.1.1")
      assert log.template == "User %s logged in from %s"
      assert log.parameters == ["jane_doe", "192.168.1.1"]
    end

    test "captures message template with %{key} named parameters" do
      Logger.info("Hello %{name} from %{city}", parameters: %{name: "Jane", city: "NYC"})

      log = assert_sentry_log(:info, "Hello Jane from NYC")
      assert log.template == "Hello %{name} from %{city}"
      assert log.parameters == ["Jane", "NYC"]
    end

    test "excludes named parameters that were not provided" do
      Logger.info("Hi %{name} from %{city}", parameters: %{name: "J"})

      log = assert_sentry_log(:info, "Hi J from %{city}")
      assert log.template == "Hi %{name} from %{city}"
      assert log.parameters == ["J"]

      attributes = Sentry.LogEvent.to_map(log).attributes
      assert attributes["sentry.message.parameter.0"].value == "J"
      refute Map.has_key?(attributes, "sentry.message.parameter.1")

      Logger.info("Hey %{name} from %{city}", parameters: %{city: "Oslo"})

      log = assert_sentry_log(:info, "Hey %{name} from Oslo")
      assert log.parameters == ["Oslo"]

      attributes = Sentry.LogEvent.to_map(log).attributes
      refute Map.has_key?(attributes, "sentry.message.parameter.0")
      assert attributes["sentry.message.parameter.1"].value == "Oslo"
    end

    test "does not report a parameter under the index of an earlier missing placeholder" do
      Logger.info("Hey %{name} from %{city}", parameters: %{city: "Oslo"})

      log = assert_sentry_log(:info, "Hey %{name} from Oslo")

      attributes = Sentry.LogEvent.to_map(log).attributes
      refute Map.has_key?(attributes, "sentry.message.parameter.0")
      assert attributes["sentry.message.parameter.1"].value == "Oslo"
    end

    test "keeps explicitly provided nil named parameters" do
      Logger.info("Hi %{name} from %{city}", parameters: %{name: "J", city: nil})

      log = assert_sentry_log(:info, "Hi J from nil")
      assert log.template == "Hi %{name} from %{city}"
      assert log.parameters == ["J", "nil"]
    end

    test "does not include template attributes when no named parameters match" do
      Logger.info("Hi %{name} from %{city}", parameters: %{country: "Norway"})

      log = assert_sentry_log(:info, "Hi %{name} from %{city}")
      assert is_nil(log.template)
      assert is_nil(log.parameters)

      attributes = Sentry.LogEvent.to_map(log).attributes
      refute Map.has_key?(attributes, "sentry.message.template")

      refute Enum.any?(
               Map.keys(attributes),
               &String.starts_with?(&1, "sentry.message.parameter.")
             )
    end

    test "does not include template attributes for plain string messages" do
      Logger.info("Simple log message")

      log = assert_sentry_log(:info, "Simple log message")
      assert is_nil(log.template)
      assert is_nil(log.parameters)
    end
  end

  describe "capturing Logger messages as Sentry events (logs.capture_log_messages)" do
    setup %{handler_name: handler_name} do
      :ok = :logger.remove_handler(handler_name)

      put_test_config(
        logs: [
          level: :info,
          metadata: :all,
          capture_log_messages: true,
          capture_level: :error,
          capture_metadata: :all
        ]
      )

      name = :"sentry_capture_handler_#{System.unique_integer([:positive])}"

      handler_config = handler_config_from_logs()

      assert :ok = :logger.add_handler(name, Sentry.LoggerHandler, %{config: handler_config})

      on_exit(fn -> _ = :logger.remove_handler(name) end)

      %{handler_name: name}
    end

    test "Logger.error is sent as both a captured event and a structured log" do
      Logger.error("boom from logger")

      assert_sentry_report(:event, message: %{formatted: "boom from logger"})
      assert_sentry_log(:error, "boom from logger")
    end

    test "messages below :capture_level are sent as logs but not as captured events" do
      Logger.info("just an info line")
      Logger.warning("a warning line")

      assert_sentry_log(:info, "just an info line")
      assert_sentry_log(:warn, "a warning line")

      assert SentryTest.pop_sentry_reports() == []
    end

    test "structured log keyword data is reported as a captured event too" do
      Logger.error(some: "structured", value: 42)

      event = assert_sentry_report(:event, [])
      assert event.message.formatted =~ "structured"
    end

    test "includes custom Logger metadata in the captured event" do
      Logger.error("Hello Buggy Bug", some_info: "boom!")

      event = assert_sentry_report(:event, message: %{formatted: "Hello Buggy Bug"})
      assert event.extra.logger_metadata.some_info == "boom!"
    end

    test "logs.metadata feeds the logs feature but not captured events (capture_metadata governs that)",
         %{handler_name: handler_name} do
      :ok = :logger.remove_handler(handler_name)

      # Metadata is configured for the logs feature, but capture_metadata is left at its
      # default ([]), so captured events must not include the metadata.
      put_test_config(
        logs: [
          level: :info,
          metadata: :all,
          capture_log_messages: true,
          capture_level: :error,
          capture_metadata: []
        ]
      )

      name = :"sentry_no_capture_meta_#{System.unique_integer([:positive])}"

      handler_config = handler_config_from_logs()

      assert :ok = :logger.add_handler(name, Sentry.LoggerHandler, %{config: handler_config})
      on_exit(fn -> _ = :logger.remove_handler(name) end)

      Logger.error("no meta in event", secret_info: "hidden")

      event = assert_sentry_report(:event, message: %{formatted: "no meta in event"})
      assert event.extra.logger_metadata == %{}

      # The structured log still carries the metadata, since :metadata is :all.
      log = assert_sentry_log(:error, "no meta in event")
      assert log.attributes[:secret_info] == "hidden"
    end

    test "capture_excluded_domains drops captured events but keeps the structured log",
         %{handler_name: handler_name} do
      :ok = :logger.remove_handler(handler_name)

      # The domain is excluded from captured events but not from the logs feature.
      put_test_config(
        logs: [
          level: :info,
          excluded_domains: [],
          capture_log_messages: true,
          capture_level: :error,
          capture_excluded_domains: [:myapp]
        ]
      )

      name = :"sentry_excluded_domain_#{System.unique_integer([:positive])}"

      handler_config = handler_config_from_logs()

      assert :ok = :logger.add_handler(name, Sentry.LoggerHandler, %{config: handler_config})
      on_exit(fn -> _ = :logger.remove_handler(name) end)

      Logger.error("error from excluded domain", domain: [:myapp])

      # The structured log is still captured (logs feature :excluded_domains is []).
      assert_sentry_log(:error, "error from excluded domain")
      # But no captured event, because the domain is in :capture_excluded_domains.
      assert SentryTest.pop_sentry_reports() == []
    end
  end

  describe "OpenTelemetry integration" do
    test "links a log to the active span" do
      span_ctx =
        Tracer.with_span "test_span" do
          Logger.info("Log inside OTel span")
          Tracer.current_span_ctx()
        end

      log = assert_sentry_log(:info, "Log inside OTel span")
      assert log.trace_id == :otel_span.hex_trace_id(span_ctx)
      assert log.span_id == :otel_span.hex_span_id(span_ctx)
    end

    test "does not link a log to a span that has ended" do
      span_ctx = Tracer.with_span("test_span", do: Tracer.current_span_ctx())

      Logger.info("Log after OTel span")

      log = assert_sentry_log(:info, "Log after OTel span")
      assert log.trace_id =~ ~r/^[0-9a-f]{32}$/
      assert log.trace_id != :otel_span.hex_trace_id(span_ctx)
      assert log.span_id == nil
    end

    test "prefers trace_id and span_id from the logger metadata over the active span" do
      trace_id = String.duplicate("a", 32)
      span_id = String.duplicate("b", 16)

      Tracer.with_span "test_span" do
        Logger.info("Log with its own trace", trace_id: trace_id, span_id: span_id)
      end

      log = assert_sentry_log(:info, "Log with its own trace")
      assert log.trace_id == trace_id
      assert log.span_id == span_id
    end
  end

  describe "OpenTelemetry integration with opentelemetry_logger_metadata" do
    setup do
      :ok = OpentelemetryLoggerMetadata.setup()

      on_exit(fn ->
        _ = :logger.remove_primary_filter(:opentelemetry_logger_metadata)
      end)

      :ok
    end

    test "automatically includes trace context from OpenTelemetry spans" do
      Tracer.with_span "test_span" do
        Logger.info("Log inside OTel span")
      end

      log = assert_sentry_log(:info, "Log inside OTel span")
      assert log.trace_id =~ ~r/^[0-9a-f]{32}$/
      assert log.span_id =~ ~r/^[0-9a-f]{16}$/
    end

    test "includes trace context from nested OpenTelemetry spans" do
      Tracer.with_span "parent_span" do
        Logger.info("Log in parent span")

        Tracer.with_span "child_span" do
          Logger.info("Log in child span")
        end
      end

      parent_log = assert_sentry_log(:info, "Log in parent span")
      child_log = assert_sentry_log(:info, "Log in child span")

      assert parent_log.trace_id == child_log.trace_id
      assert parent_log.span_id != child_log.span_id
    end

    test "works out-of-the-box when handler is configured" do
      Tracer.with_span "api_call" do
        Logger.info("Processing API request")
      end

      log = assert_sentry_log(:info, "Processing API request")
      assert log.trace_id =~ ~r/^[0-9a-f]{32}$/
      assert is_binary(log.span_id)
    end
  end

  describe "before_send_log callback" do
    # `put_test_config(before_send_log: ...)` replaces the collector wrapper
    # installed by setup_sentry/1, so we install our own wrapper that applies
    # the user's logic and writes the (possibly modified) log event directly
    # into the test's ETS collector.
    defp install_before_send_log(user_fn) do
      collector_table = Process.get(:sentry_test_collector)

      apply_fn = fn event ->
        case user_fn do
          {mod, fun} -> apply(mod, fun, [event])
          fun when is_function(fun, 1) -> fun.(event)
        end
      end

      put_test_config(
        before_send_log: fn log_event ->
          case apply_fn.(log_event) do
            nil ->
              nil

            false ->
              false

            modified ->
              :ets.insert(
                collector_table,
                {System.unique_integer([:monotonic]), modified}
              )

              modified
          end
        end
      )
    end

    test "allows modifying log events before sending" do
      install_before_send_log(fn log_event ->
        %{log_event | attributes: Map.put(log_event.attributes, "custom_attr", "injected")}
      end)

      Logger.info("Test message")

      log = assert_sentry_log(:info, "Test message")
      assert log.attributes["custom_attr"] == "injected"
    end

    test "filters out log events when callback returns nil" do
      install_before_send_log(fn log_event ->
        if String.contains?(log_event.body, "should_be_filtered"), do: nil, else: log_event
      end)

      Logger.info("This message should_be_filtered")
      Logger.info("This message should pass")

      assert_sentry_log(:info, "This message should pass")
      assert SentryTest.pop_sentry_logs() == []
    end

    test "filters out log events when callback returns false" do
      install_before_send_log(fn log_event ->
        if String.contains?(log_event.body, "drop_me"), do: false, else: log_event
      end)

      Logger.info("drop_me please")
      Logger.info("Keep this message")

      assert_sentry_log(:info, "Keep this message")
      assert SentryTest.pop_sentry_logs() == []
    end

    test "supports MFA tuple callback format" do
      install_before_send_log({__MODULE__, :before_send_log_callback})

      Logger.info("Test MFA callback")

      log = assert_sentry_log(:info, "Test MFA callback")
      assert log.attributes["mfa_added"] == "true"
    end

    test "does not send any logs when all are filtered" do
      install_before_send_log(fn _log_event -> nil end)

      Logger.info("All messages filtered 1")
      Logger.info("All messages filtered 2")

      TelemetryProcessor.flush()
      assert SentryTest.pop_sentry_logs() == []
    end
  end

  def before_send_log_callback(log_event) do
    %{log_event | attributes: Map.put(log_event.attributes, "mfa_added", "true")}
  end

  defp add_logs_handler(_context) do
    handler_name = :"sentry_logs_handler_#{System.unique_integer([:positive])}"

    handler_config = %{config: handler_config_from_logs()}

    assert :ok = :logger.add_handler(handler_name, Sentry.LoggerHandler, handler_config)

    on_exit(fn ->
      _ = :logger.remove_handler(handler_name)
    end)

    %{handler_name: handler_name}
  end

  # The structured-logs settings (level, excluded_domains, metadata) are frozen into
  # the handler config when the handler is set up, so changing the :logs config after
  # the handler is attached has no effect. To exercise a different logs configuration,
  # tests remove the handler added in setup, set the desired :logs config, and attach a
  # fresh handler with that config.
  defp reconfigure_logs_handler(handler_name, logs_config) do
    :ok = :logger.remove_handler(handler_name)

    put_test_config(logs: Keyword.put_new(logs_config, :level, :info))

    new_handler_name = :"sentry_logs_handler_#{System.unique_integer([:positive])}"

    assert :ok =
             :logger.add_handler(new_handler_name, Sentry.LoggerHandler, %{
               config: handler_config_from_logs()
             })

    on_exit(fn -> _ = :logger.remove_handler(new_handler_name) end)

    new_handler_name
  end

  defp handler_config_from_logs do
    logs = Sentry.Config.logs()

    [
      capture_log_messages: Keyword.fetch!(logs, :capture_log_messages),
      capture_level: Keyword.fetch!(logs, :capture_level),
      capture_metadata: Keyword.fetch!(logs, :capture_metadata),
      capture_excluded_domains: Keyword.fetch!(logs, :capture_excluded_domains),
      logs_level: Keyword.fetch!(logs, :level),
      logs_metadata: Keyword.fetch!(logs, :metadata),
      logs_excluded_domains: Keyword.fetch!(logs, :excluded_domains)
    ]
  end

  defp assert_buffer_size(_buffer, expected_size, timeout \\ 1000) do
    wait_until(fn -> TelemetryProcessor.buffer_size(:log) == expected_size end, timeout)
    assert TelemetryProcessor.buffer_size(:log) == expected_size
  end

  defp wait_for_buffer_stable(_buffer, expected_size, timeout \\ 1000) do
    wait_until(fn -> TelemetryProcessor.buffer_size(:log) == expected_size end, timeout)
  end
end
