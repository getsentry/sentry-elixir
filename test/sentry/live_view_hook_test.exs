defmodule SentryTest.Live do
  use Phoenix.LiveView

  on_mount Sentry.LiveViewHook

  def render(assigns) do
    ~H"""
    <h1>Testing Sentry hooks</h1>
    <.live_component module={SentryTest.LiveComponent} id="lc" />
    """
  end

  def mount(_params, _session, socket) do
    {:ok, socket}
  end

  def handle_event("record_metric", _params, socket) do
    Sentry.Metrics.count("live_view.action", 1)
    {:noreply, socket}
  end

  def handle_event(_event, _params, socket) do
    {:noreply, socket}
  end

  def handle_info(:test_message, socket) do
    {:noreply, socket}
  end
end

defmodule SentryTest.CustomScrubber do
  def scrub(data), do: Sentry.Scrubber.scrub(data, keys: ["api_key"])
end

defmodule SentryTest.CustomScrubberLive do
  use Phoenix.LiveView

  on_mount {Sentry.LiveViewHook, scrubber: {SentryTest.CustomScrubber, :scrub, []}}

  def render(assigns), do: ~H"<h1>custom</h1>"

  def mount(_params, _session, socket), do: {:ok, socket}

  def handle_event(_event, _params, socket), do: {:noreply, socket}
end

defmodule SentryTest.NonMapScrubber do
  def scrub(_data), do: :not_a_map
end

defmodule SentryTest.NonMapScrubberLive do
  use Phoenix.LiveView

  on_mount {Sentry.LiveViewHook, scrubber: {SentryTest.NonMapScrubber, :scrub, []}}

  def render(assigns), do: ~H"<h1>nonmap</h1>"

  def mount(_params, _session, socket), do: {:ok, socket}

  def handle_event(_event, _params, socket), do: {:noreply, socket}
end

defmodule SentryTest.RaisingScrubber do
  def scrub(_data), do: raise("scrubber crashed!")
end

defmodule SentryTest.RaisingScrubberLive do
  use Phoenix.LiveView

  on_mount {Sentry.LiveViewHook, scrubber: {SentryTest.RaisingScrubber, :scrub, []}}

  def render(assigns), do: ~H"<h1>raising</h1>"

  def mount(_params, _session, socket), do: {:ok, socket}

  def handle_event(_event, _params, socket), do: {:noreply, socket}
end

defmodule SentryTest.LiveComponent do
  use Phoenix.LiveComponent

  def render(assigns) do
    ~H"<p>I'm a LiveComponent</p>"
  end
end

defmodule SentryTest.DeadLive do
  use Phoenix.LiveView
  on_mount Sentry.LiveViewHook

  @impl true
  def render(assigns) do
    ~H"""
    <div>I'm being live_rendered!</div>
    """
  end
end

defmodule SentryTest.PageController do
  use Phoenix.Controller, formats: []
  use Phoenix.Component

  def page(conn, _params) do
    assigns = %{conn: conn}

    rendered = ~H"""
    I'm a controller! <br><%= live_render(@conn, SentryTest.DeadLive, id: "live-render-id") %>
    """

    content = Phoenix.HTML.Safe.to_iodata(rendered)
    text(conn, content)
  end
end

defmodule SentryTest.Router do
  use Phoenix.Router
  import Phoenix.LiveView.Router

  scope "/" do
    get "/dead_test", SentryTest.PageController, :page
    live "/hook_test", SentryTest.Live
    live "/custom_scrubber", SentryTest.CustomScrubberLive
    live "/non_map_scrubber", SentryTest.NonMapScrubberLive
    live "/raising_scrubber", SentryTest.RaisingScrubberLive
  end
end

defmodule SentryTest.Endpoint do
  use Phoenix.Endpoint, otp_app: :sentry

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [:peer_data, :uri, :user_agent]]

  plug SentryTest.Router
end

defmodule SentryTest.EndpointNoUri do
  use Phoenix.Endpoint, otp_app: :sentry

  socket "/live", Phoenix.LiveView.Socket, websocket: [connect_info: [:peer_data, :user_agent]]

  plug SentryTest.Router
end

