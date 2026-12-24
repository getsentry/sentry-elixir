defmodule Sentry.LogEvent do
  @moduledoc """
  Represents a log event that can be sent to Sentry.

  Log events follow the Sentry Logs Protocol as defined in:
  <https://develop.sentry.dev/sdk/telemetry/logs/>

  This module is used internally by `Sentry.LoggerHandler` to create structured
  log events from Erlang `:logger` events.
  """
  @moduledoc since: "12.0.0"

  alias Sentry.Config

  @type level :: :trace | :debug | :info | :warn | :error | :fatal

  @typedoc """
  A log event struct.
  """
  @type t :: %__MODULE__{
          level: level(),
          body: String.t(),
          timestamp: float(),
          trace_id: String.t() | nil,
          span_id: String.t() | nil,
          attributes: map(),
          template: String.t() | nil,
          parameters: list() | nil,
          parameter_indexes: [non_neg_integer()] | nil
        }

  @enforce_keys [:level, :body, :timestamp]
  defstruct [
    :level,
    :body,
    :timestamp,
    :trace_id,
    :span_id,
    :template,
    :parameters,
    :parameter_indexes,
    attributes: %{}
  ]

  @sdk_version Mix.Project.config()[:version]

  # Mapping from Logger levels to Sentry log levels and severity numbers
  # https://develop.sentry.dev/sdk/telemetry/logs/#log-severity-number
  @level_mapping %{
    emergency: {:fatal, 21},
    alert: {:fatal, 21},
    critical: {:fatal, 21},
    error: {:error, 17},
    warning: {:warn, 13},
    warn: {:warn, 13},
    notice: {:info, 9},
    info: {:info, 9},
    debug: {:debug, 5}
  }

  @doc """
  Creates a new log event from an Erlang `:logger` event.

  Optionally accepts parameters for message template interpolation.
  Parameters can be:
    - A list for positional `%s` placeholders: `["Jane", "NYC"]`
    - A map for named `%{key}` placeholders: `%{name: "Jane", city: "NYC"}`

  ## Examples

      iex> log_event = %{level: :info, msg: {:string, "Hello world"}, meta: %{}}
      iex> Sentry.LogEvent.from_logger_event(log_event, %{})
      %Sentry.LogEvent{
        level: :info,
        body: "Hello world",
        timestamp: _,
        attributes: %{}
      }

      # With positional parameters
      iex> log_event = %{level: :info, msg: {:string, "Hello %s"}, meta: %{}}
      iex> Sentry.LogEvent.from_logger_event(log_event, %{}, ["Jane"])
      %Sentry.LogEvent{body: "Hello Jane", template: "Hello %s", parameters: ["Jane"], ...}

      # With named parameters
      iex> log_event = %{level: :info, msg: {:string, "Hello %{name}"}, meta: %{}}
      iex> Sentry.LogEvent.from_logger_event(log_event, %{}, %{name: "Jane"})
      %Sentry.LogEvent{body: "Hello Jane", template: "Hello %{name}", parameters: ["Jane"], ...}
  """
  @spec from_logger_event(
          :logger.log_event(),
          map(),
          [String.t()] | %{optional(String.t()) => String.t()} | nil
        ) :: t()
  def from_logger_event(log_event, attrs \\ %{}, parameters \\ nil)

  def from_logger_event(%{level: log_level, msg: msg} = log_event, attrs, parameters) do
    {level, _severity_number} = Map.get(@level_mapping, log_level, {:info, 9})
    timestamp = extract_timestamp(log_event)

    # Extract message and potentially template/params from the msg
    # If user provided parameters via metadata, use those for interpolation
    {body, template, processed_params, parameter_indexes} =
      extract_message_with_template(msg, parameters)

    # Extract trace context if available, generate trace_id if not present
    {trace_id, span_id} = extract_trace_context(log_event)
    trace_id = trace_id || Sentry.UUID.uuid4_hex()

    %__MODULE__{
      level: level,
      body: body,
      timestamp: timestamp,
      trace_id: trace_id,
      span_id: span_id,
      template: template,
      parameters: processed_params,
      parameter_indexes: parameter_indexes,
      attributes: attrs
    }
  end

  @doc """
  Converts a log event to a map suitable for JSON encoding.

  The output matches the Sentry log schema with top-level fields: timestamp, level, body,
  trace_id, span_id, and attributes. Environment, release, and server_name are added
  to attributes with "sentry." prefix.
  """
  @spec to_map(t()) :: %{optional(atom()) => term()}
  def to_map(%__MODULE__{} = log_event) do
    %{
      timestamp: log_event.timestamp,
      level: to_string(log_event.level),
      body: log_event.body,
      trace_id: log_event.trace_id,
      span_id: log_event.span_id,
      attributes: build_attributes(log_event)
    }
  end

  ## Helpers

  # Interpolates placeholders in a message template with parameters
  # Supports both:
  #   - Positional: "Hello %s" with ["Jane"]
  #   - Named: "Hello %{name}" with %{name: "Jane"}
  # Returns {body, template, parameters, parameter_indexes} tuple
  defp interpolate_template(message, []), do: {message, nil, nil, nil}
  defp interpolate_template(message, params) when params == %{}, do: {message, nil, nil, nil}

  # Positional parameters: %s placeholders
  defp interpolate_template(message, parameters) when is_list(parameters) do
    # Convert parameters to proper types for storage
    processed_params = Enum.map(parameters, &sanitize_attribute_value/1)

    # Interpolate %s placeholders
    body = interpolate_positional_placeholders(message, parameters)

    {body, message, processed_params, nil}
  end

  # Named parameters: %{key} placeholders
  # Single pass over placeholder matches to build the interpolated body,
  # sanitized parameter values, and their template positions together.
  defp interpolate_template(message, parameters) when is_map(parameters) do
    matches = Regex.scan(~r/%\{(\w+)\}/, message, return: :index)

    {iodata, params, indexes, pos, _index} =
      Enum.reduce(matches, {[], [], [], 0, 0}, fn
        [{match_start, match_len}, {key_start, key_len}], {iodata, params, indexes, pos, index} ->
          prefix = binary_part(message, pos, match_start - pos)
          key = binary_part(message, key_start, key_len)
          next_pos = match_start + match_len

          case fetch_named_parameter(parameters, key) do
            {:ok, value} ->
              {[to_string_for_interpolation(value), prefix | iodata],
               [sanitize_attribute_value(value) | params], [index | indexes], next_pos, index + 1}

            :error ->
              placeholder = binary_part(message, match_start, match_len)
              {[placeholder, prefix | iodata], params, indexes, next_pos, index + 1}
          end
      end)

    if params == [] do
      {message, nil, nil, nil}
    else
      tail = binary_part(message, pos, byte_size(message) - pos)
      body = IO.iodata_to_binary(Enum.reverse([tail | iodata]))
      {body, message, Enum.reverse(params), Enum.reverse(indexes)}
    end
  end

  # Replace %s placeholders with parameter values (positional)
  # The template is split before substituting, so %s markers found inside parameter
  # values are left untouched.
  defp interpolate_positional_placeholders(template, parameters) do
    [head | parts] = String.split(template, "%s")

    {iodata, _remaining} =
      Enum.map_reduce(parts, parameters, fn
        part, [param | rest] -> {[to_string_for_interpolation(param), part], rest}
        part, [] -> {["%s", part], []}
      end)

    IO.iodata_to_binary([head | iodata])
  end

  defp fetch_named_parameter(parameters, key) do
    case Map.fetch(parameters, String.to_atom(key)) do
      {:ok, _} = found -> found
      :error -> Map.fetch(parameters, key)
    end
  end

  defp to_string_for_interpolation(value) when is_binary(value), do: value
  defp to_string_for_interpolation(value) when is_atom(value), do: Atom.to_string(value)
  defp to_string_for_interpolation(value) when is_integer(value), do: Integer.to_string(value)
  defp to_string_for_interpolation(value) when is_float(value), do: Float.to_string(value)
  defp to_string_for_interpolation(value), do: inspect(value)

  # Converts values to JSON-safe attribute types.
  # Primitives (string, boolean, integer, float) pass through unchanged.
  # Atoms are converted to strings. All other types (structs, maps, lists,
  # tuples, PIDs, etc.) are converted to their inspect() representation.
  # Used for both message template parameters and user-provided attributes.
  # Note: is_boolean must come before is_atom since true/false are atoms
  defp sanitize_attribute_value(value) when is_binary(value), do: value
  defp sanitize_attribute_value(value) when is_boolean(value), do: value
  defp sanitize_attribute_value(value) when is_atom(value), do: Atom.to_string(value)
  defp sanitize_attribute_value(value) when is_integer(value), do: value
  defp sanitize_attribute_value(value) when is_float(value), do: value
  defp sanitize_attribute_value(value), do: inspect(value)

  # Extract message body and optionally template/parameters
  # If user_params provided via metadata, use those for interpolation
  # Otherwise, capture template info from Erlang format strings

  # String message with user-provided parameters
  defp extract_message_with_template({:string, chardata}, user_params)
       when not is_nil(user_params) do
    message = IO.chardata_to_string(chardata)
    interpolate_template(message, user_params)
  end

  # Plain string message without parameters
  defp extract_message_with_template({:string, chardata}, nil) do
    {IO.chardata_to_string(chardata), nil, nil, nil}
  end

  # Report messages - no template support
  defp extract_message_with_template({:report, report}, _user_params) when is_map(report) do
    {inspect(report), nil, nil, nil}
  end

  defp extract_message_with_template({:report, report}, _user_params) when is_list(report) do
    {report |> Map.new() |> inspect(), nil, nil, nil}
  end

  # Erlang format string with args - capture as template
  defp extract_message_with_template({format, args}, _user_params)
       when (is_list(format) or is_binary(format)) and is_list(args) do
    template = IO.chardata_to_string(format)
    # :io_lib.format/2 reads binary formats byte by byte, so pass it a charlist
    body = template |> String.to_charlist() |> :io_lib.format(args) |> IO.chardata_to_string()
    processed_params = Enum.map(args, &sanitize_attribute_value/1)
    {body, template, processed_params, nil}
  end

  defp extract_message_with_template(_other, _user_params), do: {"", nil, nil, nil}

  # Convert from microseconds to seconds (float)
  defp extract_timestamp(%{meta: %{time: time}}) do
    time / 1_000_000
  end

  # Extracts OpenTelemetry trace context from logger metadata.
  # The opentelemetry_logger_metadata package adds trace_id and span_id
  # as hex strings when logging inside OpenTelemetry spans.
  defp extract_trace_context(%{meta: %{trace_id: trace_id, span_id: span_id}})
       when is_binary(trace_id) and is_binary(span_id) do
    {trace_id, span_id}
  end

  # Logger handlers run in the process that logs, so the active span is the one
  # around the log call. The otel_trace_id and otel_span_id that OpenTelemetry
  # puts in the metadata are no substitute: they stay there after the last span ends.
  if Sentry.OpenTelemetry.VersionChecker.tracing_compatible?() do
    defp extract_trace_context(_log_event) do
      Sentry.OpenTelemetry.TraceContext.current() || {nil, nil}
    end
  else
    defp extract_trace_context(_log_event), do: {nil, nil}
  end

  defp build_attributes(%__MODULE__{} = log_event) do
    # Start with user-provided attributes, converting non-primitive values to strings
    formatted_attrs =
      Enum.into(log_event.attributes, %{}, fn {key, value} ->
        safe_value = sanitize_attribute_value(value)
        {to_string(key), %{value: safe_value, type: attribute_type(safe_value)}}
      end)

    # Add Sentry-specific attributes
    formatted_attrs
    |> put_sentry_attr("sentry.sdk.name", "sentry.elixir")
    |> put_sentry_attr("sentry.sdk.version", @sdk_version)
    |> put_sentry_attr_if("sentry.environment", Config.environment_name())
    |> put_sentry_attr_if("sentry.release", Config.release())
    |> put_sentry_attr_if("sentry.address", Config.server_name())
    |> put_message_template_attrs(log_event)
  end

  # Add message template and parameter attributes when present
  defp put_message_template_attrs(attrs, %__MODULE__{template: nil}), do: attrs
  defp put_message_template_attrs(attrs, %__MODULE__{parameters: nil}), do: attrs
  defp put_message_template_attrs(attrs, %__MODULE__{parameters: []}), do: attrs

  defp put_message_template_attrs(attrs, %__MODULE__{parameters: parameters} = log_event)
       when is_list(parameters) do
    attrs
    |> put_sentry_attr("sentry.message.template", log_event.template)
    |> put_parameter_attrs(parameters, log_event.parameter_indexes)
  end

  defp put_parameter_attrs(attrs, parameters, indexes) do
    # Fall back to list positions if the parameters were changed after the event was built
    indexes =
      if is_list(indexes) and length(indexes) == length(parameters),
        do: indexes,
        else: 0..(length(parameters) - 1)

    parameters
    |> Enum.zip(indexes)
    |> Enum.reduce(attrs, fn {value, index}, acc ->
      put_sentry_attr(acc, "sentry.message.parameter.#{index}", value)
    end)
  end

  defp put_sentry_attr(attrs, key, value) do
    Map.put(attrs, key, %{value: value, type: attribute_type(value)})
  end

  defp put_sentry_attr_if(attrs, _key, nil), do: attrs

  defp put_sentry_attr_if(attrs, key, value) do
    Map.put(attrs, key, %{value: value, type: attribute_type(value)})
  end

  defp attribute_type(value) when is_boolean(value), do: "boolean"
  defp attribute_type(value) when is_integer(value), do: "integer"
  defp attribute_type(value) when is_float(value), do: "double"
  defp attribute_type(_value), do: "string"
end
