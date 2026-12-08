defmodule PhoenixAppWeb.TestConfigController do
  @moduledoc """
  Allows E2E tests to toggle Sentry configuration at runtime.
  Only available when SENTRY_E2E_TEST_MODE=true.
  """

  use PhoenixAppWeb, :controller

  def update(conn, params) do
    if System.get_env("SENTRY_E2E_TEST_MODE") == "true" do
      Enum.each(params, &put_config/1)
      json(conn, %{ok: true})
    else
      send_resp(conn, :not_found, "")
    end
  end

  defp put_config({"strict_trace_continuation", value}) when is_boolean(value) do
    Sentry.put_config(:strict_trace_continuation, value)
  end

  defp put_config({"traces_sample_rate", value}) when value == 0 or value == 1 do
    Sentry.put_config(:traces_sample_rate, value / 1)
  end

  defp put_config({"traces_sampler", "sample_without_parent_decision"}) do
    Sentry.put_config(:traces_sampler, fn context -> is_nil(context.parent_sampled) end)
  end

  defp put_config({"traces_sampler", nil}) do
    Sentry.put_config(:traces_sampler, nil)
  end

  defp put_config(_param), do: :ok
end
