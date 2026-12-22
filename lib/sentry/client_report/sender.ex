defmodule Sentry.ClientReport.Sender do
  @moduledoc false

  # This module is responsible for storing client reports and periodically "flushing"
  # them to Sentry.

  use GenServer

  alias Sentry.{
    Client,
    ClientError,
    ClientReport,
    Config,
    Envelope,
    LogBatch,
    LogEvent,
    Metric,
    MetricBatch,
    Transaction
  }

  alias Sentry.Telemetry.Category

  @send_interval 30_000

  @client_report_reasons ClientReport.reasons()

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Synchronously sends any pending client reports.

  Counts are cleared when Sentry accepts the report, and when the attempt's
  outcome is unknown (a timeout, or a connection that died after the request
  was written). They stay queued only for a failure that is known to be safe
  to retry.
  """
  @spec flush(GenServer.server()) :: :ok
  def flush(server \\ Config.client_report_sender()) do
    GenServer.call(server, :flush)
  end

  def record_discarded_events(reason, info, genserver \\ Config.client_report_sender())

  @spec record_discarded_events(atom(), String.t(), GenServer.server()) :: :ok
  def record_discarded_events(reason, data_category, genserver)
      when is_binary(data_category) do
    GenServer.cast(genserver, {:record_discarded_events, reason, data_category, 1})
  end

  @spec record_discarded_events(atom(), [item], GenServer.server()) :: :ok
        when item:
               Sentry.Attachment.t()
               | Sentry.CheckIn.t()
               | ClientReport.t()
               | Sentry.Event.t()
               | LogBatch.t()
               | LogEvent.t()
               | Metric.t()
               | MetricBatch.t()
               | Sentry.Transaction.t()
  def record_discarded_events(reason, event_items, genserver)
      when is_list(event_items) do
    # We silently ignore events whose reasons aren't valid because we have to add it to the allowlist in Snuba
    # https://develop.sentry.dev/sdk/client-reports/
    if Enum.member?(@client_report_reasons, reason) do
      # The items are cast as-is: expanding them into outcomes can mean a full
      # JSON encode (for the byte categories), and callers are hot paths such as
      # every `Logger` call under an active rate limit. That work belongs to this
      # GenServer, not to the producer.
      GenServer.cast(genserver, {:record_discarded_items, reason, event_items})
    end

    :ok
  end

  # A dropped transaction also drops the spans it contains. Per Sentry's client
  # report spec, we must record an additional `span` outcome whose quantity is
  # the number of spans in the transaction plus one, because Relay extracts an
  # extra span from the transaction itself.
  # https://develop.sentry.dev/sdk/telemetry/client-reports/#span-outcomes
  defp data_categories(%Transaction{spans: spans} = transaction) do
    span_count = length(List.wrap(spans)) + 1
    [{Envelope.get_data_category(transaction), 1}, {"span", span_count}]
  end

  defp data_categories(%LogEvent{} = log_event) do
    [
      {Category.data_category(:log), 1},
      {Category.byte_data_category(:log), Envelope.item_byte_size(log_event)}
    ]
  end

  defp data_categories(%Metric{} = metric) do
    [
      {Category.data_category(:metric), 1},
      {Category.byte_data_category(:metric), Envelope.item_byte_size(metric)}
    ]
  end

  defp data_categories(%LogBatch{log_events: log_events}) do
    bytes = Enum.reduce(log_events, 0, &(Envelope.item_byte_size(&1) + &2))

    [
      {Category.data_category(:log), length(log_events)},
      {Category.byte_data_category(:log), bytes}
    ]
  end

  defp data_categories(%MetricBatch{metrics: metrics}) do
    bytes = Enum.reduce(metrics, 0, &(Envelope.item_byte_size(&1) + &2))

    [
      {Category.data_category(:metric), length(metrics)},
      {Category.byte_data_category(:metric), bytes}
    ]
  end

  defp data_categories(item) do
    [{Envelope.get_data_category(item), 1}]
  end

  ## Callbacks

  @impl true
  def init(opts) do
    schedule_report()

    if rate_limiter_table_name = Keyword.get(opts, :rate_limiter_table_name) do
      Process.put(:rate_limiter_table_name, rate_limiter_table_name)
    end

    {:ok, _state = %{}}
  end

  @impl true
  def handle_cast({:record_discarded_events, reason, category, quantity}, discarded_events) do
    {:noreply, record(discarded_events, reason, category, quantity)}
  end

  def handle_cast({:record_discarded_items, reason, items}, discarded_events) do
    discarded_events =
      Enum.reduce(items, discarded_events, fn item, acc ->
        Enum.reduce(data_categories(item), acc, fn
          # Client reports type `quantity` as a positive integer, so an outcome we
          # can't quantify (an empty batch, or an item that failed to encode) is
          # left out rather than reported as a zero.
          {_category, 0}, acc -> acc
          {category, quantity}, acc -> record(acc, reason, category, quantity)
        end)
      end)

    {:noreply, discarded_events}
  end

  defp record(discarded_events, reason, category, quantity) do
    Map.update(discarded_events, {reason, category}, quantity, &(&1 + quantity))
  end

  @impl true
  def handle_call(:flush, _from, state) do
    {:reply, :ok, send_pending_reports(state)}
  end

  @impl true
  def handle_info(:send_report, state) do
    state = send_pending_reports(state)
    schedule_report()
    {:noreply, state}
  end

  defp send_pending_reports(state) do
    if map_size(state) != 0 and Config.dsn() != nil and Config.send_client_reports?() do
      client_report =
        %ClientReport{
          timestamp:
            DateTime.utc_now()
            |> DateTime.truncate(:second)
            |> DateTime.to_iso8601()
            |> String.trim_trailing("Z"),
          discarded_events:
            Enum.map(state, fn {{reason, category}, quantity} ->
              %{
                reason: reason,
                category: category,
                quantity: quantity
              }
            end)
        }

      case Client.send_client_report(client_report) do
        {:ok, _id} ->
          %{}

        {:error, %ClientError{} = error} ->
          if retriable_report_failure?(error) do
            state
          else
            # These counts are abandoned. Record the client report itself as
            # discarded. Transport does not, so a retried report is not also
            # counted as an internal send_error.
            %{{:send_error, "internal"} => 1}
          end
      end
    else
      %{}
    end
  end

  # Retry only when a later attempt can succeed and this one cannot have been
  # stored. Most errors cannot be considered retriable: the peer may already
  # have accepted the body. A connection error counts only when the socket never
  # opened.
  defp retriable_report_failure?(client_error)

  defp retriable_report_failure?(%ClientError{reason: :rate_limited}), do: true

  # 503 Service Unavailable.
  defp retriable_report_failure?(%ClientError{
         reason: :server_error,
         http_response: {503, _headers, _body}
       }),
       do: true

  defp retriable_report_failure?(%ClientError{reason: {:request_failure, %{reason: reason}}}),
    do: never_connected?(reason)

  defp retriable_report_failure?(%ClientError{reason: {:request_failure, reason}}),
    do: never_connected?(reason)

  defp retriable_report_failure?(%ClientError{}), do: false

  defp never_connected?(reason) do
    reason in [
      :econnrefused,
      :nxdomain,
      :ehostunreach,
      :enetunreach,
      :ehostdown,
      :connect_timeout,
      :checkout_timeout,
      :could_not_connect
    ]
  end

  defp schedule_report do
    Process.send_after(self(), :send_report, @send_interval)
  end
end
