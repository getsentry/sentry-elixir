defmodule Sentry.Spotlight do
  @moduledoc false

  # Sends copies of envelopes to a local server, such as `sentry local`, during development.
  # It has its own process, so that a slow server can't delay Sentry and the retries for Sentry
  # can't delay the copies.
  # See https://develop.sentry.dev/sdk/foundations/client/integrations/spotlight/.

  use GenServer

  alias Sentry.{Config, Envelope, LoggerUtils}
  alias Sentry.Telemetry.Category

  @timeout 2_000
  # How long envelopes are dropped after the server was unreachable.
  @pause 1_000
  @max_queued_envelopes 1_000

  defstruct failing?: false, paused_until: nil

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link([] = _opts) do
    GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  end

  @doc """
  Queues a copy of the envelope if Spotlight is on. Returns the envelope.
  """
  @spec send_copy(Envelope.t()) :: Envelope.t()
  def send_copy(%Envelope{} = envelope) do
    # The caller reads the configuration, so that overrides in tests apply.
    if url = Config.spotlight(), do: enqueue(Process.whereis(__MODULE__), url, envelope)

    envelope
  end

  @doc """
  Whether Spotlight needs this category to be batched even while Sentry limits its rate.

  The transport checks rate limits again before it sends the batch to Sentry.
  """
  @spec batched_category?(Category.t()) :: boolean()
  def batched_category?(category), do: category in [:log, :metric] and Config.spotlight() != nil

  @doc """
  Waits until all queued envelopes are handled.
  """
  @spec flush(timeout()) :: :ok
  def flush(timeout) do
    if Config.spotlight(), do: GenServer.call(__MODULE__, :flush, timeout), else: :ok
  end

  ## Callbacks

  @impl true
  def init(nil), do: {:ok, %__MODULE__{}}

  @impl true
  def handle_call(:flush, _from, %__MODULE__{} = state), do: {:reply, :ok, state}

  @impl true
  def handle_cast({:send, url, client, envelope}, %__MODULE__{} = state) do
    if state.paused_until && now() < state.paused_until do
      {:noreply, state}
    else
      {:noreply, handle_result(post(url, client, envelope), url, state)}
    end
  end

  ## Helpers

  defp enqueue(nil, _url, _envelope), do: :ok

  defp enqueue(pid, url, envelope) do
    case Process.info(pid, :message_queue_len) do
      {:message_queue_len, length} when length < @max_queued_envelopes ->
        GenServer.cast(pid, {:send, url, Config.client(), envelope})

      _full_or_stopped ->
        :ok
    end
  end

  defp handle_result(:ok, _url, _state), do: %__MODULE__{}

  defp handle_result({kind, reason}, url, state) do
    unless state.failing? do
      LoggerUtils.warning(
        "Can't send to Spotlight at #{url}, further failures aren't logged: #{inspect(reason)}"
      )
    end

    paused_until = if kind == :unreachable, do: now() + @pause
    %__MODULE__{failing?: true, paused_until: paused_until}
  end

  defp post(url, client, envelope) do
    with {:ok, body} <- Envelope.to_binary(envelope) do
      headers = [{"Content-Type", "application/x-sentry-envelope"}]
      # HTTP clients have their own timeouts, which can be longer.
      task = Task.async(fn -> safe_post(client, url, headers, body) end)

      case Task.yield(task, @timeout) || Task.shutdown(task, :brutal_kill) do
        {:ok, {:ok, status, _headers, _body}} when status in 200..299 -> :ok
        {:ok, {:ok, status, _headers, _body}} -> {:rejected, {:status, status}}
        {:ok, {:error, reason}} -> {:unreachable, reason}
        {:ok, other} -> {:unreachable, {:malformed_http_client_response, other}}
        nil -> {:unreachable, :timeout}
      end
    end
  end

  defp safe_post(client, url, headers, body) do
    client.post(url, headers, body)
  catch
    kind, reason -> {:error, {kind, reason}}
  end

  defp now, do: System.monotonic_time(:millisecond)
end
