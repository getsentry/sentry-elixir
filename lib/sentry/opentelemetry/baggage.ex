if Sentry.OpenTelemetry.VersionChecker.tracing_compatible?() do
  defmodule Sentry.OpenTelemetry.Baggage do
    @moduledoc false

    @sentry_prefix "sentry-"
    @ctx_key :"sentry-baggage"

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

    @spec with_org_id(header() | nil, String.t() | nil) :: header() | nil
    def with_org_id(header, nil), do: header
    def with_org_id(nil, org_id), do: "sentry-org_id=" <> org_id

    def with_org_id(header, org_id) do
      if org_id(header) == nil do
        case header |> entries() |> Enum.reject(&empty_org_id_entry?/1) |> Enum.join(",") do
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
        case String.split(String.trim(entry), "=", parts: 2) do
          [^key, value] ->
            trimmed = String.trim(value)
            if trimmed == "", do: nil, else: trimmed

          _ ->
            nil
        end
      end)
    end

    defp value(_header, _key), do: nil

    defp empty_org_id_entry?(entry) do
      case String.split(String.trim(entry), "=", parts: 2) do
        ["sentry-org_id", value] -> String.trim(value) == ""
        _ -> false
      end
    end

    defp entries(header), do: String.split(header, ",")
  end
end
