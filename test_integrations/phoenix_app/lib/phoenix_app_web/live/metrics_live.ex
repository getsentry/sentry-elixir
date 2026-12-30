defmodule PhoenixAppWeb.MetricsLive do
  use PhoenixAppWeb, :live_view

  on_mount Sentry.LiveViewHook

  @impl true
  def mount(_params, _session, socket), do: {:ok, socket}

  @impl true
  def handle_event("record_metric", _params, socket) do
    Sentry.Metrics.count("live_view.action", 1)
    {:noreply, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <button id="record-metric" phx-click="record_metric">Record metric</button>
    """
  end
end
