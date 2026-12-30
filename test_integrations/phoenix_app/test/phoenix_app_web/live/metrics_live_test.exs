defmodule Sentry.Integrations.Phoenix.MetricsLiveTest do
  use PhoenixAppWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  test "classifies localhost for a controller-rendered LiveView", %{conn: conn} do
    %{ref: ref, telemetry_processor: processor} =
      Sentry.Test.setup_sentry(collect_envelopes: true)

    {:ok, view, _html} = live(%{conn | host: "localhost"}, ~p"/metrics/embedded")
    :ok = Sentry.Test.allow_sentry_reports(self(), view.pid)

    view |> element("#record-metric") |> render_click()
    :ok = Sentry.TelemetryProcessor.flush(processor)

    [%{"items" => items}] = Sentry.Test.collect_sentry_metric_items(ref, 1)
    metric = Enum.find(items, &(&1["name"] == "live_view.action"))

    assert metric["attributes"]["sentry.is_localhost"] == %{"type" => "boolean", "value" => true}
  end
end