defmodule Sentry.LiveViewHookTest do
  use Sentry.Case, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint SentryTest.Endpoint

  setup_all do
    Application.put_env(:sentry, SentryTest.Endpoint,
      secret_key_base: "TMnue44VMTf1VmyD6SYKR30cqKpHluHOFZGXcVkC33hKVVKTVZ1HBQLLLLLLLLLL",
      live_view: [signing_salt: "F8ftIAbYdeTzhwgl"]
    )

    pid = start_supervised!(SentryTest.Endpoint)
    Process.link(pid)
    :ok
  end

  setup do
    %{conn: build_conn()}
  end

  test "attaches the right context", %{conn: conn} do
    conn = Plug.Conn.put_req_header(conn, "user-agent", "sentry-testing 1.0")

    {:ok, view, html} = live(conn, "/hook_test")
    assert html =~ "<h1>Testing Sentry hooks</h1>"

    context1 = get_sentry_context(view)

    assert "phx-" <> _ = context1.extra.socket_id
    assert context1.request.url == "http://www.example.com/hook_test"
    assert context1.extra.user_agent == "sentry-testing 1.0"

    assert [
             %{category: "web.live_view.params"} = params_breadcrumb,
             %{category: "web.live_view.mount"} = mount_breadcrumb
           ] = context1.breadcrumbs

    assert mount_breadcrumb.message == "Mounted live view"
    assert mount_breadcrumb.data == %{}

    assert params_breadcrumb.message == "http://www.example.com/hook_test"
    assert params_breadcrumb.data == %{params: %{}, uri: "http://www.example.com/hook_test"}

    # Send an event and test the new breadcrumb.

    assert render_hook(view, :refresh, %{force: true}) =~ "Testing Sentry hooks"

    context2 = get_sentry_context(view)
    assert Map.take(context1, [:extra, :request]) == Map.take(context2, [:extra, :request])
    assert [event_breadcrumb, ^params_breadcrumb, ^mount_breadcrumb] = context2.breadcrumbs
    assert event_breadcrumb.category == "web.live_view.event"
    assert event_breadcrumb.message == ~s("refresh")
    assert event_breadcrumb.data == %{params: %{"force" => true}, event: "refresh"}

    # Send a message and test the new breadcrumb.
    send(view.pid, :test_message)
    assert render(view) =~ "Testing Sentry hooks"

    context3 = get_sentry_context(view)
    assert Map.take(context1, [:extra, :request]) == Map.take(context3, [:extra, :request])

    assert [info_breadcrumb, ^event_breadcrumb, ^params_breadcrumb, ^mount_breadcrumb] =
             context3.breadcrumbs

    assert info_breadcrumb.category == "web.live_view.info"
    assert info_breadcrumb.message == ~s(:test_message)
  end

  test "works with live components", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/hook_test")
    assert html =~ "<h1>Testing Sentry hooks</h1>"
    assert html =~ "I&#39;m a LiveComponent"
  end

  test "classifies the host in metrics recorded by connected LiveView handlers" do
    %{ref: ref, telemetry_processor: processor} =
      Sentry.Test.setup_sentry(collect_envelopes: true)

    for {host, localhost?} <- [{"localhost", true}, {"shop.example.com", false}] do
      {:ok, view, _html} = live(%{build_conn() | host: host}, "/hook_test")
      :ok = Sentry.Test.allow_sentry_reports(self(), view.pid)

      render_hook(view, "record_metric")
      :ok = Sentry.TelemetryProcessor.flush(processor)

      assert [%{"items" => [%{"attributes" => attributes}]}] =
               Sentry.Test.collect_sentry_metric_items(ref, 1)

      assert attributes["sentry.is_localhost"] == %{"type" => "boolean", "value" => localhost?}
    end
  end

  test "classifies the host in metrics recorded by nested LiveViews" do
    %{ref: ref, telemetry_processor: processor} =
      Sentry.Test.setup_sentry(collect_envelopes: true)

    socket = %Phoenix.LiveView.Socket{
      parent_pid: self(),
      transport_pid: self(),
      private: %{connect_info: %{uri: URI.parse("http://localhost:4000/live")}}
    }

    {:cont, _socket} =
      Sentry.LiveViewHook.on_mount(:default, :not_mounted_at_router, %{}, socket)

    Sentry.Metrics.count("live_view.action", 1)
    :ok = Sentry.TelemetryProcessor.flush(processor)

    assert [%{"items" => [%{"attributes" => attributes}]}] =
             Sentry.Test.collect_sentry_metric_items(ref, 1)

    assert attributes["sentry.is_localhost"] == %{"type" => "boolean", "value" => true}
  end

  test "does not log an error when a liveview is a child of a non-live phoenix controller/view",
       %{conn: conn} do
    conn = get(conn, "/dead_test")

    assert response = text_response(conn, 200)
    assert response =~ "I'm being live_rendered!"
    assert Logger.metadata() == []
  end

  test "scrubs sensitive data from breadcrumbs by default", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/hook_test")

    render_hook(view, :login, %{
      "email" => "user@example.com",
      "password" => "supersecret",
      "card" => "4111111111111111"
    })

    [event_breadcrumb | _] = get_sentry_context(view).breadcrumbs

    assert event_breadcrumb.data == %{
             event: "login",
             params: %{
               "email" => "user@example.com",
               "password" => "[Filtered]",
               "card" => "[Filtered]"
             }
           }
  end

  test "scrubs sensitive params from mount breadcrumb", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/hook_test?password=supersecret&visible=ok")

    breadcrumbs = get_sentry_context(view).breadcrumbs
    mount_breadcrumb = Enum.find(breadcrumbs, &(&1.category == "web.live_view.mount"))

    assert mount_breadcrumb.data == %{"password" => "[Filtered]", "visible" => "ok"}
  end

  test "scrubs sensitive query params from URI in handle_params breadcrumb", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/hook_test?password=supersecret&visible=ok")

    context = get_sentry_context(view)
    params_breadcrumb = Enum.find(context.breadcrumbs, &(&1.category == "web.live_view.params"))

    refute params_breadcrumb.data.uri =~ "supersecret"
    assert params_breadcrumb.data.uri =~ "password=#{Sentry.Scrubber.scrubbed_value()}"
    assert params_breadcrumb.data.uri =~ "visible=ok"

    refute context.request.url =~ "supersecret"
    assert context.request.url =~ "password=#{Sentry.Scrubber.scrubbed_value()}"
  end

  test "raises ArgumentError when :scrubber is not an MFA tuple" do
    assert_raise ArgumentError,
                 ~r/expected :scrubber to be a \{module, function, args\} tuple/,
                 fn ->
                   # The socket is laundered to term() so the type checker does not
                   # reject the throwaway %{} placeholder; the point of the test is
                   # the invalid :scrubber option, which is validated at runtime.
                   Sentry.LiveViewHook.on_mount(
                     [scrubber: :not_a_tuple],
                     %{},
                     %{},
                     Sentry.TestHelpers.invalid_value(%{})
                   )
                 end
  end

  test "logs error and uses empty data when scrubber raises", %{conn: conn} do
    {view, log} =
      ExUnit.CaptureLog.with_log([metadata: [:domain]], fn ->
        {:ok, view, _html} = live(conn, "/raising_scrubber")
        render_hook(view, :submit, %{"foo" => "bar"})
        view
      end)

    assert log =~ ":scrubber callback failed"
    assert log =~ "scrubber crashed!"
    assert log =~ ~r/domain=(\w+\.)*sentry/

    [event_breadcrumb | _] = get_sentry_context(view).breadcrumbs
    assert event_breadcrumb.category == "web.live_view.event"
    assert event_breadcrumb.data == %{}
  end

  test "logs a warning and uses empty data when scrubber returns a non-map", %{conn: conn} do
    {view, log} =
      ExUnit.CaptureLog.with_log([metadata: [:domain]], fn ->
        {:ok, view, _html} = live(conn, "/non_map_scrubber")
        render_hook(view, :submit, %{"foo" => "bar"})
        view
      end)

    assert log =~ ":scrubber callback returned an invalid value: expected a map"
    assert log =~ ~r/domain=(\w+\.)*sentry \[warning\]/

    [event_breadcrumb | _] = get_sentry_context(view).breadcrumbs
    assert event_breadcrumb.category == "web.live_view.event"
    assert event_breadcrumb.data == %{}
  end

  test "uses a user-supplied scrubber when configured", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/custom_scrubber")

    render_hook(view, :submit, %{
      "api_key" => "topsecret",
      "other" => "not-redacted"
    })

    [event_breadcrumb | _] = get_sentry_context(view).breadcrumbs

    assert event_breadcrumb.data == %{
             event: "submit",
             params: %{
               "api_key" => "[Filtered]",
               "other" => "not-redacted"
             }
           }
  end

  defp get_sentry_context(view) do
    {:dictionary, pdict} = Process.info(view.pid, :dictionary)

    assert {:ok, sentry_context} =
             pdict
             |> Keyword.fetch!(:"$logger_metadata$")
             |> Map.fetch(Sentry.Context.__logger_metadata_key__())

    sentry_context
  end
