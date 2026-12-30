if Code.ensure_loaded?(Phoenix.LiveView) do
  defmodule Sentry.LiveViewHook do
    @moduledoc """
    A module that provides a `Phoenix.LiveView` hook to add Sentry context and breadcrumbs.

    *Available since v10.5.0.*

    This module sets context and breadcrumbs for the live view process through
    `Sentry.Context`. It sets things like:

      * The request URL
      * The user agent and user's IP address
      * Breadcrumbs for events that happen within LiveView

    To get the most complete request context, you'll need to fetch information from
    the LiveView's WebSocket. You can do that when calling the `socket/3` macro in your
    Phoenix endpoint. For example:

        socket "/live", Phoenix.LiveView.Socket,
          websocket: [connect_info: [:peer_data, :uri, :user_agent]]

    Each key in `connect_info` enriches the Sentry context as follows:

      * `:uri` — overrides the request URL with the WebSocket connect URI
      * `:user_agent` — adds the user agent to extra context
      * `:peer_data` — adds the client's IP address to user context

    The hook still works when these keys are omitted, but the corresponding context
    fields will not be populated.

    ## Examples

        defmodule MyApp.UserLive do
          use Phoenix.LiveView

          on_mount Sentry.LiveViewHook

          # ...
        end

    You can do the same at the router level:

        live_session :default, on_mount: Sentry.LiveViewHook do
          scope "..." do
            # ...
          end
        end

    You can also set this in your `MyAppWeb` module, so that all LiveViews that
    `use MyAppWeb, :live_view` will have this hook.

    ## Scrubbing Sensitive Data

    *Available since v13.1.0.*

    LiveView events and `handle_params` calls frequently carry user-submitted
    form data, which may include passwords or other sensitive values. Before
    storing this data in breadcrumbs, this hook scrubs it using
    `Sentry.Scrubber.scrub/2`. URI query strings stored in breadcrumbs are
    scrubbed via `Sentry.Scrubber.scrub_url/2`.

    To customize the scrubbing logic, pass a `:scrubber` option when attaching
    the hook. The scrubber must be a `{module, function, args}` tuple; the
    breadcrumb `data` map is prepended to `args` before invoking the function,
    which must return a map.

        on_mount {Sentry.LiveViewHook, scrubber: {MyApp.Scrubber, :scrub, []}}

    The default scrubber is equivalent to:

        {Sentry.LiveViewHook, :default_scrubber, []}

    The scrubber is resolved once at `on_mount` time and applies to every
    breadcrumb recorded for the lifetime of the LiveView process.

    ## Crashing Callbacks

    *Available since 14.0.0.*

    If the `:scrubber` raises, throws, exits, or returns anything other than a
    map, the LiveView keeps running and the breadcrumb is recorded with redacted
    data - an empty map - rather than with data that was never scrubbed. See the
    [*Crashing Callbacks*](`m:Sentry#module-crashing-callbacks`) section of the
    `Sentry` documentation for how the failure is logged.

    """

    @moduledoc since: "10.5.0"

    import Phoenix.LiveView, only: [attach_hook: 4, get_connect_info: 2]

    alias Sentry.Callback
    alias Sentry.Context
    alias Sentry.LoggerUtils

    @scrubber_pdict_key {__MODULE__, :scrubber}

    # See also:
    # https://develop.sentry.dev/sdk/event-payloads/request/

    @doc false
    @spec on_mount(:default | keyword(), map() | :not_mounted_at_router, map(), struct()) ::
            {:cont, struct()}
    def on_mount(:default, params, session, socket),
      do: on_mount([], params, session, socket)

    def on_mount(opts, %{} = params, _session, socket) when is_list(opts) do
      store_scrubber(opts)
      on_mount(params, socket)
    end

    def on_mount(opts, :not_mounted_at_router, _session, socket) when is_list(opts) do
      store_scrubber(opts)

      if Phoenix.LiveView.connected?(socket) do
        socket |> safe_get_connect_info(:uri) |> uri_host() |> Context.put_request_host()
      end

      {:cont, socket}
    end

    @doc """
    The default scrubber applied to LiveView breadcrumb data.

    Delegates to `Sentry.Scrubber.scrub/2` with the configured sensitive
    parameter keys.
    """
    @doc since: "13.1.0"
    @spec default_scrubber(map()) :: map()
    def default_scrubber(data) when is_map(data) do
      Sentry.Scrubber.scrub(data)
    end

    ## Helpers

    defp store_scrubber(opts) do
      case Keyword.get(opts, :scrubber, {__MODULE__, :default_scrubber, []}) do
        {mod, fun, args} = scrubber when is_atom(mod) and is_atom(fun) and is_list(args) ->
          Process.put(@scrubber_pdict_key, scrubber)

        other ->
          raise ArgumentError,
                "expected :scrubber to be a {module, function, args} tuple, got: #{inspect(other)}"
      end
    end

    defp scrub(data) when is_map(data) do
      scrubber = Process.get(@scrubber_pdict_key, {__MODULE__, :default_scrubber, []})

      # We must NEVER raise an error in a hook, as it will crash the LiveView process
      # and we don't want Sentry to be responsible for that.
      with {:ok, scrubbed} <-
             Callback.run(:scrubber, Callback.to_fun(:scrubber, scrubber, [data])),
           {:ok, scrubbed} <- Callback.validate(:scrubber, scrubbed, &is_map/1, "a map") do
        scrubbed
      else
        _ -> %{}
      end
    end

    defp scrub_uri(uri) when is_binary(uri), do: Sentry.Scrubber.scrub_url(uri)

    defp on_mount(params, %Phoenix.LiveView.Socket{} = socket) do
      Context.set_extra_context(%{socket_id: socket.id})

      case socket.host_uri do
        %URI{} = uri ->
          Context.set_request_context(%{url: URI.to_string(uri)})

        _ ->
          :ok
      end

      Context.add_breadcrumb(%{
        category: "web.live_view.mount",
        message: "Mounted live view",
        data: scrub(params)
      })

      connect_uri = get_connect_info_if_root(socket, :uri)

      if connect_uri do
        Context.set_request_context(%{url: connect_uri |> URI.to_string() |> scrub_uri()})
      end

      if Phoenix.LiveView.connected?(socket) do
        Context.put_request_host(uri_host(socket.host_uri) || uri_host(connect_uri))
      end

      if user_agent = get_connect_info_if_root(socket, :user_agent) do
        Context.set_extra_context(%{user_agent: user_agent})
      end

      # :peer_data returns t:Plug.Conn.Adapter.peer_data/0.
      # https://hexdocs.pm/plug/Plug.Conn.Adapter.html#t:peer_data/0
      if ip_address = socket |> get_connect_info_if_root(:peer_data) |> get_safe_ip_address() do
        Context.set_user_context(%{ip_address: ip_address})
      end

      socket
      |> maybe_attach_hook_handle_params()
      |> attach_hook(__MODULE__, :handle_event, &handle_event_hook/3)
      |> attach_hook(__MODULE__, :handle_info, &handle_info_hook/2)
    catch
      # We must NEVER raise an error in a hook, as it will crash the LiveView process
      # and we don't want Sentry to be responsible for that.
      kind, reason ->
        LoggerUtils.error(
          "Sentry.LiveView.on_mount hook errored out: #{Exception.format(kind, reason)}"
        )

        {:cont, socket}
    else
      socket -> {:cont, socket}
    end

    defp uri_host(%URI{host: host}), do: host
    defp uri_host(_uri), do: nil

    defp handle_event_hook(event, params, socket) do
      Context.add_breadcrumb(%{
        category: "web.live_view.event",
        message: inspect(event),
        data: scrub(%{event: event, params: params})
      })

      {:cont, socket}
    end

    defp handle_info_hook(message, socket) do
      Context.add_breadcrumb(%{
        category: "web.live_view.info",
        message: inspect(message, pretty: true)
      })

      {:cont, socket}
    end

    defp handle_params_hook(params, uri, socket) do
      scrubbed_uri = scrub_uri(uri)
      Context.set_extra_context(%{socket_id: socket.id})
      Context.set_request_context(%{url: scrubbed_uri})

      Context.add_breadcrumb(%{
        category: "web.live_view.params",
        message: "#{scrubbed_uri}",
        data: scrub(%{params: params, uri: scrubbed_uri})
      })

      {:cont, socket}
    end

    defp get_connect_info_if_root(socket, key) do
      case socket.parent_pid do
        nil -> safe_get_connect_info(socket, key)
        pid when is_pid(pid) -> nil
      end
    end

    defp safe_get_connect_info(socket, key) do
      # Bandit raises when the transport is already closed (e.g. client disconnect
      # during mount). Because Bandit is an optional dependency, we rescue broadly
      # rather than matching on Bandit.TransportError directly.
      get_connect_info(socket, key)
    rescue
      _ -> nil
    end

    defp maybe_attach_hook_handle_params(socket) do
      case socket.parent_pid do
        nil -> attach_hook(socket, __MODULE__, :handle_params, &handle_params_hook/3)
        pid when is_pid(pid) -> socket
      end
    end

    defp get_safe_ip_address(%{ip_address: ip} = _peer_data) do
      case :inet.ntoa(ip) do
        ip_address when is_list(ip_address) -> List.to_string(ip_address)
        {:error, _reason} -> nil
      end
    catch
      _kind, _reason -> nil
    end

    defp get_safe_ip_address(_peer_data) do
      nil
    end
  end
end
