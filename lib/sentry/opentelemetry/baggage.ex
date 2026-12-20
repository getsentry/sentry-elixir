if Sentry.OpenTelemetry.VersionChecker.tracing_compatible?() do
  defmodule Sentry.OpenTelemetry.Baggage do
    @moduledoc false

    @sentry_prefix "sentry-"
    @ctx_key :"sentry-baggage"

    # The limits of the W3C Baggage specification (https://www.w3.org/TR/baggage/#limits),
    # counted over every vendor's entries. A header kept for a trace's
    # lifetime is untrusted input and needs a bound.
    @max_bytes 8192
    @max_entries 64

    @type header() :: String.t()
    @type parsed_float() :: {String.t(), float()}

    @spec put(:otel_ctx.t(), header() | nil | :undefined) :: :otel_ctx.t()
    def put(ctx, header) when is_binary(header) and header != "" do
      :otel_ctx.set_value(ctx, @ctx_key, header)
    end

    def put(ctx, _missing), do: ctx

    @spec get(:otel_ctx.t()) :: header() | nil
    def get(ctx), do: :otel_ctx.get_value(ctx, @ctx_key, nil)

    @spec clear(:otel_ctx.t()) :: :otel_ctx.t()
    def clear(ctx) do
      other_entries =
        ctx
        |> :otel_baggage.get_all()
        |> Map.reject(fn {key, _value} -> String.starts_with?(key, @sentry_prefix) end)

      ctx
      |> :otel_ctx.remove(@ctx_key)
      |> :otel_baggage.clear()
      |> :otel_baggage.set(other_entries)
    end

    @spec org_id(header() | nil | :undefined) :: String.t() | nil
    def org_id(header), do: value(header, "sentry-org_id")

    @spec sample_rate(header() | nil | :undefined) :: parsed_float() | nil
    def sample_rate(header) do
      float(header, "sentry-sample_rate", &(&1 >= 0.0 and &1 <= 1.0))
    end

    @spec sample_rand(header() | nil | :undefined) :: parsed_float() | nil
    def sample_rand(header) do
      float(header, "sentry-sample_rand", &(&1 >= 0.0 and &1 < 1.0))
    end

    @spec within_size_limit(header() | nil) :: header() | nil
    def within_size_limit(header) when is_binary(header) and byte_size(header) <= @max_bytes,
      do: header

    def within_size_limit(_oversized_or_missing), do: nil

    # The sentry- entries, keyed by their names without the prefix, as the W3C
    # Baggage format allows them: whitespace around keys and values,
    # properties after ";", percent-encoded values. An entry whose key or
    # value is no UTF-8 is left out; a header past the W3C limits has none.
    @spec sentry_entries(header() | nil) :: %{String.t() => String.t()}
    def sentry_entries(header) do
      with header when is_binary(header) <- within_size_limit(header),
           entries = entries(header),
           true <- length(entries) <= @max_entries do
        for entry <- entries,
            [key, value] <- [String.split(entry, "=", parts: 2)],
            @sentry_prefix <> name <- [String.trim(key)],
            name != "" and String.valid?(name),
            {:ok, decoded} <- [decode(value)],
            into: %{},
            do: {name, decoded}
      else
        _missing_or_past_limits -> %{}
      end
    end

    @spec with_org_id(header() | nil, String.t() | nil) :: header() | nil
    def with_org_id(header, nil), do: header
    def with_org_id(nil, org_id), do: "sentry-org_id=" <> org_id

    def with_org_id(header, org_id) do
      if org_id(header) == nil do
        case header |> entries() |> Enum.reject(&org_id_entry?/1) |> Enum.join(",") do
          "" -> "sentry-org_id=" <> org_id
          stripped -> stripped <> ",sentry-org_id=" <> org_id
        end
      else
        header
      end
    end

    defp float(header, key, valid?) do
      with value when is_binary(value) <- value(header, key),
           {float, ""} <- Float.parse(value),
           true <- valid?.(float) do
        {value, float}
      else
        _invalid_or_missing -> nil
      end
    end

    defp value(header, key) when is_binary(header) do
      header
      |> entries()
      |> Enum.find_value(fn entry ->
        with [name, value] <- String.split(entry, "=", parts: 2),
             ^key <- String.trim(name),
             {:ok, decoded} when decoded != "" <- decode(value) do
          decoded
        else
          _ -> nil
        end
      end)
    end

    defp value(_header, _key), do: nil

    # An entry's value without its properties, trimmed and percent-decoded
    # (URI.decode/1 keeps a malformed escape as it is), or :error when it is
    # no UTF-8 after decoding, so that the entry is left out rather than
    # failing the encoding of the envelope it ends up in.
    defp decode(value) do
      decoded = value |> String.split(";", parts: 2) |> hd() |> String.trim() |> URI.decode()
      if String.valid?(decoded), do: {:ok, decoded}, else: :error
    end

    # Only used when the header has no readable org ID, so any such entry is
    # an empty or undecodable one.
    defp org_id_entry?(entry) do
      case String.split(entry, "=", parts: 2) do
        [name, _value] -> String.trim(name) == "sentry-org_id"
        _ -> false
      end
    end

    defp entries(header), do: String.split(header, ",")
  end
end
