if Sentry.OpenTelemetry.VersionChecker.tracing_compatible?() do
  defmodule Sentry.OpenTelemetry.SpanProcessor do
    @moduledoc false

    @behaviour :otel_span_processor

    alias OpenTelemetry.SemConv.ClientAttributes, as: ClientAttributes
    require OpenTelemetry.SemConv.Incubating.DBAttributes, as: DBAttributes
    require OpenTelemetry.SemConv.Incubating.HTTPAttributes, as: HTTPAttributes
    alias OpenTelemetry.SemConv.Incubating.URLAttributes, as: URLAttributes
    require OpenTelemetry.SemConv.Incubating.MessagingAttributes, as: MessagingAttributes
    require OpenTelemetry.SemConv.Incubating.RPCAttributes, as: RPCAttributes

    alias Sentry.{ClientError, ClientReport, Config, LoggerUtils}

    alias Sentry.{Transaction, OpenTelemetry.SpanStorage, OpenTelemetry.SpanRecord}
    alias Sentry.OpenTelemetry.Baggage
    alias Sentry.OpenTelemetry.DynamicSamplingContext
    alias Sentry.Interfaces.Span

    require Record

    Record.defrecordp(
      :otel_status,
      :status,
      Record.extract(:status, from_lib: "opentelemetry_api/include/opentelemetry.hrl")
    )

    @impl :otel_span_processor
    def on_start(ctx, otel_span, _config) do
      otel_span = mark_parent_is_remote(ctx, otel_span)

      # A trace continued from an upstream service carries that service's
      # dynamic sampling context in its baggage header, which the propagator
      # keeps in the context. The span start is the only point where that
      # context is reachable, so the header is kept on the stored span record
      # from here on, within its size limit (see keep_baggage/1).
      baggage = ctx |> Baggage.get() |> Baggage.within_size_limit()
      span_record = %{SpanRecord.new(otel_span) | baggage: baggage}
      SpanStorage.store_span(span_record)
      otel_span
    end

    if SpanRecord.parent_is_remote_on_record?() do
      defp mark_parent_is_remote(_ctx, otel_span), do: otel_span
    else
      # Older opentelemetry releases don't carry parent_span_is_remote on the
      # span record, but the parent's span context always knows whether it came
      # off the wire. Recording it as an attribute here is the only point where
      # that context is still reachable; SpanRecord strips it again so it never
      # reaches a reported payload.
      Record.defrecordp(
        :span_ctx,
        Record.extract(:span_ctx, from_lib: "opentelemetry_api/include/opentelemetry.hrl")
      )

      Record.defrecordp(
        :otel_span_rec,
        Record.extract(:span, from_lib: "opentelemetry/include/otel_span.hrl")
      )

      defp mark_parent_is_remote(ctx, otel_span) do
        case :otel_tracer.current_span_ctx(ctx) do
          span_ctx(is_remote: true) ->
            attributes =
              :otel_attributes.set(
                %{SpanRecord.parent_is_remote_attribute() => true},
                otel_span_rec(otel_span, :attributes)
              )

            otel_span_rec(otel_span, attributes: attributes)

          _ ->
            otel_span
        end
      end
    end

    @impl :otel_span_processor
    def on_end(otel_span, _config) do
      span_record = otel_span |> SpanRecord.new() |> keep_baggage()
      SpanStorage.update_span(span_record)

      process_span(span_record)
    end

    # The ended span is rebuilt from OpenTelemetry's record, which knows
    # nothing of the baggage recorded at its start.
    defp keep_baggage(span_record) do
      case SpanStorage.lookup_span(span_record.span_id, span_record.parent_span_id) do
        %SpanRecord{baggage: baggage} -> %{span_record | baggage: baggage}
        nil -> span_record
      end
    end

    @impl :otel_span_processor
    def force_flush(_config) do
      :ok
    end

    defp process_span(span_record) do
      cond do
        # Already reported as part of its parent's transaction (it finished
        # while that transaction was being sent) - don't report it twice
        SpanStorage.span_sent?(span_record.span_id) ->
          true

        # No parent = definitely a root
        span_record.parent_span_id == nil ->
          finalize_transaction(span_record)

        SpanStorage.span_excluded?(span_record.parent_span_id) ->
          finalize_transaction(span_record, parent_already_sent?: true, excluded?: true)

        # The parent's transaction was already sent, so this span cannot be
        # attached to it anymore - report it as a follow-up transaction of
        # the same trace instead
        SpanStorage.span_sent?(span_record.parent_span_id) ->
          finalize_transaction(span_record, parent_already_sent?: true)

        # Parent exists locally - this is a child span, not a transaction root
        has_local_parent_span?(span_record.parent_span_id) ->
          true

        # A remote parent never appears in this node's storage, so this span is
        # the local root of a trace continued from elsewhere. Must stay below
        # the local-parent check: OTel copies the parent's span_ctx into every
        # child, so is_remote stays true for the whole local subtree - checked
        # any earlier, every span in the trace becomes its own transaction.
        # Compared to true explicitly because the field is :undefined for
        # parentless spans, which is truthy.
        span_record.parent_span_is_remote == true ->
          finalize_transaction(span_record)

        # Parent is remote (distributed tracing) - treat server spans as
        # transaction roots
        server_span?(span_record) ->
          finalize_transaction(span_record)

        true ->
          LoggerUtils.debug(fn ->
            "Discarding span #{span_record.name} (#{span_record.span_id}): its parent " <>
              "#{span_record.parent_span_id} is neither in span storage nor recently sent, " <>
              "so there is no transaction to attach it to"
          end)

          true
      end
    end

    defp has_local_parent_span?(parent_span_id) do
      SpanStorage.span_exists?(parent_span_id)
    end

    # Check if it's an HTTP server request span, a LiveView span, or an Oban consumer span
    defp server_span?(%{kind: :server} = span_record) do
      http_server_span?(span_record) or liveview_span?(span_record)
    end

    defp server_span?(%{kind: :consumer} = span_record) do
      oban_consumer_span?(span_record)
    end

    defp server_span?(_), do: false

    defp http_server_span?(%{kind: :server, attributes: attributes}) do
      Map.has_key?(attributes, to_string(HTTPAttributes.http_request_method()))
    end

    # Check if span name matches LiveView lifecycle patterns
    defp liveview_span?(%{origin: "opentelemetry_phoenix"}), do: true
    defp liveview_span?(_), do: false

    defp oban_consumer_span?(%{kind: :consumer, attributes: attributes}) do
      Map.get(attributes, to_string(MessagingAttributes.messaging_system())) == :oban
    end

    defp finalize_transaction(span_record, opts \\ []) do
      # Children still running when the root ends are excluded from the
      # payload: a reported span must have an end timestamp. Their records
      # stay in storage until they finish.
      child_span_records =
        span_record.span_id
        |> SpanStorage.get_child_spans()
        |> Enum.filter(& &1.end_time)

      # Every span of the transaction gets a marker - late spans may continue
      # the trace from any of them, not just the root. Markers must precede
      # the send: a span ending while the send is in flight must already see
      # its parent as sent to be promoted. They record that the transaction
      # was finalized locally - not that delivery succeeded - since once the
      # records are removed below, later spans can never be attached to this
      # transaction either way.
      finalized_span_ids = [span_record.span_id | Enum.map(child_span_records, & &1.span_id)]

      result =
        if Keyword.get(opts, :excluded?, false) or ignored_response_status?(span_record) do
          :ok = SpanStorage.mark_spans_excluded(finalized_span_ids)
          discard_transaction(build_transaction(span_record, child_span_records, opts))
        else
          transaction = build_transaction(span_record, child_span_records, opts)

          :ok =
            SpanStorage.mark_transaction_sent(
              finalized_span_ids,
              span_record.trace_id,
              transaction.dynamic_sampling_context
            )

          send_transaction(transaction)
        end

      :ok =
        SpanStorage.remove_transaction_root_span(
          span_record.span_id,
          span_record.parent_span_id
        )

      result
    end

    defp ignored_response_status?(%{kind: :server, attributes: attributes} = span_record) do
      case Map.get(attributes, to_string(HTTPAttributes.http_response_status_code())) do
        status when is_integer(status) ->
          ignored? =
            Enum.any?(Config.traces_ignore_http_status_codes(), &status_matches?(&1, status))

          if ignored? do
            LoggerUtils.debug(fn ->
              "Discarding transaction #{span_record.name} (#{span_record.span_id}): " <>
                "its response status #{status} is listed in :traces_ignore_http_status_codes"
            end)
          end

          ignored?

        _other ->
          false
      end
    end

    defp ignored_response_status?(_span_record), do: false

    defp status_matches?(%Range{} = range, status), do: status in range
    defp status_matches?(code, status), do: code == status

    defp discard_transaction(transaction) do
      ClientReport.Sender.record_discarded_events(:event_processor, [transaction])
      true
    end

    defp send_transaction(transaction) do
      case Sentry.send_transaction(transaction) do
        {:ok, _id} ->
          true

        :ignored ->
          true

        :excluded ->
          true

        {:error, %ClientError{reason: :rate_limited} = error} ->
          LoggerUtils.debug(fn ->
            "Failed to send transaction to Sentry: #{inspect(error)}"
          end)

          {:error, :invalid_span}

        {:error, error} ->
          LoggerUtils.log(fn -> "Failed to send transaction to Sentry: #{inspect(error)}" end)
          {:error, :invalid_span}
      end
    end

    defp build_transaction(root_span_record, child_span_records, opts) do
      root_span = build_span(root_span_record)
      child_spans = Enum.map(child_span_records, &build_span(&1))

      transaction_name = transaction_name(root_span_record)

      Transaction.new(%{
        span_id: root_span.span_id,
        transaction: transaction_name,
        transaction_info: %{source: :custom},
        start_timestamp: root_span_record.start_time,
        timestamp: root_span_record.end_time,
        contexts: %{
          trace: build_trace_context(root_span_record, opts)
        },
        spans: child_spans,
        dynamic_sampling_context:
          dynamic_sampling_context(root_span_record, transaction_name, opts)
      })
    end

    # The context is frozen once known: a follow-up transaction (a span that
    # ended after its parent's transaction was sent) keeps the context that
    # transaction went out with, a continued trace keeps the one it arrived
    # with for this trace, and a trace without one builds its own.
    defp dynamic_sampling_context(root_span_record, transaction_name, opts) do
      sent_context(root_span_record, opts) ||
        DynamicSamplingContext.from_baggage(root_span_record.baggage, root_span_record.trace_id) ||
        DynamicSamplingContext.build(root_span_record, transaction_name)
    end

    defp sent_context(span_record, opts) do
      if Keyword.get(opts, :parent_already_sent?, false) do
        SpanStorage.sent_trace_context(span_record.trace_id)
      end
    end

    defp transaction_name(
           %{attributes: %{unquote(to_string(MessagingAttributes.messaging_system())) => :oban}} =
             span_record
         ) do
      span_record.attributes["oban.job.worker"]
    end

    defp transaction_name(span_record), do: span_record.name

    defp build_trace_context(span_record, opts) do
      {op, description} = get_op_description(span_record)

      data = span_data(span_record)

      data =
        if Keyword.get(opts, :parent_already_sent?, false) do
          Map.put(data, "sentry.parent_span_already_sent", true)
        else
          data
        end

      context = %{
        trace_id: span_record.trace_id,
        span_id: span_record.span_id,
        parent_span_id: span_record.parent_span_id,
        op: op,
        description: description,
        origin: span_record.origin,
        data: data
      }

      # The root span is the transaction, so it is not copied into `spans`.
      # Its status still has to land on contexts.trace; child spans keep
      # their own status from build_span/1. Skip the key when there is none.
      context = put_trace_status(context, span_status(span_record))

      # Add links if present (for root spans, links go in trace context)
      if span_record.links != [] do
        Map.put(context, :links, format_links(span_record.links))
      else
        context
      end
    end

    defp put_trace_status(context, nil), do: context
    defp put_trace_status(context, status), do: Map.put(context, :status, status)

    defp get_op_description(
           %{
             attributes: %{
               unquote(to_string(HTTPAttributes.http_request_method())) => http_request_method
             }
           } = span_record
         ) do
      op = "http.#{span_record.kind}"

      client_address =
        Map.get(span_record.attributes, to_string(ClientAttributes.client_address()))

      url_path = Map.get(span_record.attributes, to_string(URLAttributes.url_path()))

      # Build description with method and path
      description =
        case url_path do
          nil -> to_string(http_request_method)
          path -> "#{http_request_method} #{path}"
        end

      description =
        if client_address do
          "#{description} from #{client_address}"
        else
          description
        end

      {op, description}
    end

    defp get_op_description(
           %{attributes: %{unquote(to_string(DBAttributes.db_system())) => _db_system}} =
             span_record
         ) do
      db_query_text = Map.get(span_record.attributes, "db.statement")

      {"db", db_query_text}
    end

    defp get_op_description(%{
           attributes:
             %{unquote(to_string(MessagingAttributes.messaging_system())) => :oban} = attributes
         }) do
      {"queue.process", attributes["oban.job.worker"]}
    end

    defp get_op_description(span_record) do
      {span_record.name, span_record.name}
    end

    defp build_span(span_record) do
      {op, description} = get_op_description(span_record)

      data = span_data(span_record)

      span = %Span{
        op: op,
        description: description,
        start_timestamp: span_record.start_time,
        timestamp: span_record.end_time,
        trace_id: span_record.trace_id,
        span_id: span_record.span_id,
        parent_span_id: span_record.parent_span_id,
        origin: span_record.origin,
        data: Map.put(data, "otel.kind", span_record.kind),
        status: span_status(span_record)
      }

      # Add links if present (for child spans, links go in the span itself).
      # When links is empty, the span retains links: nil (struct default), which is
      # consistent with how other optional Span fields (status, tags, op) are handled —
      # they are also sent as null via Map.from_struct/1 in Transaction.to_payload/1.
      if span_record.links != [] do
        %{span | links: format_links(span_record.links)}
      else
        span
      end
    end

    defp span_data(span_record) do
      data = filter_attributes(span_record.attributes)

      case span_record.status do
        otel_status(code: :error, message: message) ->
          data = Map.put(data, "otel.status_code", "ERROR")

          if is_binary(message) and message != "" do
            Map.put(data, "otel.status_description", message)
          else
            data
          end

        otel_status(code: :ok) ->
          Map.put(data, "otel.status_code", "OK")

        _ ->
          data
      end
    end

    # Explicit success takes precedence over inferred HTTP errors. An explicit
    # error may use a more specific HTTP or gRPC error status, but cannot become "ok".
    defp span_status(%{status: otel_status(code: :ok)}), do: "ok"

    defp span_status(span_record) do
      http_status = http_span_status(span_record.attributes)

      case span_record.status do
        otel_status(code: :error) when http_status in [nil, "ok"] ->
          grpc_error_status(span_record.attributes)

        _ ->
          http_status
      end
    end

    # Sentry's span statuses are the gRPC status codes:
    # https://develop.sentry.dev/sdk/telemetry/traces/opentelemetry/#span-status
    @grpc_error_statuses %{
      1 => "cancelled",
      2 => "unknown_error",
      3 => "invalid_argument",
      4 => "deadline_exceeded",
      5 => "not_found",
      6 => "already_exists",
      7 => "permission_denied",
      8 => "resource_exhausted",
      9 => "failed_precondition",
      10 => "aborted",
      11 => "out_of_range",
      12 => "unimplemented",
      13 => "internal_error",
      14 => "unavailable",
      15 => "data_loss",
      16 => "unauthenticated"
    }

    defp grpc_error_status(%{
           unquote(to_string(RPCAttributes.rpc_grpc_status_code())) => grpc_status_code
         }) do
      Map.get(@grpc_error_statuses, grpc_status_code, "unknown_error")
    end

    defp grpc_error_status(_attributes), do: "unknown_error"

    defp http_span_status(%{
           unquote(to_string(HTTPAttributes.http_response_status_code())) =>
             http_response_status_code
         }) do
      to_status(http_response_status_code)
    end

    defp http_span_status(_attributes), do: nil

    # WebSocket upgrade spans doesn't have a HTTP status
    defp to_status(nil), do: nil

    # 1xx, 2xx, and 3xx are not failures. Redirects (301, 302, 304, 307, 308)
    # must not be reported as unknown_error.
    defp to_status(status) when status in 100..399, do: "ok"

    # Same table as Sentry's getSpanStatusFromHttpCode, plus 499 => cancelled
    # (nginx "client closed request"), which this SDK already reported.
    for {status, string} <- %{
          400 => "invalid_argument",
          401 => "unauthenticated",
          403 => "permission_denied",
          404 => "not_found",
          409 => "already_exists",
          413 => "failed_precondition",
          429 => "resource_exhausted",
          499 => "cancelled",
          500 => "internal_error",
          501 => "unimplemented",
          503 => "unavailable",
          504 => "deadline_exceeded"
        } do
      defp to_status(unquote(status)), do: unquote(string)
    end

    defp to_status(status) when status in 400..499, do: "invalid_argument"
    defp to_status(status) when status in 500..599, do: "internal_error"

    defp to_status(_any), do: "unknown_error"

    defp filter_attributes(attributes) do
      attributes
      |> Enum.reject(fn {key, value} ->
        case {key, value} do
          {"db.url", "ecto:"} -> true
          {"db.url", nil} -> true
          {"db.url", ""} -> true
          _ -> false
        end
      end)
      |> Map.new()
    end

    # Format span links according to Sentry spec
    # https://develop.sentry.dev/sdk/telemetry/traces/span-links/
    #
    # Note: The spec defines an optional `sampled` boolean, but the OTel link record
    # only exposes `tracestate` (vendor key-value pairs), not `trace_flags` (which
    # contains the sampled bit). The sampled field cannot be extracted from the
    # current OTel Erlang SDK link record structure.
    defp format_links(links) do
      Enum.map(links, fn link ->
        formatted = %{
          span_id: link.span_id,
          trace_id: link.trace_id
        }

        # Add attributes if present
        if map_size(link.attributes) > 0 do
          Map.put(formatted, :attributes, link.attributes)
        else
          formatted
        end
      end)
    end
  end
end
