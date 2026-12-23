defmodule Sentry do
  @moduledoc """
  Provides the functionality to submit events to [Sentry](https://sentry.io).

  This library can be used to submit events to Sentry from any Elixir application.
  It supports several ways of reporting events:

    * Manually — see `capture_exception/2` and `capture_message/2`.

    * Through an [Erlang `:logger`](https://www.erlang.org/doc/apps/kernel/logger.html) handler —
      see `Sentry.LoggerHandler`.

    * Through an Elixir `Logger` backend — see `Sentry.LoggerBackend`.

    * Automatically for Plug/Phoenix applications — see the
      [*Setup with Plug and Phoenix* guide](setup-with-plug-and-phoenix.html), and the
      `Sentry.PlugCapture` and `Sentry.PlugContext` modules.

    * Through integrations for various ecosystem tools, like [Oban](oban-integration.html)
      or [Quantum](quantum-integration.html).

  ## Usage

  Add the following to your production configuration:

      # In config/prod.exs
      config :sentry, dsn: "https://public:secret@app.getsentry.com/1",
        environment_name: :prod,
        tags: %{
          env: "production"
        }

  Sentry uses the `:dsn` option to determine whether it should record exceptions. If
  `:dsn` is set, then Sentry records exceptions. If it's not set or set to `nil`,
  then simply no events are sent to Sentry.

  > #### Included Environments {: .warning}
  >
  > Before v10.0.0, the recommended way to control whether to report events to Sentry
  > was the `:included_environments` option (a list of environments to report events for).
  > This was used together with the `:environment_name` option to determine whether to
  > send events. `:included_environments` is deprecated in v10.0.0 in favor of setting
  > or not setting `:dsn`. It will be removed in v12.0.0.

  You can even rely on more specific logic to determine the environment name. It's
  not uncommon for most applications to have a "staging" environment. In order
  to handle this without adding an additional Mix environment, you can set an
  environment variable that determines the release level. By default, Sentry
  picks up the `SENTRY_ENVIRONMENT` variable (*at runtime, when starting*).
  Otherwise, you can read the variable at runtime. Do this only in
  `config/runtime.exs` so that it will work both for local development as well
  as Mix releases.

      # In config/runtime.exs
      if config_env() == :prod do
        config :sentry, dsn: "https://public:secret@app.getsentry.com/1",
          environment_name: System.fetch_env!("RELEASE_LEVEL")
      end

  In this example, we are getting the environment name from the `RELEASE_LEVEL`
  environment variable. Now, on our servers, we can set the environment variable
  appropriately. The `config_env() == :prod` check ensures that we only set
  `:dsn` in production, effectively only enabling reporting in production-like
  environments.

  Sentry supports many configuration options. See the [*Configuration*
  section](#module-configuration) for complete documentation.

  ## Configuration

  *See also the [official Sentry
  documentation](https://docs.sentry.io/platforms/elixir/configuration/).*

  You can configure Sentry through the application environment, under the `:sentry` application.
  For example, you can do this in `config/config.exs`:

      # config/config.exs
      config :sentry,
        # ...

  **Sentry reads the configuration when the `:sentry` application starts**, and
  will not pick up any changes after that. This is in line with how other
  Sentry SDKs (and many other Erlang/Elixir libraries) work. The reason
  for this choice is performance: the SDK performs validation on application
  start and then caches the configuration (in [`:persistent_term`](`:persistent_term`)).

  > #### Updating Configuration at Runtime {: .tip}
  >
  > If you *must* update configuration at runtime, use `put_config/2`. This
  > function is not efficient (since it updates terms in `:persistent_term`),
  > but it works in a pinch. For example, it's useful if you're verifying
  > that you send the right events to Sentry in your test suite, so you need to
  > change the `:dsn` configuration to point to a local server that you can verify
  > requests on.

  Below you can find all the available configuration options.

  #{Sentry.Config.docs()}

  > #### Configuration Through System Environment {: .info}
  >
  > Sentry supports loading some configuration from the system environment.
  > The supported environment variables are: `SENTRY_RELEASE`, `SENTRY_ENVIRONMENT`,
  > and `SENTRY_DSN`. See the `:release`, `:environment_name`, and `:dsn` configuration
  > options respectively for more information.

  ## Filtering Exceptions

  If you would like to prevent Sentry from sending certain exceptions, you can
  use the `:before_send` configuration option. See the [*Event Callbacks*
  section](#module-event-callbacks) below.

  Before v9.0.0, the recommended way to filter out exceptions was to use a *filter*,
  that is, a module implementing the `Sentry.EventFilter` behaviour. This is still supported,
  but is now deprecated. See `Sentry.EventFilter` for more information.

  If the configured filter cannot be called, or its `c:Sentry.EventFilter.exclude_exception?/2`
  callback crashes, the exception is excluded and the failure is logged. See the
  [*Crashing Callbacks* section](#module-crashing-callbacks) below.

  ## Event Callbacks

  You can configure the `:before_send` and `:after_send_event` options to
  customize what happens before and/or after sending an event. The `:before_send`
  callback must be of type `t:before_send_event_callback/0` and the `:after_send_event`
  callback must be of type `t:after_send_event_callback/0`. For example, you
  can set:

      config :sentry,
        before_send: {MyModule, :before_send},
        after_send_event: {MyModule, :after_send}

  `MyModule` could look like this:

      defmodule MyModule do
        @spec before_send(Sentry.Event.t()) :: Sentry.Event.t()
        def before_send(event) do
          metadata = Map.new(Logger.metadata())
          %Sentry.Event{event | extra: Map.merge(event.extra, metadata)}
        end

        @spec after_send(Sentry.Event.t(), {:ok, String.t()} | {:error, any()}) :: any()
        def after_send(event, result) do
          case result do
            {:ok, id} ->
              Logger.info("Successfully sent event!")

            {:error, _reason} ->
              Logger.info(fn -> "Did not successfully send event! \#{inspect(event)}" end)
          end
        end
      end

  If the `before_send` callback returns `nil` or `false`, the event is not reported.

  ## Crashing Callbacks

  *Available since 14.0.0.*

  When a callback you configure raises, throws, or exits, Sentry catches the failure and logs
  it at the `:error` level instead of letting it reach the code that was reporting the event
  or serving the request. The log carries the `:sentry` logger domain, so the SDK never
  reports its own callback failure as an event.

  What happens next depends on where the callback runs.

  ### Event Callbacks

  If a `:before_send`, `:after_send_event`, `:filter`, `:before_send_log`,
  `:before_send_metric`, or `:traces_sampler` callback fails, the item being handled is
  dropped:

    * A `:before_send` callback that crashes is treated like one that returned `false`.
      The event or transaction is not sent, and the capture function returns `:excluded`.

    * A `:filter` module that cannot be called, or whose
      `c:Sentry.EventFilter.exclude_exception?/2` crashes, is treated like one that
      excluded the exception. `capture_exception/2` returns `:excluded`.

    * A `:before_send_log` or `:before_send_metric` callback that crashes is treated like one
      that returned `nil`. The log event or metric is not sent, and the rest of the batch it
      belongs to is unaffected.

  An `:after_send_event` callback runs once the event has already been sent and its
  return value is ignored, so a crash there changes nothing the caller sees: the send
  result is still the one the transport produced.

  A `:traces_sampler` callback that crashes does not drop the trace outright. Sampling
  falls back to the configured `:traces_sample_rate`, so the trace is kept or dropped at
  the rate you configured. If `:traces_sample_rate` is not configured either, the trace is
  dropped and the child spans of that trace inherit that decision instead of calling the
  failing sampler again.

  ### Request Callbacks

  The callbacks that `Sentry.PlugContext`, `Sentry.PlugCapture`, and `Sentry.LiveViewHook`
  accept run inside your request or LiveView process, where a failure of theirs would break
  your application rather than just the report. It cannot: the request is served, and the
  LiveView keeps running, exactly as they would have without Sentry. `Sentry.PlugCapture`
  additionally re-raises your application's original exception unchanged, whatever fails
  while it is capturing it.

  Nothing is dropped either. The event is still reported, and only the field the failing
  callback was responsible for degrades:

  | Callback | Value reported after a crash |
  | --- | --- |
  | `Sentry.PlugContext`'s `:body_scrubber`, `:header_scrubber`, `:cookie_scrubber`, or `:url_scrubber` | the SDK's own default scrubber for that field |
  | `Sentry.PlugContext`'s `:remote_address_reader` | the address the SDK's default reader produces |
  | `Sentry.PlugCapture`'s `:scrubber` | the connection scrubbed by `Sentry.Scrubber.scrub/1` |
  | `Sentry.LiveViewHook`'s `:scrubber` | redacted breadcrumb data, that is, an empty map |

  > #### A crashed scrubber reports more, not less {: .warning}
  >
  > Apart from `Sentry.LiveViewHook`, which redacts the data outright, falling back to the
  > SDK's default scrubber means that data only your custom scrubber was dropping is sent to
  > Sentry for as long as that scrubber keeps failing. The error-level log is the only signal,
  > so alert on it rather than treating a custom scrubber as a guarantee.

  ### Oban Callbacks

  The callbacks the Oban integration accepts run inside `:telemetry` handlers, and
  `:telemetry` permanently detaches a handler that fails. Sentry's two Oban handlers
  therefore catch every failure in their own body, so a callback of yours that keeps failing
  never stops later jobs from being reported or checked in.

  No Oban item is dropped because one of these callbacks failed. The two that only return a
  decision fail open, and the three that customize an item fall back to what the SDK derived
  on its own:

  | Callback | Behavior after a crash |
  | --- | --- |
  | `:should_report_error_callback` | the job error is reported |
  | `:should_report_error_check_in_callback` | the failed check-in is reported |
  | `:oban_tags_to_sentry_tags` | the event carries the SDK's own Oban tags (`oban_worker`, `oban_queue`, and `oban_state`) and none of yours |
  | `:monitor_slug_generator` | the check-in uses the slug derived from the worker name |
  | `c:Sentry.Integrations.Oban.Cron.sentry_check_in_configuration/1` | the check-in uses the slug and monitor config the integration inferred, with nothing merged in |

  > #### A crashing check-in customization sends the check-in elsewhere {: .warning}
  >
  > A check-in whose `:monitor_slug_generator` or `sentry_check_in_configuration/1` failed is
  > still sent, but under the SDK's default slug rather than the one you configured. For as
  > long as the callback keeps failing, the monitor you meant to check in to receives nothing
  > and looks idle, while a monitor under the default slug receives the check-ins instead. The
  > error-level log is the only signal.

  If a failure happens elsewhere in one of the handlers, the check-in or error event it was
  about to send is lost. That loss is counted in client reports under `internal_sdk_error`
  rather than passing silently.

  ## Reporting Source Code

  Sentry supports reporting the source code of (and around) the line that
  caused an issue. An example configuration to enable this functionality is:

      config :sentry,
        dsn: "https://public:secret@app.getsentry.com/1",
        enable_source_code_context: true,
        root_source_code_paths: [File.cwd!()],
        context_lines: 5

  To support this functionality, Sentry needs to **package** source code
  and store it so that it's available in the compiled application. Packaging source
  code is an active step you have to take; use the [`mix
  sentry.package_source_code`](`Mix.Tasks.Sentry.PackageSourceCode`) Mix task to do that.

  Sentry stores the packaged source code in its `priv` directory. This is included by
  default in [Mix releases](`Mix.Tasks.Release`). Once the source code is packaged
  and ready to ship with your release, Sentry will load it when the `:sentry` application
  starts. If there are issues with loading the packaged code, Sentry will log some warnings
  but will boot up normally and it just won't report source code context.

  > #### Prune Large File Trees {: .tip}
  >
  > Due to Sentry reading the file system and defaulting to a recursive search
  > of directories, it is important to check your configuration and compilation
  > environment to avoid a folder recursion issue. You might see problems when
  > deploying to the root folder, so it is best to follow the practice of
  > compiling your application in its own folder. Modifying the
  > `:source_code_path_pattern` configuration option from its default is also
  > an avenue to avoid compile problems, as well as pruning unnecessary files
  > with `:source_code_exclude_patterns`.
  """

  alias Sentry.{
    Callback,
    CheckIn,
    Client,
    ClientError,
    ClientReport,
    Config,
    Event,
    LoggerUtils,
    Options,
    TelemetryProcessor
  }

  @typedoc """
  A callback to use with the `:before_send` configuration option.
  configuration options.k

  If this is `{module, function_name}`, then `module.function_name(event)` will
  be called, where `event` is of type `t:Sentry.Event.t/0`.

  See the [*Configuration* section](#module-configuration) in the module documentation
  for more information on configuration.
  """
  @typedoc since: "9.0.0"
  @type before_send_event_callback() ::
          (Sentry.Event.t() -> as_boolean(Sentry.Event.t()))
          | {module(), function_name :: atom()}

  @typedoc """
  A callback to use with the `:after_send_event` configuration option.

  If this is `{module, function_name}`, then `module.function_name(event, result)` will
  be called, where `event` is of type `t:Sentry.Event.t/0`.
  """
  @typedoc since: "9.0.0"
  @type after_send_event_callback() ::
          (Sentry.Event.t(), result :: term() -> term())
          | {module(), function_name :: atom()}

  @typedoc """
  A callback to use with the `:before_send_log` configuration option.

  If this is `{module, function_name}`, then `module.function_name(log_event)` will
  be called, where `log_event` is of type `t:Sentry.LogEvent.t/0`.
  """
  @typedoc since: "12.0.0"
  @type before_send_log_callback() ::
          (Sentry.LogEvent.t() -> as_boolean(Sentry.LogEvent.t()))
          | {module(), function_name :: atom()}

  @typedoc """
  A callback to use with the `:before_send_metric` configuration option.

  If this is `{module, function_name}`, then `module.function_name(metric)` will
  be called, where `metric` is of type `t:Sentry.Metric.t/0`.
  """
  @typedoc since: "13.0.0"
  @type before_send_metric_callback() ::
          (Sentry.Metric.t() -> as_boolean(Sentry.Metric.t()))
          | {module(), function_name :: atom()}

  @typedoc """
  The strategy to use when sending an event to Sentry.
  """
  @typedoc since: "9.0.0"
  @type send_type() :: :sync | :none

  @type send_result() ::
          {:ok, event_or_envelope_id :: String.t()}
          | {:error, ClientError.t()}
          | :ignored
          | :unsampled
          | :excluded

  @doc """
  Parses and submits an exception to Sentry.

  This only sends the exception if the `:dsn` configuration option is set
  and is not `nil`. See the [*Configuration* section](#module-configuration)
  in the module documentation.

  ## Options

  #{Options.docs_for(:capture_exception)}
  """
  @spec capture_exception(Exception.t(), keyword()) :: send_result()
  def capture_exception(exception, options \\ []) do
    filter_module = Config.filter()
    event_source = Keyword.get(options, :event_source)
    {send_opts, create_event_opts} = Options.split_send_event_options(options)

    exclude? =
      Callback.run(
        :filter,
        fn -> filter_module.exclude_exception?(exception, event_source) end,
        true,
        discard: {:callback_error, "error"}
      )

    if exclude? do
      :excluded
    else
      exception
      |> Event.transform_exception(create_event_opts)
      |> send_event(send_opts)
    end
  end

  @doc """
  Puts the last event ID sent to the server for the current process in
  the process dictionary.
  """
  @spec put_last_event_id_and_source(String.t()) :: {String.t(), atom() | nil} | nil
  def put_last_event_id_and_source(event_id, source \\ nil) when is_binary(event_id) do
    Process.put(:sentry_last_event_id_and_source, {event_id, source})
  end

  @doc """
  Gets the last event ID sent to the server from the process dictionary.
  Since it uses the process dictionary, it will only return the last event
  ID sent within the current process.
  """
  @spec get_last_event_id_and_source() :: {String.t(), atom() | nil} | nil
  def get_last_event_id_and_source do
    Process.get(:sentry_last_event_id_and_source)
  end

  @doc """
  Reports a message to Sentry.

  ## Options

  #{Options.docs_for(:capture_message)}

  ## Interpolation (since v10.1.0)

  The `message` argument supports interpolation. You can pass a string with formatting
  markers as `%s`, and then pass in the `:interpolation_parameters` option as a list
  of positional parameters to interpolate. For example:

      Sentry.capture_message("Error with user %s", interpolation_parameters: ["John"])

  This way, Sentry will group the messages based on the non-interpolated string, but it
  will show the interpolated string in the UI.

  > #### Missing or Extra Parameters {: .neutral}
  >
  > If the message string has more `%s` markers than parameters, the extra `%s` markers
  > are included as is and the SDK doesn't raise any error. If you pass in more interpolation
  > parameters than `%s` markers, the extra parameters are ignored as well. This is because
  > the SDK doesn't want to be the cause of even more errors in your application when what
  > you're trying to do is report an error in the first place.
  """
  @spec capture_message(String.t(), keyword()) :: send_result
  def capture_message(message, opts \\ []) when is_binary(message) do
    {send_opts, create_event_opts} =
      opts
      |> Keyword.put(:message, message)
      |> Options.split_send_event_options()

    event = Event.create_event(create_event_opts)
    send_event(event, send_opts)
  end

  @doc """
  Sends an event to Sentry.

  An **event** is the most generic payload you can send to Sentry. It encapsulates
  information about an exception, a message, or any other event that you want to
  report. To manually build events, see the functions in `Sentry.Event`.

  This function doesn't build the event for you, it only *sends* it. Most of the time,
  you'll want to use `capture_exception/2` or `capture_message/2`. To manually create events,
  see `Sentry.Event.create_event/1`.

  ## Options

  #{Options.docs_for(:send_event)}

  > #### Async Send {: .error}
  >
  > Before v9.0.0 of this library, the `:result` option also supported the `:async` value.
  > This would spawn a `Task` to make the API call, and would return a `{:ok, Task.t()}` tuple.
  > You could use `Task` operations to wait for the result asynchronously. Since v9.0.0, this
  > option is not present anymore. Instead, you can spawn a task yourself that then calls this
  > function with `result: :sync`. The effect is exactly the same.

  > #### Sending Exceptions and Messages {: .tip}
  >
  > This function is **low-level**, and mostly intended for library developers,
  > or folks that want to have full control on what they report to Sentry. For most
  > use cases, use `capture_exception/2` or `capture_message/2`.
  """
  @spec send_event(Event.t(), keyword()) :: send_result
  def send_event(event, options \\ []) do
    # TODO: remove on v12.0.0, :included_environments was deprecated in 10.0.0.
    included_envs = Config.included_environments()

    cond do
      is_nil(event.message) and event.exception == [] ->
        LoggerUtils.log("Cannot report event without message or exception: #{inspect(event)}")
        ClientReport.Sender.record_discarded_events(:event_processor, [event])
        :ignored

      included_envs == :all or to_string(Config.environment_name()) in included_envs ->
        Client.send_event(event, options)

      true ->
        :ignored
    end
  end

  def send_transaction(transaction, options \\ []) do
    # TODO: remove on v12.0.0, :included_environments was deprecated in 10.0.0.
    included_envs = Config.included_environments()

    cond do
      included_envs == :all or to_string(Config.environment_name()) in included_envs ->
        Client.send_transaction(transaction, options)

      true ->
        :ignored
    end
  end

  @doc """
  Captures a check-in built with the given `options`.

  Check-ins are used to report the status of a monitor to Sentry. This is used
  to track the health and progress of **cron jobs**. This function is somewhat
  low level, and mostly useful when you want to report the status of a cron
  but you are not using any common library to manage your cron jobs.

  This function buffers the check-in through the telemetry processor and returns
  right away with `{:ok, check_in_id}`, where `check_in_id` is the ID of the
  check-in. You can use this ID to send updates about the same check-in. Use
  `flush/1` if you need to block until buffered telemetry has been sent.

  This requires `:check_in` to be listed in the `:telemetry_processor_categories`
  configuration, which is the default. Without it, the check-in is sent with a
  *synchronous* HTTP request instead, which returns `{:error, reason}` if it fails.

  > #### Setting the DSN {: .warning}
  >
  > If the `:dsn` configuration is not set, this function won't report the check-in
  > to Sentry and will instead return `:ignored`. This behaviour is consistent with
  > the rest of the SDK (such as `capture_exception/2`).

  ## Examples

  Say you have a GenServer which periodically sends a message to itself to execute some
  job. You could monitor the health of this GenServer by reporting a check-in to Sentry.

  For example:

      @impl GenServer
      def handle_info(:execute_periodic_job, state) do
        # Report that the job started.
        {:ok, check_in_id} = Sentry.capture_check_in(status: :in_progress, monitor_slug: "genserver-job")

        :ok = do_job(state)

        # Report that the job ended successfully.
        Sentry.capture_check_in(check_in_id: check_in_id, status: :ok, monitor_slug: "genserver-job")

        {:noreply, state}
      end

  """
  @doc since: "10.2.0"
  @spec capture_check_in(keyword()) ::
          {:ok, check_in_id :: String.t()} | :ignored | {:error, ClientError.t()}
  def capture_check_in(options) when is_list(options) do
    options
    |> CheckIn.new()
    |> Client.send_check_in(options)
  end

  @doc ~S"""
  Updates the value of `key` in the configuration *at runtime*.

  Once the `:sentry` application starts, it validates and caches the value of the
  configuration options you start it with. Because of this, updating configuration
  at runtime requires this function as opposed to just changing the application
  environment.

  > #### This Function Is Slow {: .warning}
  >
  > This function updates terms in [`:persistent_term`](`:persistent_term`), which is what
  > this SDK uses to cache configuration. Updating terms in `:persistent_term` is slow
  > and can trigger full GC sweeps. We recommend only using this function in rare cases,
  > or during tests.

  ## Examples

  For example, if you're using [`Bypass`](https://github.com/PSPDFKit-labs/bypass) to test
  that you send the correct events to Sentry:

      test "reports the correct event to Sentry" do
        bypass = Bypass.open()

        Bypass.expect(...)

        Sentry.put_config(:dsn, "http://public:secret@localhost:#{bypass.port}/1")
        Sentry.put_config(:send_result, :sync)

        my_function_to_test()
      end

  """
  @doc since: "10.0.0"
  @spec put_config(atom(), term()) :: :ok
  defdelegate put_config(key, value), to: Config

  @doc """
  Returns the currently-set Sentry DSN, *if set* (or `nil` otherwise).

  This is useful in situations like capturing user feedback.
  """
  @doc since: "10.6.0"
  @spec get_dsn() :: String.t() | nil
  def get_dsn do
    case Config.dsn() do
      %Sentry.DSN{original_dsn: original_dsn} -> original_dsn
      nil -> nil
    end
  end

  @doc """
  Flushes all pending events to Sentry.

  This is a blocking call that drains all the buffers and waits for the scheduler
  to process all pending items. The SDK automatically calls this with the default
  timeout before stopping its supervision tree during graceful application shutdown.

  Call it explicitly when you need to flush earlier or use a different timeout.

  ## Options

    * `:timeout` - Maximum time to wait for flush to complete (default: 5000ms)

  ## Examples

      # Flush with default timeout
      Sentry.flush()

      # Flush with custom timeout
      Sentry.flush(timeout: 10_000)

  """
  @doc since: "12.0.0"
  @spec flush(keyword()) :: :ok
  def flush(opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 5000)
    deadline = System.monotonic_time(:millisecond) + timeout

    flush_telemetry_processor(timeout)
    flush_spotlight(max(deadline - System.monotonic_time(:millisecond), 0))
  end

  defp flush_telemetry_processor(timeout) do
    try do
      TelemetryProcessor.flush(TelemetryProcessor.default_name(), timeout)
    catch
      :exit, {:noproc, _} ->
        LoggerUtils.warning("Sentry.flush/1 failed: TelemetryProcessor not running")
        :ok

      :exit, reason ->
        LoggerUtils.warning("Sentry.flush/1 failed unexpectedly: #{inspect(reason)}")
        :ok
    end
  end

  # Spotlight logs its own failures, so a timeout here needs no warning.
  defp flush_spotlight(timeout) do
    Sentry.Spotlight.flush(timeout)
  catch
    :exit, _reason -> :ok
  end
end
