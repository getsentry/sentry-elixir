defmodule Sentry.DSNTest do
  use ExUnit.Case, async: true

  alias Sentry.DSN

  describe "sentry_saas?/1" do
    test "is true for sentry.io and its subdomains" do
      for host <- ["sentry.io", "o1.ingest.sentry.io", "o1.ingest.de.sentry.io"] do
        assert saas_host?(host), host
      end
    end

    test "is false for other hosts" do
      for host <- [
            "localhost:9000",
            "sentry.example.com",
            "notsentry.io",
            "sentry.io.example.com"
          ] do
        refute saas_host?(host), host
      end
    end
  end

  defp saas_host?(host) do
    {:ok, dsn} = DSN.parse("https://public:secret@#{host}/1")
    DSN.sentry_saas?(dsn)
  end
end
