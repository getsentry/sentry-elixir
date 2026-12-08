if Sentry.OpenTelemetry.VersionChecker.tracing_compatible?() do
  defmodule Sentry.OpenTelemetry.Sampler do
    @moduledoc false

    import Bitwise, only: [band: 2]

    require Record

    alias OpenTelemetry.{Span, Tracer}
    alias Sentry.Callback
    alias Sentry.ClientReport
    alias SamplingContext

    @behaviour :otel_sampler

    @fields Record.extract(:span_ctx, from_lib: "opentelemetry_api/include/opentelemetry.hrl")
    Record.defrecordp(:span_ctx, @fields)

    @sentry_sample_rate_key "sentry-sample_rate"
    @sentry_sample_rand_key "sentry-sample_rand"
    @sentry_sampled_key "sentry-sampled"
    @max_tracestate_members 32
    @sampling_keys [@sentry_sample_rate_key, @sentry_sample_rand_key, @sentry_sampled_key]

    @impl true
    def setup(config) do
      config
    end

    @impl true
    def description(_) do
      "SentrySampler"
    end

    @impl true
    def should_sample(
          ctx,
          trace_id,
          _links,
          span_name,
          span_kind,
          attributes,
          config
        ) do
      {result, discard_reason} =
        if config[:drop] && span_name in config[:drop] do
          {{:drop, [], []}, :sample_rate}
        else
          traces_sampler = Sentry.Config.traces_sampler()
          traces_sample_rate = Sentry.Config.traces_sample_rate()

          case get_trace_sampling_decision(ctx) do
            {:inherit, trace_sampled, tracestate} ->
              tracing_enabled? = not is_nil(traces_sample_rate) or not is_nil(traces_sampler)

              decision =
                if trace_sampled and tracing_enabled?, do: :record_and_sample, else: :drop

              {{decision, [], tracestate}, :sample_rate}

            {:sample, parent_sampled, tracestate} when not is_nil(traces_sampler) ->
              sampling_context =
                build_sampling_context(parent_sampled, span_name, span_kind, attributes, trace_id)

              {{decision, attributes, sampling_members}, reason} =
                make_sampler_decision(traces_sampler, sampling_context, traces_sample_rate)

              {{decision, attributes, put_sampling_members(tracestate, sampling_members)}, reason}

            {:sample, true, tracestate} ->
              {decision, sampling_members} =
                if is_nil(traces_sample_rate) do
                  {:drop, []}
                else
                  sample_rand = (:rand.uniform(1_000_000) - 1) / 1_000_000

                  {:record_and_sample,
                   [
                     {@sentry_sample_rand_key, :erlang.float_to_binary(sample_rand, decimals: 6)},
                     {@sentry_sampled_key, "true"}
                   ]}
                end

              {{decision, [], put_sampling_members(tracestate, sampling_members)}, :sample_rate}

            {:sample, nil, tracestate} ->
              {decision, attributes, sampling_members} =
                make_sampling_decision(traces_sample_rate)

              {{decision, attributes, put_sampling_members(tracestate, sampling_members)},
               :sample_rate}
          end
        end

      case result do
        {:drop, _, _} ->
          record_discarded_transaction(discard_reason)
          result

        _ ->
          result
      end
    end

    defp get_trace_sampling_decision(ctx) do
      case Tracer.current_span_ctx(ctx) do
        :undefined ->
          {:sample, nil, nil}

        span_ctx ->
          tracestate = Span.tracestate(span_ctx)
          trace_sampled = get_tracestate_value(tracestate, @sentry_sampled_key)

          case trace_sampled do
            "true" ->
              {:inherit, true, tracestate}

            "false" ->
              {:inherit, false, tracestate}

            _ ->
              get_w3c_sampling_decision(ctx, span_ctx, tracestate)
          end
      end
    end

    defp get_w3c_sampling_decision(
           ctx,
           span_ctx(is_valid: true, is_remote: true, trace_flags: flags) = parent,
           tracestate
         ) do
      if deferred_sentry_parent?(ctx, parent) do
        {:sample, nil, nil}
      else
        sampled = if band(flags, 1) == 1, do: true

        tracestate =
          if is_list(tracestate), do: :otel_tracestate.new(tracestate), else: tracestate

        {:sample, sampled, tracestate}
      end
    end

    defp get_w3c_sampling_decision(_ctx, _parent, _tracestate), do: {:sample, nil, nil}

    defp put_sampling_members(nil, sampling_members), do: sampling_members
    defp put_sampling_members(tracestate, []), do: tracestate

    defp put_sampling_members(tracestate, sampling_members) do
      vendor_members =
        tracestate
        |> :otel_tracestate.encode_header()
        |> :binary.split(",", [:global, :trim_all])
        |> Enum.map(fn member ->
          [key, value] = :binary.split(member, "=")
          {key, value}
        end)
        |> Enum.reject(fn {key, _} -> key in @sampling_keys end)
        |> Enum.take(@max_tracestate_members - length(sampling_members))

      :otel_tracestate.new(sampling_members ++ vendor_members)
    end

    defp deferred_sentry_parent?(ctx, span_ctx(trace_id: trace_id, span_id: span_id)) do
      case :otel_ctx.get_value(ctx, :"sentry-trace", :undefined) do
        {trace_hex, span_hex, nil} ->
          String.to_integer(trace_hex, 16) == trace_id and
            String.to_integer(span_hex, 16) == span_id

        _ ->
          false
      end
    end

    defp make_sampling_decision(sample_rate) do
      cond do
        is_nil(sample_rate) ->
          {:drop, [], []}

        sample_rate == 0.0 ->
          tracestate = build_tracestate(sample_rate, 1.0, false)
          {:drop, [], tracestate}

        sample_rate == 1.0 ->
          tracestate = build_tracestate(sample_rate, 0.0, true)
          {:record_and_sample, [], tracestate}

        true ->
          random_value = :rand.uniform()
          sampled = random_value < sample_rate
          tracestate = build_tracestate(sample_rate, random_value, sampled)
          decision = if sampled, do: :record_and_sample, else: :drop
          {decision, [], tracestate}
      end
    end

    @doc false
    # The sampling decision a tracestate carries, as the strings the dynamic
    # sampling context sends; a value the tracestate lacks is nil.
    @spec decision(term()) :: %{
            sample_rate: String.t() | nil,
            sample_rand: String.t() | nil,
            sampled: String.t() | nil
          }
    def decision(tracestate) do
      %{
        sample_rate: decision_value(tracestate, @sentry_sample_rate_key),
        sample_rand: decision_value(tracestate, @sentry_sample_rand_key),
        sampled: decision_value(tracestate, @sentry_sampled_key)
      }
    end

    # :otel_tracestate.get/2 returns the empty charlist for a member the
    # tracestate lacks.
    defp decision_value(tracestate, key) do
      case get_tracestate_value(tracestate, key) do
        [] -> nil
        value -> value
      end
    end

    defp build_tracestate(sample_rate, random_value, sampled) do
      [
        {@sentry_sample_rate_key, Float.to_string(sample_rate)},
        {@sentry_sample_rand_key, Float.to_string(random_value)},
        {@sentry_sampled_key, to_string(sampled)}
      ]
    end

    defp get_tracestate_value(tracestate, key) when is_list(tracestate) do
      case List.keyfind(tracestate, key, 0) do
        {^key, value} -> value
        nil -> nil
      end
    end

    defp get_tracestate_value(tracestate, key), do: :otel_tracestate.get(key, tracestate)

    defp build_sampling_context(parent_sampled, span_name, _span_kind, attributes, trace_id) do
      transaction_context = %{
        name: span_name,
        op: span_name,
        trace_id: trace_id,
        attributes: attributes
      }

      sampling_context = %SamplingContext{
        transaction_context: transaction_context,
        parent_sampled: parent_sampled
      }

      sampling_context
    end

    defp make_sampler_decision(traces_sampler, sampling_context, fallback_sample_rate) do
      invocation = Callback.to_fun(:traces_sampler, traces_sampler, [sampling_context])

      case Callback.run(:traces_sampler, invocation) do
        {:ok, result} ->
          sample_rate =
            case Callback.validate(
                   :traces_sampler,
                   normalize_sampler_result(result),
                   &valid_sample_rate?/1,
                   "a boolean or a float between 0.0 and 1.0"
                 ) do
              {:ok, sample_rate} -> sample_rate
              :invalid -> 0.0
            end

          {make_sampling_decision(sample_rate), :sample_rate}

        :failed ->
          make_fallback_decision(fallback_sample_rate)
      end
    end

    defp valid_sample_rate?(sample_rate) do
      is_float(sample_rate) and sample_rate >= 0.0 and sample_rate <= 1.0
    end

    defp make_fallback_decision(nil) do
      {{:drop, [], [{@sentry_sampled_key, "false"}]}, :callback_error}
    end

    defp make_fallback_decision(fallback_sample_rate) do
      {make_sampling_decision(fallback_sample_rate), :sample_rate}
    end

    defp normalize_sampler_result(true), do: 1.0
    defp normalize_sampler_result(false), do: 0.0
    defp normalize_sampler_result(rate), do: rate

    defp record_discarded_transaction(reason) do
      ClientReport.Sender.record_discarded_events(reason, "transaction")

      # A dropped transaction also drops its spans. The sampling decision happens
      # before any child spans are recorded, so only the transaction itself is
      # extracted as a span (0 spans + 1).
      # https://develop.sentry.dev/sdk/telemetry/client-reports/#span-outcomes
      ClientReport.Sender.record_discarded_events(reason, "span")
    end
  end
end
