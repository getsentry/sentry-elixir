defmodule Sentry.SpotlightTest do
  # Spotlight has one global process, which drops envelopes for a while after a failure.
  use Sentry.Case, async: false

  import ExUnit.CaptureLog
  import Sentry.TestHelpers

  setup do
    :ok = Supervisor.terminate_child(Sentry.Supervisor, Sentry.Spotlight)
    {:ok, _pid} = Supervisor.restart_child(Sentry.Supervisor, Sentry.Spotlight)

    test_pid = self()
    spotlight = Bypass.open()

    Bypass.stub(spotlight, "POST", "/stream/session/app", fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:spotlight, Plug.Conn.get_req_header(conn, "content-type"), body})
      Plug.Conn.resp(conn, 200, "")
    end)

    %{bypass: bypass} = setup_bypass(spotlight: spotlight_url(spotlight))
    %{sentry: setup_bypass_envelope_collector(bypass), bypass: bypass, spotlight: spotlight}
  end

  test "gets the same envelopes as Sentry", %{sentry: sentry} do
    Sentry.capture_message("hello")
    Sentry.send_transaction(create_transaction())
    Sentry.capture_check_in(status: :ok, monitor_slug: "slug")

    for body <- [_event, _transaction, _check_in] = collect_bodies(sentry, 3) do
      assert_receive {:spotlight, ["application/x-sentry-envelope"], ^body}
    end
  end

  test "gets the same batches of logs and metrics as Sentry", context do
    Sentry.TelemetryProcessor.add(context.telemetry_processor, log_event("one"))
    Sentry.TelemetryProcessor.add(context.telemetry_processor, log_event("two"))
    Sentry.Metrics.count("metric", 1)
    Sentry.TelemetryProcessor.flush(context.telemetry_processor)

    for body <- [_logs, _metrics] = collect_bodies(context.sentry, 2) do
      assert_receive {:spotlight, _content_type, ^body}
    end
  end

  test "gets logs and metrics while Sentry limits their rate", context do
    put_test_config(
      before_send_log: fn log -> if log.body != "drop", do: log end,
      before_send_metric: fn metric -> if metric.name != "drop", do: metric end
    )

    for category <- ["log_item", "trace_metric"], scope <- [:local, :scheduler] do
      set_rate_limit(category, scope: scope)
    end

    for name <- ["keep", "drop"] do
      Sentry.TelemetryProcessor.add(context.telemetry_processor, log_event(name))
      Sentry.Metrics.count(name, 1)
    end

    Sentry.TelemetryProcessor.flush(context.telemetry_processor)

    for _category <- [:log, :metric] do
      assert_receive {:spotlight, _content_type, body}
      assert body =~ "keep"
      refute body =~ "drop"
    end

    refute_received {:bypass_envelope, _ref, _body}

    # Sentry's rate limit is why it didn't get them, also for those that the callbacks drop.
    discarded = :sys.get_state(context.client_report_sender)
    assert discarded[{:ratelimit_backoff, "log_item"}] == 2
    assert discarded[{:ratelimit_backoff, "trace_metric"}] == 2
  end

  test "gets everything without a DSN" do
    put_test_config(dsn: nil)

    assert Sentry.capture_message("hello") == :ignored
    assert Sentry.send_transaction(create_transaction()) == :ignored

    assert_receive {:spotlight, _content_type, event}
    assert event =~ "hello"
    assert_receive {:spotlight, _content_type, transaction}
    assert transaction =~ ~s("type":"transaction")
  end

  test "gets errors that sampling drops, after before_send" do
    before_send = fn event -> if event.message.formatted == "drop", do: nil, else: event end
    put_test_config(sample_rate: 0.0, before_send: before_send)

    assert Sentry.capture_message("drop") == :excluded
    assert Sentry.capture_message("keep") == :unsampled

    assert_receive {:spotlight, _content_type, body}
    assert body =~ "keep"
    :ok = Sentry.flush()
    refute_received {:spotlight, _content_type, _body}
    refute_received {:bypass_envelope, _ref, _body}
  end

  test "logs only the first failure and doesn't affect Sentry", context do
    %{spotlight: spotlight, sentry: sentry} = context
    Bypass.down(spotlight)

    log =
      capture_log(fn ->
        for number <- 1..3, do: assert({:ok, _id} = Sentry.capture_message("event #{number}"))
        :ok = Sentry.flush()
      end)

    assert length(String.split(log, "Can't send to Spotlight")) == 2
    assert length(collect_bodies(sentry, 3)) == 3
  end

  test "gets data again after the server comes back", %{spotlight: spotlight} do
    Bypass.down(spotlight)
    capture_log(fn -> Sentry.capture_message("lost") && Sentry.flush() end)
    Bypass.up(spotlight)
    Process.sleep(1_100)

    Sentry.capture_message("found")

    assert_receive {:spotlight, _content_type, body}
    assert body =~ "found"
  end

  defp spotlight_url(bypass), do: "http://localhost:#{bypass.port}/stream/session/app"

  defp log_event(body) do
    %Sentry.LogEvent{level: :info, body: body, timestamp: System.system_time(:nanosecond) / 1.0e9}
  end

  defp collect_bodies(ref, count) do
    for _index <- 1..count do
      assert_receive {:bypass_envelope, ^ref, body}, 1_000
      body
    end
  end
end
