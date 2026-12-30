defmodule Sentry.Scrubber.StacktraceScrubber do
  @moduledoc false

  # Scrubs args captured into error data — a stacktrace frame's args (see
  # `Sentry.Event`) or an exception's `:args` field (see `Sentry.PlugCapture`).
  #
  # Structs keep their type at any depth: these args are rendered with `inspect/2`,
  # so the type is what applies the struct's `Inspect` implementation, including
  # the fields it hides. This module is framework-agnostic and makes no
  # assumptions about the relationships between args; a caller that knows more can
  # pass its own args-scrubber callback to `scrub/2` — for example
  # `Sentry.PlugCapture`, which knows a `Phoenix.ActionClauseError` carries
  # `[conn, conn.params]` and mirrors the scrubbed conn's params onto the params arg.

  @doc """
  Scrubs a list of args, redacting each element.

  Uses `Sentry.Scrubber.scrub/2`, keeping the type of every struct.
  """
  @spec scrub_args([term()]) :: [term()]
  def scrub_args(args) when is_list(args) do
    Enum.map(args, &Sentry.Scrubber.scrub(&1, keep_structs: true))
  end

  @doc """
  Scrubs an exception's `:args` and returns the updated exception.

  `args_scrubber` is a 1-arity function applied to the exception's args list; it
  defaults to `scrub_args/1`. Callers that know the args' shape can pass a custom
  callback. Exceptions without a list `:args` field are returned unchanged.
  """
  @spec scrub(Exception.t(), ([term()] -> [term()])) :: Exception.t()
  def scrub(exception, args_scrubber \\ &scrub_args/1) do
    case exception do
      %{args: args} when is_list(args) -> %{exception | args: args_scrubber.(args)}
      _ -> exception
    end
  end
end
