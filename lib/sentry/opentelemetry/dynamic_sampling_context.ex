if Sentry.OpenTelemetry.VersionChecker.tracing_compatible?() do
  defmodule Sentry.OpenTelemetry.DynamicSamplingContext do
    @moduledoc false
    # The dynamic sampling context (DSC) a transaction envelope carries in its
    # `trace` header, so that Sentry can extrapolate counts from the client
    # sample rate and sample server-side consistently:
    # https://develop.sentry.dev/sdk/foundations/trace-propagation/dynamic-sampling-context/

    alias Sentry.Config
    alias Sentry.OpenTelemetry.Sampler
    alias Sentry.OpenTelemetry.SpanRecord

    @type t :: %{optional(String.t()) => String.t()}

    @sentry_baggage_prefix "sentry-"

    # The limits of the W3C Baggage specification (https://www.w3.org/TR/baggage/#limits).
    # The header and the context parsed from it are kept in memory for the
    # trace's lifetime, so an untrusted header needs a bound; the limits
    # count every vendor's members, as the specification does.
    @max_baggage_bytes 8192
    @max_baggage_members 64

    @doc """
    The context of the trace this span record heads: the sampler's decision,
    read from the record's tracestate, and this SDK's identity.
    """
    @spec build(SpanRecord.t(), String.t()) :: t()
    def build(%SpanRecord{} = span_record, transaction_name) do
      decision = Sampler.decision(span_record.tracestate)

      %{
        "trace_id" => span_record.trace_id,
        "public_key" => public_key(),
        "sample_rate" => decision.sample_rate,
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
    is ("frozen"): the `sentry-` members, percent-decoded, without their
    properties. `nil` when the baggage carries no context of the
    transaction's trace: its trace ID must be `trace_id`, the trace ID of the
    transaction (it "MUST match the trace id of the submitted transaction
    item", per the specification linked above), compared as the 32 lowercase
    hex digits the SDKs send. This SDK's own propagator sends a baggage of
    only `sentry-org_id` when it heads a trace, which is no context. A
    baggage past the W3C limits (8,192 bytes, 64 members) is none either.
    """
    @spec from_baggage(String.t() | nil, String.t()) :: t() | nil
    def from_baggage(baggage, trace_id) do
      with baggage when is_binary(baggage) <- accept_baggage(baggage) do
        members_context(String.split(baggage, ","), trace_id)
      end
    end

    @doc """
    The baggage header when it is within the W3C size limit, `nil` past it:
    the span processor keeps the header on the stored span records of a
    continued trace until their transaction is sent, so an oversized one is
    dropped before it is stored.
    """
    @spec accept_baggage(String.t() | nil) :: String.t() | nil
    def accept_baggage(baggage)
        when is_binary(baggage) and byte_size(baggage) <= @max_baggage_bytes,
        do: baggage

    def accept_baggage(_oversized_or_nil), do: nil

    defp members_context(members, trace_id) do
      if length(members) <= @max_baggage_members do
        context =
          for member <- members,
              [key, value] <- [String.split(member, "=", parts: 2)],
              @sentry_baggage_prefix <> name <- [String.trim(key)],
              name != "" and String.valid?(name),
              {:ok, decoded} <- [decode(value)],
              into: %{},
              do: {name, decoded}

        if context["trace_id"] == trace_id, do: context
      end
    end

    # The value comes from an untrusted header: one that is no UTF-8 after
    # percent-decoding, or no valid encoding at all (older Elixir raises), is
    # dropped rather than failing the encoding of the whole envelope.
    defp decode(value) do
      decoded = value |> String.split(";", parts: 2) |> hd() |> String.trim() |> URI.decode()
      if String.valid?(decoded), do: {:ok, decoded}, else: :error
    rescue
      ArgumentError -> :error
    end

    defp public_key do
      case Config.dsn() do
        %Sentry.DSN{public_key: public_key} -> public_key
        _no_dsn -> nil
      end
    end
  end
end
