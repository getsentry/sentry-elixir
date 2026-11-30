if Sentry.OpenTelemetry.VersionChecker.tracing_compatible?() do
  defmodule Sentry.OpenTelemetry.SpanStorage do
    @moduledoc false
    use GenServer

    defstruct [:cleanup_interval, :table_name]

    alias Sentry.OpenTelemetry.SpanRecord

    @cleanup_interval :timer.minutes(5)

    @span_ttl 30 * 60

    # Sent markers let spans that outlive their parent detect that the
    # parent's transaction is already closed. One is written per span of every
    # sent transaction, so they are far more numerous than the in-progress
    # records kept under @span_ttl and are retained for a much shorter window.
    # A span finishing after its parent's marker expired can no longer be
    # attached to anything and is discarded with a debug log. The dynamic
    # sampling context a sent transaction went out with is kept beside the
    # markers, once per trace, for the same window.
    @sent_span_ttl 5 * 60

    @spec start_link(keyword()) :: GenServer.on_start()
    def start_link(opts) when is_list(opts) do
      name = Keyword.get(opts, :name, __MODULE__)
      GenServer.start_link(__MODULE__, opts, name: name)
    end

    @impl true
    def init(opts) do
      table_name = Keyword.get(opts, :table_name, default_table_name())
      cleanup_interval = Keyword.get(opts, :cleanup_interval, @cleanup_interval)

      _ = :ets.new(table_name, [:named_table, :public, :ordered_set])

      schedule_cleanup(cleanup_interval)

      {:ok, %__MODULE__{cleanup_interval: cleanup_interval, table_name: table_name}}
    end

    @impl true
    def handle_info(:cleanup_stale_spans, state) do
      cleanup_stale_spans(state.table_name)
      schedule_cleanup(state.cleanup_interval)

      {:noreply, state}
    end

    @spec span_exists?(String.t(), keyword()) :: boolean()
    def span_exists?(span_id, opts \\ []) do
      table_name = Keyword.get(opts, :table_name, default_table_name())

      case :ets.lookup(table_name, {:root_span, span_id}) do
        [{{:root_span, ^span_id}, _span, _stored_at}] ->
          true

        [] ->
          case :ets.match_object(table_name, {{:child_span, :_, span_id}, :_, :_}) do
            [] -> false
            _ -> true
          end
      end
    end

    @doc """
    Marks the spans of a sent transaction and keeps the dynamic sampling
    context it went out with, one row per trace: a span that ends after its
    transaction was sent is reported as a follow-up transaction of the same
    trace, which has to carry the same context (the context is frozen once
    sent). Every send of the trace rewrites the row, so a late span gets the
    context of the trace's latest transaction, the one it most likely
    belongs to. Row and markers are written together, with one timestamp,
    so a span that sees its parent's marker finds the row and the row never
    expires before the markers.
    """
    @spec mark_transaction_sent([String.t()], String.t(), map(), keyword()) :: :ok
    def mark_transaction_sent(span_ids, trace_id, dynamic_sampling_context, opts \\ []) do
      table_name = Keyword.get(opts, :table_name, default_table_name())
      stored_at = System.system_time(:second)

      :ets.insert(table_name, [
        {{:sent_trace, trace_id}, stored_at, dynamic_sampling_context}
        | Enum.map(span_ids, &{{:sent_span, &1}, stored_at, :sent})
      ])

      :ok
    end

    @spec mark_spans_excluded([String.t()], keyword()) :: :ok
    def mark_spans_excluded(span_ids, opts \\ []) do
      mark_spans(span_ids, :excluded, opts)
    end

    defp mark_spans(span_ids, outcome, opts) do
      table_name = Keyword.get(opts, :table_name, default_table_name())
      stored_at = System.system_time(:second)

      :ets.insert(table_name, Enum.map(span_ids, &{{:sent_span, &1}, stored_at, outcome}))

      :ok
    end

    @spec span_sent?(String.t(), keyword()) :: boolean()
    def span_sent?(span_id, opts \\ []) do
      table_name = Keyword.get(opts, :table_name, default_table_name())

      :ets.member(table_name, {:sent_span, span_id})
    end

    @spec span_excluded?(String.t(), keyword()) :: boolean()
    def span_excluded?(span_id, opts \\ []) do
      table_name = Keyword.get(opts, :table_name, default_table_name())

      case :ets.lookup(table_name, {:sent_span, span_id}) do
        [{{:sent_span, ^span_id}, _stored_at, :excluded}] -> true
        _other -> false
      end
    end

    @doc """
    The dynamic sampling context the trace's latest transaction went out
    with, or `nil` when none was sent from this node within the markers'
    window.
    """
    @spec sent_trace_context(String.t(), keyword()) :: map() | nil
    def sent_trace_context(trace_id, opts \\ []) do
      table_name = Keyword.get(opts, :table_name, default_table_name())

      case :ets.lookup(table_name, {:sent_trace, trace_id}) do
        [{{:sent_trace, ^trace_id}, _stored_at, context}] -> context
        [] -> nil
      end
    end

    @doc """
    Retrieves a span by its ID, regardless of whether it's a root or child span.
    Returns nil if the span is not found.
    """
    @spec get_span(String.t(), keyword()) :: SpanRecord.t() | nil
    def get_span(span_id, opts \\ []) do
      table_name = Keyword.get(opts, :table_name, default_table_name())

      case :ets.lookup(table_name, {:root_span, span_id}) do
        [{{:root_span, ^span_id}, span, _stored_at}] ->
          span

        [] ->
          case :ets.match_object(table_name, {{:child_span, :_, span_id}, :_, :_}) do
            [{_key, span, _stored_at} | _] -> span
            [] -> nil
          end
      end
    end

    @spec store_span(SpanRecord.t(), keyword()) :: true
    def store_span(span_data, opts \\ []) do
      table_name = Keyword.get(opts, :table_name, default_table_name())
      stored_at = System.system_time(:second)

      if span_data.parent_span_id == nil do
        :ets.insert(table_name, {{:root_span, span_data.span_id}, span_data, stored_at})
      else
        key = {:child_span, span_data.parent_span_id, span_data.span_id}

        :ets.insert(table_name, {key, span_data, stored_at})
      end
    end

    @spec get_root_span(String.t(), keyword()) :: SpanRecord.t() | nil
    def get_root_span(span_id, opts \\ []) do
      table_name = Keyword.get(opts, :table_name, default_table_name())

      case :ets.lookup(table_name, {:root_span, span_id}) do
        [{{:root_span, ^span_id}, span, _stored_at}] -> span
        [] -> nil
      end
    end

    @doc """
    The stored record of a span whose parent is known, by a direct lookup of
    its key; `nil` when it is not stored. `get_span/2` finds a span by its ID
    alone, at the price of a table scan for child spans.
    """
    @spec lookup_span(String.t(), String.t() | nil, keyword()) :: SpanRecord.t() | nil
    def lookup_span(span_id, parent_span_id, opts \\ []) do
      table_name = Keyword.get(opts, :table_name, default_table_name())

      key =
        if parent_span_id == nil,
          do: {:root_span, span_id},
          else: {:child_span, parent_span_id, span_id}

      case :ets.lookup(table_name, key) do
        [{^key, span, _stored_at}] -> span
        [] -> nil
      end
    end

    @spec get_child_spans(String.t(), keyword()) :: [SpanRecord.t()]
    def get_child_spans(parent_span_id, opts \\ []) do
      table_name = Keyword.get(opts, :table_name, default_table_name())

      get_all_descendants(parent_span_id, table_name)
    end

    defp get_all_descendants(parent_span_id, table_name) do
      direct_children =
        :ets.match_object(table_name, {{:child_span, parent_span_id, :_}, :_, :_})
        |> Enum.map(fn {_key, span_data, _stored_at} -> span_data end)

      nested_descendants =
        Enum.flat_map(direct_children, fn child ->
          get_all_descendants(child.span_id, table_name)
        end)

      (direct_children ++ nested_descendants)
      |> Enum.sort_by(& &1.start_time)
    end

    @spec update_span(SpanRecord.t(), keyword()) :: :ok
    def update_span(%{parent_span_id: parent_span_id} = span_data, opts \\ []) do
      table_name = Keyword.get(opts, :table_name, default_table_name())
      stored_at = System.system_time(:second)

      key =
        if parent_span_id == nil do
          {:root_span, span_data.span_id}
        else
          {:child_span, parent_span_id, span_data.span_id}
        end

      :ets.update_element(table_name, key, [{2, span_data}, {3, stored_at}])

      :ok
    end

    @spec remove_root_span(String.t(), keyword()) :: :ok
    def remove_root_span(span_id, opts \\ []) do
      table_name = Keyword.get(opts, :table_name, default_table_name())
      key = {:root_span, span_id}

      :ets.select_delete(table_name, [{{key, :_, :_}, [], [true]}])
      remove_child_spans(span_id, table_name: table_name)

      :ok
    end

    @spec remove_transaction_root_span(String.t(), String.t() | nil, keyword()) :: :ok
    def remove_transaction_root_span(span_id, parent_span_id, opts \\ []) do
      table_name = Keyword.get(opts, :table_name, default_table_name())

      _key =
        if parent_span_id == nil do
          :ets.select_delete(table_name, [{{{:root_span, span_id}, :_, :_}, [], [true]}])
        else
          :ets.delete(table_name, {:child_span, parent_span_id, span_id})
        end

      remove_child_spans(span_id, table_name: table_name)

      :ok
    end

    @spec remove_child_spans(String.t(), keyword()) :: :ok
    def remove_child_spans(parent_span_id, opts) do
      table_name = Keyword.get(opts, :table_name, default_table_name())

      # Finished descendants at every depth were part of the sent
      # transaction, so their records are removed. In-progress descendants
      # are preserved so they can be reported once they finish.
      :ets.match_object(table_name, {{:child_span, parent_span_id, :_}, :_, :_})
      |> Enum.each(fn {key, span_data, _stored_at} ->
        if span_data.end_time != nil do
          :ets.delete(table_name, key)
        end

        remove_child_spans(span_data.span_id, table_name: table_name)
      end)

      :ok
    end

    @spec remove_child_span(String.t(), String.t(), keyword()) :: :ok
    def remove_child_span(parent_span_id, span_id, opts \\ []) do
      table_name = Keyword.get(opts, :table_name, default_table_name())
      key = {:child_span, parent_span_id, span_id}

      :ets.delete(table_name, key)

      :ok
    end

    defp schedule_cleanup(interval) do
      Process.send_after(self(), :cleanup_stale_spans, interval)
    end

    defp cleanup_stale_spans(table_name) do
      now = System.system_time(:second)
      cutoff_time = now - @span_ttl

      root_match_spec = [
        {{{:root_span, :"$1"}, :_, :"$2"}, [{:<, :"$2", cutoff_time}], [:"$1"]}
      ]

      expired_root_spans = :ets.select(table_name, root_match_spec)

      Enum.each(expired_root_spans, fn span_id ->
        remove_root_span(span_id, table_name: table_name)
      end)

      child_match_spec = [
        {{{:child_span, :_, :_}, :_, :"$1"}, [{:<, :"$1", cutoff_time}], [true]}
      ]

      :ets.select_delete(table_name, child_match_spec)

      sent_cutoff_time = now - @sent_span_ttl

      sent_match_spec = [
        {{{:sent_span, :_}, :"$1", :_}, [{:<, :"$1", sent_cutoff_time}], [true]},
        {{{:sent_trace, :_}, :"$1", :_}, [{:<, :"$1", sent_cutoff_time}], [true]}
      ]

      :ets.select_delete(table_name, sent_match_spec)
    end

    defp default_table_name do
      Module.concat(__MODULE__, ETSTable)
    end
  end
end
