defmodule Sentry.Scrubber.StacktraceScrubberTest.Card do
  @moduledoc false
  defstruct [:card_number, :name, :secret]
end

defmodule Sentry.Scrubber.StacktraceScrubberTest do
  use ExUnit.Case, async: true

  alias Sentry.Scrubber.StacktraceScrubber
  alias Sentry.Scrubber.StacktraceScrubberTest.Card

  describe "scrub_args/1" do
    test "scrubs each arg with Sentry.Scrubber.scrub/1" do
      conn = %Plug.Conn{
        req_headers: [{"authorization", "Bearer secret"}, {"x-keep", "yes"}],
        params: %{"password" => "secret", "name" => "Alice"}
      }

      args = [conn, %{"password" => "another", "ok" => "fine"}, "plain", 42]

      assert [scrubbed_conn, scrubbed_map, "plain", 42] = StacktraceScrubber.scrub_args(args)

      # the conn is scrubbed as a conn
      assert scrubbed_conn.params == %{"password" => "[Filtered]", "name" => "Alice"}
      assert scrubbed_conn.req_headers == [{"x-keep", "yes"}]

      # a plain map is key-scrubbed
      assert scrubbed_map == %{"password" => "[Filtered]", "ok" => "fine"}
    end

    test "scrubs a non-Plug.Conn struct's fields but keeps its type" do
      args = [%Card{card_number: "4242424242424242", name: "Alice", secret: "top-secret"}]

      assert [scrubbed] = StacktraceScrubber.scrub_args(args)

      # The struct keeps its type (so it inspects as %Card{...} in the frame var,
      # not a bare map)...
      assert is_struct(scrubbed, Card)
      # ...while its fields are scrubbed by value (credit-card heuristic) and by
      # name (the atom key :secret matches the sensitive-key list).
      assert scrubbed.card_number == "[Filtered]"
      assert scrubbed.secret == "[Filtered]"
      assert scrubbed.name == "Alice"
    end

    test "keeps the type of a struct inside a map" do
      credential = %Sentry.Credential{name: "billing", value: "FAKE-1234-ABCD"}

      assert StacktraceScrubber.scrub_args([%{credential: credential}]) == [
               %{credential: credential}
             ]
    end

    test "keeps the type of a struct inside another struct" do
      credential = %Sentry.Credential{
        name: %Sentry.Credential{name: "billing", value: "FAKE-1234-ABCD"}
      }

      assert StacktraceScrubber.scrub_args([credential]) == [credential]
    end

    test "still filters the fields of a nested struct" do
      assert StacktraceScrubber.scrub_args([
               %{card: %Card{card_number: "4242424242424242", secret: "top-secret"}}
             ]) == [%{card: %Card{card_number: "[Filtered]", secret: "[Filtered]"}}]
    end

    test "scrubs the contents of a list arg" do
      assert StacktraceScrubber.scrub_args([[%{password: "secret"}]]) == [
               [%{password: "[Filtered]"}]
             ]
    end

    test "redacts sensitive values in a keyword list arg" do
      assert StacktraceScrubber.scrub_args([[password: "hunter2", username: "app"]]) == [
               [password: "[Filtered]", username: "app"]
             ]
    end

    test "redacts sensitive values in a nested keyword list" do
      assert StacktraceScrubber.scrub_args([[opts: [password: "hunter2"]]]) == [
               [opts: [password: "[Filtered]"]]
             ]
    end

    test "leaves pairs alone outside a keyword list" do
      # The argument list itself is not a keyword list.
      args = [{:password, "a"}, {:token, "b"}]
      assert StacktraceScrubber.scrub_args(args) == args

      args = [
        {{:password, "a"}, {:token, "b"}},
        [{:password, "a"}, :other],
        [:other, {:password, "a"}],
        [{{:password, 1}, "a"}]
      ]

      assert StacktraceScrubber.scrub_args(args) == args
    end

    test "scrubs the contents of a tuple arg" do
      assert StacktraceScrubber.scrub_args([{:ok, %{password: "hunter2"}}]) == [
               {:ok, %{password: "[Filtered]"}}
             ]
    end

    test "redacts a credit-card-like string arg" do
      assert StacktraceScrubber.scrub_args(["4242424242424242"]) == ["[Filtered]"]
    end

    test "scrubs an improper list without crashing" do
      assert StacktraceScrubber.scrub_args([[%{password: "secret"} | "tail"]]) == [
               [%{password: "[Filtered]"} | "tail"]
             ]
    end

    test "scrubs a Plug.Conn nested inside an arg" do
      assert [%{conn: %Plug.Conn{params: %{"password" => "[Filtered]"}}}] =
               StacktraceScrubber.scrub_args([
                 %{conn: %Plug.Conn{params: %{"password" => "secret"}}}
               ])
    end

    test "scrubs each arg independently, with no conn/params mirroring" do
      # A registered body_scrubber only governs the conn's params field; the standalone
      # params arg is scrubbed independently with the default keys (no mirror).
      Sentry.Scrubber.put_conn_scrubber(body_scrubber: fn _conn -> %{"marker" => "scrubbed"} end)

      conn = %Plug.Conn{params: %{"password" => "secret", "ssn" => "123-45-6789"}}
      args = [conn, conn.params]

      assert [scrubbed_conn, scrubbed_params] = StacktraceScrubber.scrub_args(args)

      # conn's params field goes through the registered body_scrubber
      assert scrubbed_conn.params == %{"marker" => "scrubbed"}

      # the standalone params arg is scrubbed independently (default keys only): the
      # "password" value is redacted, but "ssn" (not a default key) is left intact —
      # proving the conn's scrubbed params are NOT mirrored onto it.
      assert scrubbed_params == %{"password" => "[Filtered]", "ssn" => "123-45-6789"}
    end
  end

  describe "scrub/2" do
    test "scrubs an exception's :args with the default per-arg scrubber" do
      conn = %Plug.Conn{params: %{"password" => "secret", "name" => "Alice"}}
      exception = %FunctionClauseError{module: Foo, function: :bar, arity: 2, args: [conn, "x"]}

      assert %FunctionClauseError{args: [scrubbed_conn, "x"]} =
               StacktraceScrubber.scrub(exception)

      assert scrubbed_conn.params == %{"password" => "[Filtered]", "name" => "Alice"}
    end

    test "applies a custom args_scrubber callback to the exception's args" do
      exception = %FunctionClauseError{module: Foo, function: :bar, arity: 2, args: [1, 2, 3]}

      assert %FunctionClauseError{args: [2, 4, 6]} =
               StacktraceScrubber.scrub(exception, fn args -> Enum.map(args, &(&1 * 2)) end)
    end

    test "leaves an exception without a list :args field unchanged" do
      exception = %RuntimeError{message: "boom"}

      assert StacktraceScrubber.scrub(exception) == exception
    end
  end
end
