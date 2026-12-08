if Sentry.OpenTelemetry.VersionChecker.tracing_compatible?() do
  defmodule Sentry.OpenTelemetry.DynamicSamplingContext do
    @moduledoc false
    # The dynamic sampling context (DSC) a transaction envelope carries in its
    # `trace` header, so that Sentry can extrapolate counts from the client
    # sample rate and sample server-side consistently:
    # https://develop.sentry.dev/sdk/foundations/trace-propagation/dynamic-sampling-context/

    alias Sentry.Config
    alias Sentry.OpenTelemetry.Baggage
    alias Sentry.OpenTelemetry.Sampler
    alias Sentry.OpenTelemetry.SpanRecord

    @type t :: %{optional(String.t()) => String.t()}

    @doc """
    The context this service builds for the span record's trace, when it
    heads the trace or continued it without an incoming context: the
    sampler's decision, read from the record's tracestate, and this SDK's
    identity. A continued trace carries the upstream's decision, which the
    sampler inherited; one that came without a rate is reported at `1.0`,
    as the specification asks for an incoming trace without a context.
    """
    @spec build(SpanRecord.t(), String.t()) :: t()
    def build(%SpanRecord{} = span_record, transaction_name) do
      decision = Sampler.decision(span_record.tracestate)

      %{
        "trace_id" => span_record.trace_id,
        "public_key" => public_key(),
        "sample_rate" => sample_rate(decision),
        "sample_rand" => decision.sample_rand,
        "sampled" => decision.sampled,
        "release" => Config.release(),
        "environment" => Config.environment_name(),
        "transaction" => transaction_name,
        "org_id" => Config.effective_org_id()
      }
      |> Map.reject(fn {_key, value} -> is_nil(value) end)
    end

    @doc """
    The context a continued trace arrived with in its `baggage` header, as it
    is ("frozen"): the header's `sentry-` entries, as
    `Baggage.sentry_entries/1` reads them. `nil` when the baggage carries no
    context of the transaction's trace: its trace ID must be `trace_id`, the
    trace ID of the transaction (it "MUST match the trace id of the submitted
    transaction item", per the specification linked above), compared as the
    32 lowercase hex digits the SDKs send. This SDK's own propagator sends a
    baggage of only `sentry-org_id` when it heads a trace, which is no
    context.
    """
    @spec from_baggage(String.t() | nil, String.t()) :: t() | nil
    def from_baggage(baggage, trace_id) do
      case Baggage.sentry_entries(baggage) do
        %{"trace_id" => ^trace_id} = context -> context
        _no_context_of_this_trace -> nil
      end
    end

    # Every decision this SDK makes records its rate, and only sampled spans
    # reach a transaction, so a record without a rate inherited its decision
    # from the upstream's sentry-trace or traceparent sampled flag.
    defp sample_rate(%{sample_rate: nil, sampled: "true"}), do: "1.0"
    defp sample_rate(%{sample_rate: sample_rate}), do: sample_rate

    defp public_key do
      case Config.dsn() do
        %Sentry.DSN{public_key: public_key} -> public_key
        _no_dsn -> nil
      end
    end
  end
end
