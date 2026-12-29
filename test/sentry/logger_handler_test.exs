defmodule Sentry.LoggerHandlerTest do
  use Sentry.Case, async: false

  import Sentry.TestHelpers

  alias Sentry.TestGenServer

  require Logger

  @moduletag :capture_log

  defmodule PlugWithoutCapture do
    use Plug.Router

    plug :match
    plug :dispatch

    match "/error_route" do
      _ = conn
      raise RuntimeError, "Error"
    end
  end

  # This test is problematic on Elixir 1.14 and lower because of issues with logs
  # spilling due to a race condition that was fixed in 1.15+.
  if Version.match?(System.version(), "< 1.15.4") do
    @moduletag :skip
  end

  setup :register_before_send
  setup :add_handler

  setup do
    on_exit(fn ->
      for %{id: id, module: module} <- :logger.get_handler_config(),
          function_exported?(module, :filesync, 1) do
        try do
          module.filesync(id)
        catch
          _, _ -> :ok
        end
      end
    end)
  end

  test "skips logs from a lower level than the configured one", %{handler_name: handler_name} do
    # Default level is :error, so this doesn't get reported.
    Logger.warning("Warning message")

    # Change the level to :info and make sure that :debug messages are not reported.
    assert :ok = :logger.update_handler_config(handler_name, :capture_level, :info)

    on_exit(fn ->
      :logger.update_handler_config(handler_name, :capture_level, :error)
    end)

    Logger.debug("Debug message")
  end

  @tag handler_config: %{
         level: :warning,
         excluded_domains: [:test_domain],
         metadata: [:request_id]
       }
  test "accepts legacy capture option names", %{handler_name: handler_name} do
    assert {:ok, %{config: config}} = :logger.get_handler_config(handler_name)
    assert config.capture_level == :warning
    assert config.capture_excluded_domains == [:test_domain]
    assert config.capture_metadata == [:request_id]
  end

  test "a logged raised exception is reported", %{sender_ref: ref} do
    Task.start(fn ->
      raise "Unique Error"
    end)

    assert_receive {^ref, event}
    assert [exception] = event.exception
    assert exception.type == "RuntimeError"
    assert exception.value == "Unique Error"
  end

  test "retrieves context from :callers", %{sender_ref: ref} do
    Sentry.Context.set_extra_context(%{day_of_week: "Friday"})
    Sentry.Context.set_user_context(%{user_id: 3})

    {:ok, _task_pid} = Task.start(fn -> raise "oops" end)

    assert_receive {^ref, event}, 5000

    assert event.user.user_id == 3
    assert event.extra.day_of_week == "Friday"
    assert [exception] = event.exception
    assert exception.type == "RuntimeError"
    assert exception.value == "oops"
  end

  dictionary_key_supported? =
    try do
      :erlang.process_info(self(), {:dictionary, :some_key})
      true
    rescue
      ArgumentError -> false
    end

  if not dictionary_key_supported?, do: @tag(:skip)

  test "retrieves context from :callers without copying the caller's whole process dictionary",
       %{sender_ref: ref} do
    Sentry.Context.set_extra_context(%{day_of_week: "Friday"})

    # Each level shares its two children, so the term is 66 words on the heap
    # and ~100 MB once copied flat.
    shared_term = Enum.reduce(1..22, :leaf, fn _level, acc -> {acc, acc} end)
    Process.put(:large_shared_term, shared_term)

    {:ok, _task_pid} =
      Task.start(fn ->
        Process.flag(:max_heap_size, %{size: 2_000_000, kill: true, error_logger: false})
        raise "oops"
      end)

    assert_receive {^ref, event}, 5000
    assert event.extra.day_of_week == "Friday"
  end

  describe "with Plug" do
    if System.otp_release() < "26", do: @describetag(:skip)

    @tag handler_config: %{capture_excluded_domains: []}
    test "captures errors from spawn/0 in Plug app", %{sender_ref: ref} do
      :get
      |> Plug.Test.conn("/spawn_error_route")
      |> Plug.run([{Sentry.ExamplePlugApplication, []}])

      assert_receive {^ref, event}

      assert [stacktrace_frame] = hd(event.exception).stacktrace.frames
      assert stacktrace_frame.filename == "test/support/example_plug_application.ex"
    end

    test "TODO", %{sender_ref: ref} do
      start_supervised!(Sentry.ExamplePlugApplication, restart: :temporary)

      Finch.build(:get, "http://127.0.0.1:8003/error_route", [], "", [])
      |> Finch.request(Sentry.FinchClient)

      assert_receive {^ref, event}, 1000
      assert event.original_exception == %RuntimeError{message: "Error"}
    end

    @tag handler_config: %{capture_excluded_domains: []}
    test "sends two errors when a Plug process crashes if cowboy domain is not excluded",
         %{sender_ref: ref} do
      start_supervised!(Sentry.ExamplePlugApplication, restart: :temporary)

      Finch.build(:get, "http://127.0.0.1:8003/error_route", [], "", [])
      |> Finch.request(Sentry.FinchClient)

      assert_receive {^ref, event}, 1000
      assert event.original_exception == %RuntimeError{message: "Error"}

      assert_receive {^ref, second_event}, 1000
      assert second_event.original_exception == %RuntimeError{message: "Error"}
    end

    @tag handler_config: %{capture_excluded_domains: []}
    test "sends two errors when a Plug process crashes if PlugCapture is used and :bandit not excluded",
         %{sender_ref: ref} do
      start_supervised!({Sentry.ExamplePlugApplication, server: :bandit}, restart: :temporary)

      Finch.build(:get, "http://127.0.0.1:8003/error_route", [], "", [])
      |> Finch.request(Sentry.FinchClient)

      assert_receive {^ref, _event}, 1000
      assert_receive {^ref, _event}, 1000
    end
  end

  describe "with Bandit" do
    test "reports a Plug crash once when PlugCapture is not used", %{sender_ref: ref} do
      start_supervised!({Bandit, plug: PlugWithoutCapture, port: 8003}, restart: :temporary)

      Finch.build(:get, "http://127.0.0.1:8003/error_route", [], "", [])
      |> Finch.request(Sentry.FinchClient)

      assert_receive {^ref, event}, 1000
      assert event.original_exception == %RuntimeError{message: "Error"}

      refute_receive {^ref, _event}, 100
    end
  end

  describe "with capture_log_messages: false" do
    @tag handler_config: %{capture_log_messages: false}
    test "doesn't send error messages by default", %{sender_ref: ref} do
      Logger.error("Testing error")

      refute_receive {^ref, _event}, 100
    end

    @tag handler_config: %{capture_log_messages: false}
    test "doesn't send structured logs keyword", %{sender_ref: ref} do
      Logger.error(foo: "bar")

      refute_receive {^ref, _event}, 100
    end

    @tag handler_config: %{capture_log_messages: false}
    test "doesn't send structured logs map", %{sender_ref: ref} do
      Logger.error(%{foo: "bar"})

      refute_receive {^ref, _event}, 100
    end

    @tag handler_config: %{capture_log_messages: false}
    test "still captures crashes", %{sender_ref: ref} do
      pid = start_supervised!(TestGenServer, restart: :temporary)
      run_and_catch_exit(pid, fn -> Keyword.fetch!([], :foo) end)

      assert_receive {^ref, event}
      assert %KeyError{} = event.original_exception
      assert [exception] = event.exception
      assert exception.type == "KeyError"
      assert exception.value =~ ~r"key :foo not found in:\s+\[\]"
      assert Enum.find(exception.stacktrace.frames, &(&1.function =~ "Keyword.fetch!/2"))
    end
  end

  describe "with capture_log_messages: true" do
    @tag handler_config: %{capture_log_messages: true}
    test "sends error messages by default", %{sender_ref: ref} do
      Logger.error("Testing error")
      Logger.info("Testing info")

      assert_receive {^ref, event}
      assert event.message.formatted == "Testing error"

      refute_receive {^ref, _event}, 100
    end

    @tag handler_config: %{capture_log_messages: true}
    test "formats non-ASCII binary format strings", %{sender_ref: ref, handler_name: handler_name} do
      :logger.error("café request failed: ~p", [:timeout])

      assert_receive {^ref, event}
      assert event.message.formatted == "café request failed: timeout"

      :logger.error(~c"café request failed: ~p", [:timeout])

      assert_receive {^ref, charlist_event}
      assert charlist_event.message.formatted == "café request failed: timeout"

      # :logger turns an atom format into a charlist before handlers see it.
      # io:format() still allows an atom, so deliver that shape directly.
      {:ok, handler_config} = :logger.get_handler_config(handler_name)

      :ok =
        Sentry.LoggerHandler.log(
          %{
            level: :error,
            msg: {:hello, []},
            meta: %{time: System.system_time(:microsecond)}
          },
          handler_config
        )

      assert_receive {^ref, atom_event}
      assert atom_event.message.formatted == "hello"

      :logger.error(<<0xE9, " request failed: ~p">>, [:timeout])

      assert_receive {^ref, latin1_event}
      assert latin1_event.message.formatted == "é request failed: timeout"
    end

    @tag handler_config: %{capture_log_messages: true}
    test "support structured logs keyword", %{sender_ref: ref} do
      Logger.error(foo: "bar")

      assert_receive {^ref, event}
      assert event.message.formatted == "[foo: \"bar\"]"

      refute_receive {^ref, _event}, 100
    end

    @tag handler_config: %{capture_log_messages: true}
    test "support structured logs map", %{sender_ref: ref} do
      Logger.error(%{foo: "bar"})

      assert_receive {^ref, event}
      assert event.message.formatted == "%{foo: \"bar\"}"

      refute_receive {^ref, _event}, 100
    end

    defmodule Foo do
      defstruct [:bar]
    end

    @tag handler_config: %{capture_log_messages: true}
    test "support structured logs struct", %{sender_ref: ref} do
      Logger.error(%Foo{})

      assert_receive {^ref, event}
      assert event.message.formatted == "%Sentry.LoggerHandlerTest.Foo{bar: nil}"

      refute_receive {^ref, _event}, 100
    end

    @tag handler_config: %{capture_log_messages: true, capture_level: :warning}
    test "respects the configured :capture_level", %{sender_ref: ref} do
      Logger.log(:warning, "Testing warning")
      Logger.log(:info, "Testing info")

      assert_receive {^ref, event}

      assert event.message.formatted == "Testing warning"
      assert event.level == :warning

      refute_received {^ref, _event}
    end

    @tag handler_config: %{capture_log_messages: true}
    test "handles malformed :callers metadata", %{sender_ref: ref} do
      dead_pid = spawn(fn -> :ok end)

      Logger.error("Error", callers: [dead_pid, nil])

      assert_receive {^ref, event}
      assert event.message.formatted == "Error"
    end

    @tag handler_config: %{capture_log_messages: true, capture_excluded_domains: [:test_domain]}
    test "ignores log messages with excluded domains", %{sender_ref: ref} do
      Logger.error("no domain")
      Logger.error("test_domain", domain: [:test_domain])

      assert_receive {^ref, event}
      assert event.message.formatted == "no domain"
    end

    @tag handler_config: %{capture_log_messages: true}
    test "ignores log messages that are logged by Sentry itself", %{sender_ref: ref} do
      Logger.error("Sentry had an error", domain: [:sentry])
      refute_received {^ref, _event}
    end
  end

  describe "with logger metadata as tags" do
    @tag handler_config: %{capture_log_messages: true, tags_from_metadata: [:string, :number]}
    test "includes configured Logger metadata as tags, but only if strings", %{sender_ref: ref} do
      Logger.metadata(string: "value", number: 42, other: "ignored")
      Logger.error("Testing error")

      assert_receive {^ref, event}
      assert event.tags == %{string: "value"}
    end

    @tag handler_config: %{capture_log_messages: true, tags_from_metadata: []}
    test "does not include Logger metadata as tags when disabled",
         %{sender_ref: ref} do
      Logger.error("Testing error", string: "value", number: 42)

      assert_receive {^ref, event}
      assert event.tags == %{}
    end

    @tag handler_config: %{capture_log_messages: true, tags_from_metadata: [:string, :number]}
    test "merges configured tags with explicitly set tags", %{sender_ref: ref} do
      Logger.metadata(string: "value", number: 42)
      Logger.error("Testing error", sentry: [tags: %{explicit: "tag", number: 44}])

      assert_receive {^ref, event}
      assert event.tags == %{string: "value", number: 44, explicit: "tag"}
    end
  end

  describe "with a crashing GenServer" do
    setup do
      %{test_genserver: start_supervised!(TestGenServer, restart: :temporary)}
    end

    test "a GenServer raising an error is reported",
         %{sender_ref: ref, test_genserver: test_genserver} do
      run_and_catch_exit(test_genserver, fn -> Keyword.fetch!([], :foo) end)

      assert_receive {^ref, event}
      assert %KeyError{} = event.original_exception
      assert [exception] = event.exception
      assert exception.type == "KeyError"
      assert exception.value =~ ~r"key :foo not found in:\s+\[\]"
      assert Enum.find(exception.stacktrace.frames, &(&1.function =~ "Keyword.fetch!/2"))
    end

    test "a GenServer throw is reported", %{sender_ref: ref, test_genserver: test_genserver} do
      run_and_catch_exit(test_genserver, fn ->
        throw(:testing_throw)
      end)

      assert_receive {^ref, event}
      assert event.message.formatted =~ "** (stop) bad return value: :testing_throw"
    end

    test "abnormal GenServer exit is reported", %{sender_ref: ref, test_genserver: test_genserver} do
      run_and_catch_exit(test_genserver, fn ->
        {:stop, :bad_exit, :no_state}
      end)

      assert_receive {^ref, event}

      assert event.message.message == "GenServer %s terminating: ** (stop) :bad_exit"
      assert event.message.params == [inspect(test_genserver)]

      if System.otp_release() >= "26" do
        assert [] = event.exception
        assert [thread] = event.threads
        assert thread.stacktrace.frames == nil
        assert event.extra.genserver_state == ":no_state"
        assert event.extra.last_message =~ ~r/^\{:run, .*/
        assert event.extra.pid_which_sent_last_message == inspect(self())
        assert event.extra.genserver_state == ":no_state"
        assert event.extra.crash_reason == ":bad_exit"
      end
    end

    test "an exit while calling another GenServer is reported nicely",
         %{sender_ref: ref, test_genserver: test_genserver} do
      # Get a PID and make sure it's done before using it.
      {pid, monitor_ref} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^monitor_ref, _, _, _}

      run_and_catch_exit(test_genserver, fn ->
        GenServer.call(pid, :ping)
      end)

      assert_receive {^ref, event}

      assert event.exception == []
      assert event.extra.domain == [:otp]
      assert event.extra.logger_level == :error
      assert event.extra.logger_metadata == %{}
      assert event.extra.crash_reason =~ "{:noproc, {GenServer, :call"
      assert event.fingerprint == ["noproc", "genserver_call", ":ping"]

      assert event.message.formatted == """
             exited in: GenServer.call(#{inspect(pid)}, :ping, 5000)
                 ** (EXIT) no process: the process is not alive or there's no process currently \
             associated with the given name, possibly because its application isn't started\
             """

      assert [%{stacktrace: stacktrace}] = event.threads
      assert Enum.find(stacktrace.frames, &(&1.function == "GenServer.call/3"))
    end

    test "GenServer.call arguments are scrubbed",
         %{sender_ref: ref, test_genserver: test_genserver} do
      run_and_catch_exit(test_genserver, fn ->
        GenServer.call(:not_running, %{password: "hunter2"})
      end)

      assert_receive {^ref, event}

      assert %Sentry.Event{
               fingerprint: ["noproc", "genserver_call", ~s|%{password: "[Filtered]"}|],
               extra: %{
                 crash_reason:
                   ~s|{:noproc, {GenServer, :call, [:not_running, %{password: "[Filtered]"}, 5000]}}|
               },
               message: %{
                 formatted: """
                 exited in: GenServer.call(:not_running, %{password: "[Filtered]"}, 5000)
                     ** (EXIT) no process: the process is not alive or there's no process currently \
                 associated with the given name, possibly because its application isn't started\
                 """
               }
             } = event

      refute inspect(event, limit: :infinity, printable_limit: :infinity) =~ "hunter2"
    end

    test "a timeout while calling another GenServer is reported nicely",
         %{sender_ref: ref, test_genserver: test_genserver} do
      {:ok, agent} = Agent.start_link(fn -> nil end)

      run_and_catch_exit(test_genserver, fn ->
        Agent.get(agent, fn state -> Process.sleep(100) && state end, 0)
      end)

      assert_receive {^ref, event}

      assert event.exception == []
      assert event.extra.domain == [:otp]
      assert event.extra.logger_level == :error
      assert event.extra.logger_metadata == %{}
      assert event.extra.crash_reason =~ "{:timeout, {GenServer, :call"
      assert ["timeout", "genserver_call", "{:get" <> _] = event.fingerprint

      assert event.message.formatted =~ "exited in: GenServer.call(#{inspect(agent)}, {:get, "

      assert [%{stacktrace: stacktrace}] = event.threads
      assert Enum.find(stacktrace.frames, &(&1.function == "GenServer.call/3"))
    end

    @tag handler_config: %{capture_metadata: [:string, :number, :map, :list, :chardata]}
    test "includes Logger metadata for keys configured to be included",
         %{sender_ref: ref, test_genserver: test_genserver} do
      run_and_catch_exit(test_genserver, fn ->
        Logger.metadata(
          string: "string",
          number: 43,
          map: %{a: "b"},
          list: [1, 2, 3],
          chardata: ["π's unicode is", ?\s, [?π]]
        )

        invalid_function()
      end)

      assert_receive {^ref, event}
      assert event.extra.logger_metadata.string == "string"
      assert event.extra.logger_metadata.map == %{a: "b"}
      assert event.extra.logger_metadata.list == [1, 2, 3]
      assert event.extra.logger_metadata.number == 43
      assert event.extra.logger_metadata.chardata == "π's unicode is π"
    end

    @tag handler_config: %{capture_metadata: []}
    test "does not include Logger metadata when disabled",
         %{sender_ref: ref, test_genserver: test_genserver} do
      run_and_catch_exit(test_genserver, fn ->
        Logger.metadata(
          string: "string",
          number: 43,
          map: %{a: "b"},
          list: [1, 2, 3]
        )

        invalid_function()
      end)

      assert_receive {^ref, event}
      assert event.extra.logger_metadata == %{}
    end

    @tag handler_config: %{capture_metadata: :all}
    test "supports :all for Logger metadata", %{sender_ref: ref, test_genserver: test_genserver} do
      run_and_catch_exit(test_genserver, fn ->
        Logger.metadata(my_string: "some string")
        invalid_function()
      end)

      assert_receive {^ref, event}

      assert event.extra.logger_metadata.my_string == "some string"
      assert event.extra.logger_metadata.domain == [:otp]
      assert is_integer(event.extra.logger_metadata.time)
      assert is_pid(event.extra.logger_metadata.pid)

      if System.otp_release() >= "26" do
        assert {%FunctionClauseError{}, _stacktrace} = event.extra.logger_metadata.crash_reason
      end

      # Make sure that all this stuff is serializable.
      assert Sentry.Client.render_event(event).extra.logger_metadata.pid =~ "#PID<"
    end

    test "bad function call causing GenServer crash is reported",
         %{sender_ref: ref, test_genserver: test_genserver} do
      run_and_catch_exit(test_genserver, fn ->
        Sentry.Context.add_breadcrumb(%{message: "test"})
        invalid_function()
      end)

      assert_receive {^ref, event}

      assert [%{message: "test"}] = event.breadcrumbs

      assert [exception] = event.exception

      assert exception.type == "FunctionClauseError"

      assert %{
               in_app: false,
               module: NaiveDateTime,
               context_line: nil,
               pre_context: [],
               post_context: []
             } = List.last(exception.stacktrace.frames)
    end

    test "GenServer timeout is reported", %{sender_ref: ref, test_genserver: test_genserver} do
      Task.start(fn ->
        TestGenServer.run(test_genserver, fn -> Process.sleep(:infinity) end, _timeout = 0)
      end)

      assert_receive {^ref, event}

      assert [] = event.exception
      assert [thread] = event.threads

      assert event.message.formatted =~ "exited in: GenServer.call("
      assert event.message.formatted =~ "** (EXIT) time out"
      assert length(thread.stacktrace.frames) > 0
    end

    test "reports crashes on c:GenServer.init/1", %{sender_ref: ref} do
      enable_sasl_reports()

      defmodule CrashingGenServerInInit do
        use GenServer
        def init(_args), do: raise("oops")
      end

      assert {:error, _reason_and_stacktrace} = GenServer.start(CrashingGenServerInInit, :no_arg)

      assert_receive {^ref, event}

      assert [exception] = event.exception
      assert exception.type == "RuntimeError"
      assert exception.value == "oops"
    end
  end

  describe "with a crashing :gen_statem" do
    defmodule TestGenStagem do
      @behaviour :gen_statem

      def child_spec(_opts) do
        %{id: __MODULE__, start: {:gen_statem, :start, [__MODULE__, :no_arg, _opts = []]}}
      end

      def run(pid, fun), do: :gen_statem.call(pid, {:run, fun})

      ## Callbacks
      def callback_mode, do: :state_functions
      def init(_arg), do: {:ok, :main_state, %{}}
      def main_state({:call, _from}, {:run, fun}, _data), do: fun.()
    end

    test "needs handle_sasl_reports: true to report crashes", %{sender_ref: ref} do
      enable_sasl_reports()

      pid = start_supervised!(TestGenStagem, restart: :temporary)

      catch_exit(TestGenStagem.run(pid, fn -> raise "oops" end))

      assert_receive {^ref, event}
      assert [exception] = event.exception
      assert exception.type == "RuntimeError"
      assert exception.value == "oops"
    end
  end

  describe "with a Ranch listener error" do
    # The stacktrace mimics a Phoenix socket serializer raising while decoding a
    # malformed WebSocket frame, which is the real-world shape this handling targets.
    @ranch_stacktrace [
      {Phoenix.Socket.V2.JSONSerializer, :decode_text, 1,
       [file: ~c"lib/phoenix/socket/serializers/v2_json_serializer.ex", line: 113]},
      {Phoenix.Socket, :__in__, 2, [file: ~c"lib/phoenix/socket.ex", line: 521]},
      {:cowboy_websocket, :handler_call, 6, [file: ~c"src/cowboy_websocket.erl", line: 0]},
      {:proc_lib, :wake_up, 3, [file: ~c"proc_lib.erl", line: 0]}
    ]

    test "with a 4-element args list reports a structured exception (arity robustness)",
         %{sender_ref: ref} do
      # Only 4 elements (e.g. a :cowboy_clear crash), so the old fixed 5-arity clause
      # would have missed this and produced a plain message event.
      log_ranch_error([
        MyApp.Endpoint.HTTP,
        :cowboy_clear,
        self(),
        {{%RuntimeError{message: "malformed frame"}, @ranch_stacktrace},
         {:cowboy_handler, :execute, 2}}
      ])

      assert_receive {^ref, event}
      assert [exception] = event.exception
      assert exception.type == "RuntimeError"
      assert exception.value == "malformed frame"

      assert Enum.find(
               exception.stacktrace.frames,
               &(&1.function == "Phoenix.Socket.V2.JSONSerializer.decode_text/1")
             )

      # The trailing Cowboy context is preserved as extra metadata.
      assert event.extra.ranch_extra == inspect({:cowboy_handler, :execute, 2})
    end

    test "with a bare {exception, stacktrace} reason reports a structured exception",
         %{sender_ref: ref} do
      log_ranch_error([
        MyApp.Endpoint.HTTP,
        :cowboy_clear,
        self(),
        :some_stream,
        {%RuntimeError{message: "malformed frame"}, @ranch_stacktrace}
      ])

      assert_receive {^ref, event}
      assert [exception] = event.exception
      assert exception.type == "RuntimeError"
      assert exception.value == "malformed frame"

      assert Enum.find(
               exception.stacktrace.frames,
               &(&1.function == "Phoenix.Socket.V2.JSONSerializer.decode_text/1")
             )

      # No trailing Cowboy context in this shape, so no ranch_extra is added.
      refute Map.has_key?(event.extra, :ranch_extra)
    end

    test "with a non-exception {{:badmatch, term}, stacktrace} reason reports a message " <>
           "event that still carries the stacktrace",
         %{sender_ref: ref} do
      reason =
        {{:badmatch, %{"text" => "irrelevant", "type" => "contextual_update"}}, @ranch_stacktrace}

      log_ranch_error([MyApp.Endpoint.HTTP, :cowboy_clear, self(), reason])

      assert_receive {^ref, event}

      assert event.exception == []
      assert event.message.formatted =~ "Ranch listener error:"

      assert [%{stacktrace: stacktrace}] = event.threads

      assert Enum.find(
               stacktrace.frames,
               &(&1.function == "Phoenix.Socket.V2.JSONSerializer.decode_text/1")
             )
    end

    defp log_ranch_error(args) do
      :logger.error(%{
        format:
          ~c"Ranch listener ~p had connection process started with ~p:~p/4 exit with reason: ~p",
        args: args
      })
    end
  end

  describe "rate limiting" do
    @tag handler_config: %{
           rate_limiting: [max_events: 2, interval: 150],
           capture_log_messages: true
         }
    test "limits logged messages", %{sender_ref: ref} do
      Logger.error("First")
      assert_receive {^ref, %{message: %{formatted: "First"}}}

      Logger.error("Second")
      assert_receive {^ref, %{message: %{formatted: "Second"}}}

      Logger.error("Third")
      refute_receive {^ref, _event}, 100

      Process.sleep(150)
      Logger.error("Fourth")
      assert_receive {^ref, %{message: %{formatted: "Fourth"}}}
    end

    @tag handler_config: %{capture_log_messages: true}
    test "without rate limiting, doens't rate limit", %{sender_ref: ref} do
      for index <- 1..10 do
        message = "Message #{index}"
        Logger.error(message)
        assert_receive {^ref, %{message: %{formatted: ^message}}}
      end
    end

    @tag handler_config: %{
           rate_limiting: [max_events: 2, interval: 150],
           capture_log_messages: true
         }
    test "works with changing config to disable rate limiting",
         %{sender_ref: ref, handler_name: handler_name} do
      assert {:ok, %{config: config}} = :logger.get_handler_config(handler_name)

      :ok =
        :logger.update_handler_config(handler_name, :config, put_in(config.rate_limiting, nil))

      for index <- 1..10 do
        message = "Message #{index}"
        Logger.error(message)
        assert_receive {^ref, %{message: %{formatted: ^message}}}
      end
    end

    @tag handler_config: %{capture_log_messages: true}
    test "works with changing config to enable rate limiting",
         %{sender_ref: ref, handler_name: handler_name} do
      for index <- 1..10 do
        message = "Message #{index}"
        Logger.error(message)
        assert_receive {^ref, %{message: %{formatted: ^message}}}
      end

      assert {:ok, %{config: config}} = :logger.get_handler_config(handler_name)

      :ok =
        :logger.update_handler_config(
          handler_name,
          :config,
          put_in(config.rate_limiting, max_events: 1, interval: 100)
        )

      Logger.error("RL1")
      assert_receive {^ref, %{message: %{formatted: "RL1"}}}

      Logger.error("RL2")
      refute_receive {^ref, _event}, 100
    end

    @tag handler_config: %{
           rate_limiting: [max_events: 2, interval: 100],
           capture_log_messages: true
         }
    test "works with changing config to update rate limiting",
         %{sender_ref: ref, handler_name: handler_name} do
      assert {:ok, %{config: config}} = :logger.get_handler_config(handler_name)

      :ok =
        :logger.update_handler_config(
          handler_name,
          :config,
          put_in(config.rate_limiting, max_events: 1, interval: 100)
        )

      Logger.error("RL1")
      assert_receive {^ref, %{message: %{formatted: "RL1"}}}

      Logger.error("RL2")
      refute_receive {^ref, _event}, 100
    end

    @tag handler_config: %{
           rate_limiting: [max_events: 2, interval: 100],
           capture_log_messages: true
         }
    test "works with changing config but without changing rate limiting",
         %{sender_ref: ref, handler_name: handler_name} do
      assert {:ok, %{config: config}} = :logger.get_handler_config(handler_name)

      :ok =
        :logger.update_handler_config(
          handler_name,
          :config,
          put_in(config.rate_limiting, max_events: 2, interval: 100)
        )

      Logger.error("RL1")
      assert_receive {^ref, %{message: %{formatted: "RL1"}}}

      Logger.error("RL2")
      assert_receive {^ref, %{message: %{formatted: "RL2"}}}

      Logger.error("RL3")
      refute_receive {^ref, _event}, 100
    end
  end

  describe "discard threshold" do
    @tag handler_config: %{
           discard_threshold: 2,
           sync_threshold: nil,
           capture_log_messages: true
         },
         send_request: true
    test "discards logged messages", %{sender_ref: ref} do
      put_test_config(telemetry_processor_categories: [:check_in, :transaction, :log])
      register_delay()

      Logger.error("First")
      Logger.error("Second")
      Logger.error("Third")
      assert_receive {^ref, %{message: %{formatted: "First"}}}
      assert_receive {^ref, %{message: %{formatted: "Second"}}}
      refute_receive {^ref, _event}, 100
    end
  end

  @tag handler_config: %{
         sync_threshold: 2
       }
  test "cannot set discard_threshold and sync_threshold", %{handler_name: handler_name} do
    assert {:ok, %{config: config}} = :logger.get_handler_config(handler_name)

    assert {:error,
            {:callback_crashed,
             {:error,
              %ArgumentError{
                message:
                  ":sync_threshold and :discard_threshold cannot be used together, one of them must be nil"
              }, _}}} =
             :logger.update_handler_config(
               handler_name,
               :config,
               Map.put(config, :discard_threshold, 1)
             )
  end

  defp register_delay do
    %{bypass: bypass} =
      setup_bypass(dedup_events: false, finch_request_opts: [receive_timeout: 500])

    Bypass.expect(bypass, "POST", "/api/1/envelope/", fn conn ->
      Process.sleep(150)
      Plug.Conn.resp(conn, 200, ~s<{"id": "340"}>)
    end)
  end

  defp register_before_send(context) do
    pid = self()
    ref = make_ref()

    put_test_config(
      before_send: fn event ->
        send(pid, {ref, event})

        if Map.get(context, :send_request, false) do
          event
        else
          false
        end
      end,
      dsn: "http://public:secret@localhost:9392/1"
    )

    %{sender_ref: ref}
  end

  defp add_handler(context) do
    # Use a unique handler name per test for proper isolation. This ensures
    # that events from one test's cleanup cannot be captured by another test's
    # handler, since each test has its own dedicated handler.
    handler_name = :"sentry_handler_#{System.unique_integer([:positive])}"

    handler_config =
      case Map.fetch(context, :handler_config) do
        {:ok, config} -> %{config: config}
        :error -> %{}
      end

    assert :ok = :logger.add_handler(handler_name, Sentry.LoggerHandler, handler_config)

    on_exit(fn ->
      _ = :logger.remove_handler(handler_name)
    end)

    %{handler_name: handler_name}
  end

  defp run_and_catch_exit(test_genserver_pid, fun) do
    catch_exit(TestGenServer.run(test_genserver_pid, fun))
  end

  defp invalid_function do
    # This needs to be dynamic in order to not warn with Elixir's type system
    apply(NaiveDateTime, :from_erl, [{}, {}, {}])
  end

  defp enable_sasl_reports do
    Application.stop(:logger)
    Application.put_env(:logger, :handle_sasl_reports, true)
    Application.start(:logger)

    on_exit(fn ->
      Application.stop(:logger)
      Application.put_env(:logger, :handle_sasl_reports, false)
      Application.start(:logger)
    end)
  end
end
