defmodule Sentry.MetricsIntegrationTest do
  use Sentry.Case, async: false

  require OpenTelemetry.Tracer, as: Tracer

  import ExUnit.CaptureLog
  import Sentry.TestHelpers
  import Sentry.Test.Assertions

  alias Sentry.{Metrics, TelemetryProcessor}
  alias Sentry.Telemetry.Buffer

  setup do
    %{
      bypass: bypass,
      telemetry_processor: processor_name,
      ref: ref,
      client_report_sender: client_report_sender
    } =
      Sentry.Test.setup_sentry(
        collect_envelopes: true,
        telemetry_processor: [buffer_configs: %{metric: %{batch_size: 1}}]
      )

    %{
      processor: processor_name,
      ref: ref,
      bypass: bypass,
      client_report_sender: client_report_sender
    }
  end

  describe "metric batching" do
    test "sends metric events as batched envelopes", ctx do
      Metrics.count("metric.1", 1)
      Metrics.gauge("metric.2", 100)

      batches = collect_sentry_metric_items(ctx.ref, 2)
      assert length(batches) == 2

      for batch <- batches do
        assert %{"items" => [%{"type" => _}]} = batch
      end
    end

    test "flush drains metric buffer completely", ctx do
      # Use buffered mode
      put_test_config(send_result: :none)

      scheduler = TelemetryProcessor.get_scheduler(ctx.processor)
      :sys.suspend(scheduler)

      Metrics.count("flush.1", 1)
      Metrics.count("flush.2", 2)
      Metrics.count("flush.3", 3)

      buffer = TelemetryProcessor.get_buffer(ctx.processor, :metric)
      assert Buffer.size(buffer) == 3

      :sys.resume(scheduler)
      :ok = TelemetryProcessor.flush(ctx.processor)

      assert Buffer.size(buffer) == 0

      batches = collect_sentry_metric_items(ctx.ref, 3)
      assert length(batches) == 3
    end

    test "applies before_send_metric callback" do
      put_test_config(
        before_send_metric: fn metric ->
          if metric.value < 10, do: nil, else: metric
        end
      )

      Metrics.count("keep.me", 15)
      Metrics.count("drop.me", 5)

      assert_sentry_metric(:counter, name: "keep.me", value: 15)

      # The dropped metric never reaches the collector
      assert [] == Sentry.Test.pop_sentry_metrics()
    end

    test "callback can modify metrics before sending" do
      put_test_config(
        before_send_metric: fn metric ->
          %{metric | value: metric.value * 2}
        end
      )

      Metrics.count("test.metric", 5)

      assert_sentry_metric(:counter, name: "test.metric", value: 10)
    end
  end

  describe "before_send_metric callback that crashes" do
    test "drops the metric when the callback raises", ctx do
      assert_metric_dropped(ctx, fn _metric -> raise "boom" end)
    end

    test "drops the metric when the callback throws", ctx do
      assert_metric_dropped(ctx, fn _metric -> throw(:boom) end)
    end

    test "drops the metric when the callback exits", ctx do
      assert_metric_dropped(ctx, fn _metric -> exit(:boom) end)
    end

    test "records a callback_error outcome for the dropped metric", ctx do
      assert_metric_dropped(ctx, fn _metric -> raise "boom" end)

      assert %{
               {:callback_error, "trace_metric"} => 1,
               {:callback_error, "trace_metric_byte"} => bytes
             } = :sys.get_state(ctx.client_report_sender)

      assert bytes > 0
    end

    test "records no outcome for a metric the callback filters out", ctx do
      put_test_config(before_send_metric: fn _metric -> nil end)

      Metrics.count("drop.me", 1)
      :ok = TelemetryProcessor.flush(ctx.processor)

      assert :sys.get_state(ctx.client_report_sender) == %{}
    end
  end

  describe "metric envelope format" do
    test "metrics include all required fields", ctx do
      Metrics.count("test.counter", 42, unit: "request", attributes: %{method: "GET"})

      [[{header, %{"items" => [metric]} = payload}]] = collect_envelopes(ctx.ref, 1)
      assert header["content_type"] == "application/vnd.sentry.items.trace-metric+json"

      assert_sentry_report(metric,
        type: "counter",
        name: "test.counter",
        value: 42,
        unit: "request",
        attributes: %{
          :"sentry.sdk.name" => %{value: "sentry.elixir"},
          method: %{value: "GET"}
        }
      )

      assert payload["items"] |> hd() |> Map.get("timestamp")
    end

    test "metrics include environment and release" do
      put_test_config(environment_name: "production", release: "1.0.0")

      Metrics.gauge("memory.usage", 1024)

      assert_sentry_metric(:gauge,
        name: "memory.usage",
        attributes: %{
          "sentry.environment" => "production",
          "sentry.release" => "1.0.0"
        }
      )
    end

    test "all three metric types are supported" do
      Metrics.count("counter.metric", 1)
      Metrics.gauge("gauge.metric", 100)
      Metrics.distribution("distribution.metric", 3.14)

      assert_sentry_metric(:counter, name: "counter.metric")
      assert_sentry_metric(:gauge, name: "gauge.metric")
      assert_sentry_metric(:distribution, name: "distribution.metric")
    end
  end

  describe "sentry.is_localhost attribute" do
    test "is true for a metric recorded while serving a localhost request", ctx do
      serve_request("http://localhost:4000/checkout")

      Metrics.count("orders.placed", 1)

      assert is_localhost_attribute(ctx.ref) == %{"type" => "boolean", "value" => true}
    end

    test "is true for a metric recorded while serving a request to a loopback address", ctx do
      serve_request("http://[::1]:4000/checkout")

      Metrics.count("orders.placed", 1)

      assert is_localhost_attribute(ctx.ref) == %{"type" => "boolean", "value" => true}
    end

    test "is false for a metric recorded while serving a request to a public host", ctx do
      serve_request("https://shop.example.com/checkout")

      Metrics.count("orders.placed", 1)

      assert is_localhost_attribute(ctx.ref) == %{"type" => "boolean", "value" => false}
    end

    test "is false for a metric recorded outside of a request", ctx do
      Metrics.count("orders.placed", 1)

      assert is_localhost_attribute(ctx.ref) == %{"type" => "boolean", "value" => false}
    end

    test "uses the host classified by Plug when event request context is edited", ctx do
      serve_request("http://admin.localhost:4000/checkout")
      Sentry.Context.set_request_context(%{env: %{"SERVER_NAME" => "shop.example.com"}})

      Metrics.count("orders.placed", 1)

      assert is_localhost_attribute(ctx.ref) == %{"type" => "boolean", "value" => true}
    end

    test "uses the current request when the same process serves another request", ctx do
      serve_request("http://localhost:4000/checkout")
      serve_request("https://shop.example.com/checkout")

      Metrics.count("orders.placed", 1)

      assert is_localhost_attribute(ctx.ref) == %{"type" => "boolean", "value" => false}
    end

    test "is false after clearing request context", ctx do
      serve_request("http://localhost:4000/checkout")
      Sentry.Context.clear_all()

      Metrics.count("orders.placed", 1)

      assert is_localhost_attribute(ctx.ref) == %{"type" => "boolean", "value" => false}
    end

    test "recognizes 127.0.0.1 as localhost", ctx do
      serve_request("http://127.0.0.1:4000/checkout")

      Metrics.count("orders.placed", 1)

      assert is_localhost_attribute(ctx.ref) == %{"type" => "boolean", "value" => true}
    end

    test "excludes other IPv4 loopback hosts from localhost filtering", ctx do
      serve_request("http://127.0.0.2:4000/checkout")

      Metrics.count("orders.placed", 1)

      assert is_localhost_attribute(ctx.ref) == %{"type" => "boolean", "value" => false}
    end
  end

  describe "trace context on recorded metrics" do
    test "records the metric with the trace of the surrounding span", ctx do
      put_test_config(traces_sample_rate: 1.0)

      Tracer.with_span "checkout" do
        Metrics.count("orders.placed", 1)
      end

      envelopes = collect_envelopes(ctx.ref, 2)

      assert [%{"items" => [metric]}] = extract_metric_items(envelopes)
      assert [transaction] = extract_transactions(envelopes)

      assert metric["trace_id"] == transaction["contexts"]["trace"]["trace_id"]
      assert metric["span_id"] == transaction["contexts"]["trace"]["span_id"]
    end
  end

  defp serve_request(url) do
    :get
    |> Plug.Test.conn(url)
    |> Sentry.PlugContext.call(Sentry.PlugContext.init([]))
  end

  defp is_localhost_attribute(ref) do
    [[{_header, %{"items" => [metric]}}]] = collect_envelopes(ref, 1)
    metric["attributes"]["sentry.is_localhost"]
  end

  defp assert_metric_dropped(ctx, crashing_callback) do
    put_test_config(before_send_metric: crashing_callback)

    capture_log(fn ->
      Metrics.count("crash.me", 1)
      :ok = TelemetryProcessor.flush(ctx.processor)
    end)

    assert [] == collect_sentry_metric_items(ctx.ref, 1, timeout: 200)
    assert [] == Sentry.Test.pop_sentry_metrics()
  end
end