end

defmodule Sentry.LiveViewHookNoUriTest do
  use Sentry.Case, async: false

  import ExUnit.CaptureLog
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint SentryTest.EndpointNoUri

  setup_all do
    Application.put_env(:sentry, SentryTest.EndpointNoUri,
      secret_key_base: "TMnue44VMTf1VmyD6SYKR30cqKpHluHOFZGXcVkC33hKVVKTVZ1HBQLLLLLLLLLL",
      live_view: [signing_salt: "F8ftIAbYdeTzhwgl"]
    )

    pid = start_supervised!(SentryTest.EndpointNoUri)
    Process.link(pid)
    :ok
  end

  setup do
    %{conn: build_conn()}
  end

  test "stores string URL when :uri is not in connect_info", %{conn: conn} do
    conn = Plug.Conn.put_req_header(conn, "user-agent", "sentry-testing 1.0")

    {:ok, view, html} = live(conn, "/hook_test")
    assert html =~ "<h1>Testing Sentry hooks</h1>"

    context = get_sentry_context(view)

    assert is_binary(context.request.url)
    assert context.request.url == "http://www.example.com/hook_test"
    assert context.extra.user_agent == "sentry-testing 1.0"
  end

  test "does not log a Sentry error when connect_info is unavailable", %{conn: conn} do
    conn = Plug.Conn.put_req_header(conn, "user-agent", "sentry-testing 1.0")

    logs =
      capture_log(fn ->
        {:ok, _view, _html} = live(conn, "/hook_test")
      end)

    refute logs =~ "Sentry.LiveView.on_mount hook errored out"
  end

  defp get_sentry_context(view) do
    {:dictionary, pdict} = Process.info(view.pid, :dictionary)

    assert {:ok, sentry_context} =
             pdict
             |> Keyword.fetch!(:"$logger_metadata$")
             |> Map.fetch(Sentry.Context.__logger_metadata_key__())

    sentry_context
  end
end
