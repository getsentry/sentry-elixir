if Sentry.OpenTelemetry.VersionChecker.tracing_compatible?() do
  defmodule Sentry.OpenTelemetry.Baggage do
    @moduledoc false

    @sentry_prefix "sentry-"

    @spec clear(:otel_ctx.t()) :: :otel_ctx.t()
    def clear(ctx) do
      other_entries =
        ctx
        |> :otel_baggage.get_all()
        |> Map.reject(fn {key, _value} -> String.starts_with?(key, @sentry_prefix) end)

      ctx
      |> :otel_baggage.clear()
      |> :otel_baggage.set(other_entries)
    end
  end
end
