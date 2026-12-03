if Sentry.OpenTelemetry.VersionChecker.tracing_compatible?() do
  defmodule Sentry.OpenTelemetry.Propagator do
    @moduledoc """
    OpenTelemetry propagator for Sentry distributed tracing.

    This propagator implements the `sentry-trace` and `sentry-baggage` header propagation
    to enable distributed tracing across service boundaries. It follows the W3C Trace Context.
    """

    import Bitwise

    require Record
    alias Sentry.LoggerUtils
    alias Sentry.OpenTelemetry.Baggage
    alias OpenTelemetry.Tracer, as: Tracer

    @behaviour :otel_propagator_text_map

    @fields Record.extract(:span_ctx, from_lib: "opentelemetry_api/include/opentelemetry.hrl")
    Record.defrecordp(:span_ctx, @fields)

    @sentry_trace_key "sentry-trace"
    @sentry_baggage_key "baggage"
    @sentry_trace_ctx_key :"sentry-trace"
    @sentry_baggage_ctx_key :"sentry-baggage"

    @impl true
    def fields(_opts) do
      [@sentry_trace_key, @sentry_baggage_key]
    end

    @impl true
    def inject(ctx, carrier, setter, _opts) do
      case Tracer.current_span_ctx(ctx) do
        span_ctx(trace_id: tid, span_id: sid, trace_flags: flags) when tid != 0 and sid != 0 ->
          sentry_trace_header = encode_sentry_trace({tid, sid, flags})
          carrier = setter.(@sentry_trace_key, sentry_trace_header, carrier)

          baggage_value = :otel_ctx.get_value(ctx, @sentry_baggage_ctx_key, :not_found)
          baggage_value = ensure_org_id_in_baggage(baggage_value)

          if is_binary(baggage_value) do
            setter.(@sentry_baggage_key, baggage_value, carrier)
          else
            carrier
          end

        _ ->
          carrier
      end
    end

    @impl true
    def extract(ctx, carrier, _keys_fun, getter, _opts) do
      case getter.(@sentry_trace_key, carrier) do
        header when is_binary(header) ->
          case decode_sentry_trace(header) do
            {:ok, {trace_hex, span_hex, sampled}} ->
              raw_baggage = getter.(@sentry_baggage_key, carrier)

              if should_continue_trace?(raw_baggage) do
                ctx =
                  ctx
                  |> :otel_ctx.set_value(@sentry_trace_ctx_key, {trace_hex, span_hex, sampled})
                  |> maybe_set_baggage(raw_baggage)

                trace_id = hex_to_int(trace_hex)
                span_id = hex_to_int(span_hex)

                remote_span_ctx =
                  trace_id
                  |> :otel_tracer.from_remote_span(span_id, 1)
                  |> span_ctx(tracestate: incoming_tracestate(sampled, raw_baggage))

                Tracer.set_current_span(ctx, remote_span_ctx)
              else
                sdk_org_id = Sentry.Config.effective_org_id()
                baggage_org_id = extract_baggage_org_id(raw_baggage)

                reason =
                  if sdk_org_id != nil and baggage_org_id != nil do
                    "org ID mismatch"
                  else
                    "org ID missing (strict mode)"
                  end

                LoggerUtils.warning(
                  "[Sentry] Not continuing trace: #{reason} (sdk: #{inspect(sdk_org_id)}, incoming: #{inspect(baggage_org_id)})"
                )

                restart_trace(ctx)
              end

            {:error, _reason} ->
              validate_w3c_parent(ctx, carrier, getter)
          end

        _ ->
          validate_w3c_parent(ctx, carrier, getter)
      end
    end

    defp validate_w3c_parent(ctx, carrier, getter) do
      with span_ctx(is_remote: true) <- Tracer.current_span_ctx(ctx),
           traceparent when is_binary(traceparent) <- getter.("traceparent", carrier),
           false <- should_continue_trace?(getter.(@sentry_baggage_key, carrier)) do
        restart_trace(ctx)
      else
        _ -> ctx
      end
    end

    defp restart_trace(ctx) do
      case Tracer.current_span_ctx(ctx) do
        span_ctx(is_remote: false) ->
          ctx

        _ ->
          ctx
          |> Tracer.set_current_span(:undefined)
          |> :otel_ctx.remove(@sentry_trace_ctx_key)
          |> :otel_ctx.remove(@sentry_baggage_ctx_key)
          |> Baggage.clear()
      end
    end

    # Encode trace ID, span ID, and sampled flag to sentry-trace header format
    # Format: {trace_id}-{span_id}-{sampled}
    defp encode_sentry_trace({trace_id_int, span_id_int, trace_flags}) do
      sampled = if (trace_flags &&& 1) == 1, do: "1", else: "0"
      int_to_hex(trace_id_int, 16) <> "-" <> int_to_hex(span_id_int, 8) <> "-" <> sampled
    end

    # Decode sentry-trace header
    # Format: {trace_id}-{span_id}-{sampled} or {trace_id}-{span_id}
    defp decode_sentry_trace(
           <<trace_hex::binary-size(32), "-", span_hex::binary-size(16), "-",
             sampled::binary-size(1)>>
         ) do
      if valid_hex?(trace_hex) and valid_hex?(span_hex) do
        {:ok, {trace_hex, span_hex, sampled == "1"}}
      else
        {:error, :invalid_format}
      end
    end

    defp decode_sentry_trace(<<trace_hex::binary-size(32), "-", span_hex::binary-size(16)>>) do
      if valid_hex?(trace_hex) and valid_hex?(span_hex) do
        {:ok, {trace_hex, span_hex, nil}}
      else
        {:error, :invalid_format}
      end
    end

    defp decode_sentry_trace(_invalid) do
      {:error, :invalid_format}
    end

    defp valid_hex?(value), do: match?({:ok, _}, Base.decode16(value, case: :mixed))

    defp incoming_tracestate(nil = _deferred, _raw_baggage), do: :otel_tracestate.new()

    defp incoming_tracestate(sampled, raw_baggage) when is_boolean(sampled) do
      sample_rate = baggage_float(raw_baggage, "sentry-sample_rate", &(&1 >= 0.0 and &1 <= 1.0))
      sample_rand = baggage_float(raw_baggage, "sentry-sample_rand", &(&1 >= 0.0 and &1 < 1.0))

      sample_rand_value =
        case sample_rand do
          {value, _float} -> value
          nil -> Float.to_string(generate_sample_rand(sampled, sample_rate))
        end

      sample_rate_member =
        case sample_rate do
          {value, _float} -> [{"sentry-sample_rate", value}]
          nil -> []
        end

      :otel_tracestate.new(
        sample_rate_member ++
          [
            {"sentry-sample_rand", sample_rand_value},
            {"sentry-sampled", to_string(sampled)}
          ]
      )
    end

    defp generate_sample_rand(true, {_value, rate}) when rate > 0.0,
      do: :rand.uniform() * rate

    defp generate_sample_rand(false, {_value, rate}) when rate < 1.0,
      do: rate + :rand.uniform() * (1.0 - rate)

    defp generate_sample_rand(_sampled, _sample_rate), do: :rand.uniform()

    defp baggage_float(raw_baggage, key, valid?) do
      with value when is_binary(value) <- baggage_value(raw_baggage, key),
           {float, ""} <- Float.parse(value),
           true <- valid?.(float) do
        {value, float}
      else
        _invalid_or_missing -> nil
      end
    end

    defp maybe_set_baggage(ctx, :undefined), do: ctx
    defp maybe_set_baggage(ctx, ""), do: ctx
    defp maybe_set_baggage(ctx, nil), do: ctx

    defp maybe_set_baggage(ctx, baggage) when is_binary(baggage) do
      :otel_ctx.set_value(ctx, @sentry_baggage_ctx_key, baggage)
    end

    # Convert hex string to integer
    defp hex_to_int(hex) do
      hex
      |> Base.decode16!(case: :mixed)
      |> :binary.decode_unsigned()
    end

    # Convert integer to hex string with padding
    defp int_to_hex(value, num_bytes) do
      value
      |> :binary.encode_unsigned()
      |> bin_pad_left(num_bytes)
      |> Base.encode16(case: :lower)
    end

    # Pad binary to specified number of bytes
    defp bin_pad_left(bin, total_bytes) do
      missing = total_bytes - byte_size(bin)
      if missing > 0, do: :binary.copy(<<0>>, missing) <> bin, else: bin
    end

    # Ensure sentry-org_id is present in the baggage string
    defp ensure_org_id_in_baggage(baggage) when is_binary(baggage) do
      org_id = Sentry.Config.effective_org_id()

      if org_id != nil and extract_baggage_org_id(baggage) == nil do
        # Strip any existing sentry-org_id entries with empty values before appending
        # to avoid producing duplicate keys (e.g. "sentry-org_id=,sentry-org_id=99").
        stripped =
          baggage
          |> String.split(",")
          |> Enum.reject(fn entry ->
            case String.split(String.trim(entry), "=", parts: 2) do
              ["sentry-org_id", value] -> String.trim(value) == ""
              _ -> false
            end
          end)
          |> Enum.join(",")

        if stripped == "" do
          "sentry-org_id=" <> org_id
        else
          stripped <> ",sentry-org_id=" <> org_id
        end
      else
        baggage
      end
    end

    defp ensure_org_id_in_baggage(_baggage) do
      case Sentry.Config.effective_org_id() do
        nil -> :not_found
        org_id -> "sentry-org_id=" <> org_id
      end
    end

    # Extract sentry-org_id from a baggage header string
    defp extract_baggage_org_id(baggage), do: baggage_value(baggage, "sentry-org_id")

    defp baggage_value(baggage, key) when is_binary(baggage) do
      baggage
      |> String.split(",")
      |> Enum.find_value(fn entry ->
        case String.split(String.trim(entry), "=", parts: 2) do
          [^key, value] ->
            trimmed = String.trim(value)
            if trimmed == "", do: nil, else: trimmed

          _ ->
            nil
        end
      end)
    end

    defp baggage_value(_baggage, _key), do: nil

    # Determine whether to continue an incoming trace based on org_id validation
    @doc false
    def should_continue_trace?(raw_baggage) do
      sdk_org_id = Sentry.Config.effective_org_id()
      baggage_org_id = extract_baggage_org_id(raw_baggage)
      strict = Sentry.Config.strict_trace_continuation?()

      cond do
        # Mismatched org IDs always reject
        sdk_org_id != nil and baggage_org_id != nil and sdk_org_id != baggage_org_id ->
          false

        # In strict mode, both must be present and match (unless both are missing)
        strict and sdk_org_id == nil and baggage_org_id == nil ->
          true

        strict ->
          sdk_org_id != nil and sdk_org_id == baggage_org_id

        true ->
          true
      end
    end
  end
end
