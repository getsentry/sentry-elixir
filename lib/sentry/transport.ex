defmodule Sentry.Transport do
  @moduledoc false

  # This module is exclusively responsible for encoding and POSTing envelopes to Sentry.

  alias Sentry.{
    Attachment,
    CheckIn,
    ClientError,
    ClientReport,
    Config,
    Envelope,
    Event,
    LogBatch,
    LoggerUtils,
    MetricBatch,
    Transaction
  }

  alias Sentry.Transport.RateLimiter

  @default_retries [1000, 2000, 4000, 8000]
  @sentry_version 5
  @sentry_client "sentry-elixir/#{Mix.Project.config()[:version]}"

  @spec default_retries() :: [pos_integer(), ...]
  def default_retries do
    @default_retries
  end

  @doc """
  Encodes the given envelope and POSTs it to Sentry.


  The `retries` parameter is there for better testing. This function also logs
  a warning if there is an error encoding or posting the envelope.
  """
  @spec encode_and_post_envelope(Envelope.t(), module(), [non_neg_integer()]) ::
          {:ok, envelope_id :: String.t()} | {:error, ClientError.t()}
  def encode_and_post_envelope(%Envelope{} = envelope, client, retries \\ @default_retries)
      when is_atom(client) and is_list(retries) do
    result = post_envelope_with_retries(client, envelope, retries)

    _ = maybe_log_send_result(result, envelope.items)
    result
  end

  # Limits are re-applied before every attempt, because a response handled while
  # we slept may have introduced one. Retries recurse with the already-filtered
  # envelope, so each pass only reports the items it newly discards. They also
  # pass on the last payload, so an unchanged envelope is encoded only once.
  defp post_envelope_with_retries(client, envelope, retries_left, last_payload \\ nil) do
    case filter_rate_limited(envelope) do
      {:send, filtered_envelope, discarded_items} ->
        record_discarded_envelope_items(:ratelimit_backoff, discarded_items)

        case encode_payload(filtered_envelope, discarded_items, content_encoding(), last_payload) do
          {:ok, payload} ->
            post_filtered_envelope(client, filtered_envelope, payload, retries_left)

          {:error, reason} ->
            {:error, ClientError.new({:invalid_json, reason})}
        end

      {:drop, discarded_items} ->
        record_discarded_envelope_items(:ratelimit_backoff, discarded_items)
        {:error, ClientError.new(:rate_limited)}
    end
  end

  defp encode_payload(_envelope, [], encoding, {encoding, _body} = last_payload) do
    {:ok, last_payload}
  end

  defp encode_payload(envelope, _discarded_items, encoding, _last_payload) do
    with {:ok, body} <- Envelope.to_binary(envelope) do
      {:ok, {encoding, compress(encoding, body)}}
    end
  end

  defp post_filtered_envelope(client, %Envelope{items: items} = envelope, payload, retries_left) do
    {encoding, body} = payload
    {endpoint, headers} = get_endpoint_and_headers()
    headers = if encoding, do: [{"Content-Encoding", encoding} | headers], else: headers

    case request(client, endpoint, headers, body) do
      {:ok, id} ->
        {:ok, id}

      # A 429 is counted upstream, so recording a client report here would
      # double-count the discarded items.
      {:error, :rate_limited} ->
        {:error, ClientError.new(:rate_limited)}

      {:error, {:envelope_too_large, {status, headers, body}}} ->
        record_discarded_envelope_items(:send_error, items)
        {:error, ClientError.envelope_too_large(status, headers, body)}

      {:error, _reason} when retries_left != [] ->
        [sleep_interval | retries_left] = retries_left
        Process.sleep(sleep_interval)
        post_envelope_with_retries(client, envelope, retries_left, payload)

      {:error, {:http, {status, headers, body}}} ->
        record_discarded_envelope_items(:send_error, items)
        {:error, ClientError.server_error(status, headers, body)}

      {:error, reason} ->
        record_discarded_envelope_items(:send_error, items)
        {:error, ClientError.new(reason)}
    end
  end

  # A client report is not an outcome of itself. `ClientReport.Sender` keeps
  # the counts when this post can be retried, and records one `internal`
  # `send_error` only when it actually drops them. Recording that here would
  # merge a discard into the report that is about to be sent again.
  defp record_discarded_envelope_items(reason, items) do
    case Enum.reject(items, &match?(%ClientReport{}, &1)) do
      [] -> :ok
      items -> ClientReport.Sender.record_discarded_events(reason, items)
    end
  end

  defp filter_rate_limited(%Envelope{items: items} = envelope) do
    if envelope_rate_limited?(items) do
      {:drop, items}
    else
      {discarded_items, retained_items} = Enum.split_with(items, &attachment_rate_limited?/1)

      case retained_items do
        [] -> {:drop, discarded_items}
        _items -> {:send, %Envelope{envelope | items: retained_items}, discarded_items}
      end
    end
  end

  # Attachments are excluded deliberately: a limit on them drops the attachments
  # alone, never the error they belong to.
  defp envelope_rate_limited?(items) do
    RateLimiter.global_rate_limited?() or Enum.any?(items, &whole_envelope_rate_limited?/1)
  end

  defp whole_envelope_rate_limited?(%Sentry.Attachment{}), do: false

  defp whole_envelope_rate_limited?(item) do
    item
    |> Envelope.get_data_category()
    |> RateLimiter.rate_limited_for_category?()
  end

  defp attachment_rate_limited?(item) do
    match?(%Sentry.Attachment{}, item) and
      RateLimiter.rate_limited_for_category?(Envelope.get_data_category(item))
  end

  defp request(client, endpoint, headers, body) do
    with {:ok, 200, _headers, body} <-
           client_post_and_validate_return_value(client, endpoint, headers, body),
         {:ok, json} <- Sentry.JSON.decode(body, Config.json_library()) do
      {:ok, Map.get(json, "id")}
    else
      {:ok, 429, _headers, _body} ->
        {:error, :rate_limited}

      {:ok, 413, headers, body} ->
        {:error, {:envelope_too_large, {413, headers, body}}}

      {:ok, status, headers, body} ->
        {:error, {:http, {status, headers, body}}}

      {:error, reason} ->
        {:error, {:request_failure, reason}}
    end
  catch
    kind, data -> {:error, {kind, data, __STACKTRACE__}}
  end

  defp client_post_and_validate_return_value(client, endpoint, headers, body) do
    case client.post(endpoint, headers, body) do
      {:ok, status, resp_headers, resp_body}
      when is_integer(status) and status in 200..599 and is_list(resp_headers) and
             is_binary(resp_body) ->
        update_rate_limits(resp_headers, status)
        {:ok, status, resp_headers, resp_body}

      {:ok, status, resp_headers, resp_body} ->
        {:error, {:malformed_http_client_response, status, resp_headers, resp_body}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp update_rate_limits(headers, status) do
    rate_limits_header = get_header(headers, "x-sentry-rate-limits")

    cond do
      is_binary(rate_limits_header) ->
        # Use categorized rate limits if present
        RateLimiter.update_rate_limits(rate_limits_header)

      status == 429 ->
        # Use global rate limit from Retry-After if no categorized limits are present
        delay_seconds = get_global_delay(headers)
        RateLimiter.update_global_rate_limit(delay_seconds)

      true ->
        :ok
    end
  end

  defp get_global_delay(headers) do
    with timeout when is_binary(timeout) <- get_header(headers, "retry-after"),
         {delay, ""} <- Integer.parse(timeout) do
      delay
    else
      # Per the spec, if Retry-After is missing or malformed, default to 60 seconds
      # https://develop.sentry.dev/sdk/rate-limiting/#stage-1-parse-response-headers
      _ -> 60
    end
  end

  defp get_header(headers, lowercase_name) do
    Enum.find_value(headers, fn
      {header_name, value} when is_binary(header_name) ->
        if String.downcase(header_name) == lowercase_name, do: value

      _other ->
        nil
    end)
  end

  defp content_encoding do
    if Config.http_compression?(), do: content_encoding(Config.dsn())
  end

  defp compress(nil, body), do: body
  defp compress("gzip", body), do: :zlib.gzip(body)

  # `:zstd` is part of OTP 28+.
  if Code.ensure_loaded?(:zstd) do
    # `:zstd` compresses each binary that it gets in one NIF call on a normal scheduler,
    # so larger bodies are split to let other processes run in between.
    @zstd_chunk_size 64 * 1024

    defp compress("zstd", body) do
      body |> zstd_chunks() |> :zstd.compress() |> IO.iodata_to_binary()
    end

    defp zstd_chunks(<<chunk::binary-size(@zstd_chunk_size), rest::binary>>) when rest != "" do
      [chunk | zstd_chunks(rest)]
    end

    defp zstd_chunks(rest), do: [rest]

    # Self-hosted Relay before 24.10.0 rejects zstd, and the DSN does not tell its version.
    defp content_encoding(dsn) do
      if Sentry.DSN.sentry_saas?(dsn), do: "zstd", else: "gzip"
    end
  else
    defp content_encoding(_dsn), do: "gzip"
  end

  defp get_endpoint_and_headers do
    %Sentry.DSN{} = dsn = Config.dsn()

    auth_query =
      [
        sentry_version: @sentry_version,
        sentry_client: @sentry_client,
        sentry_timestamp: System.system_time(:second),
        sentry_key: dsn.public_key,
        sentry_secret: dsn.secret_key
      ]
      |> Enum.reject(fn {_, value} -> is_nil(value) end)
      |> Enum.map_join(", ", fn {name, value} -> "#{name}=#{value}" end)

    auth_headers = [
      {"User-Agent", @sentry_client},
      {"X-Sentry-Auth", "Sentry " <> auth_query}
    ]

    {dsn.endpoint_uri, auth_headers}
  end

  defp maybe_log_send_result(send_result, items) do
    if Enum.any?(items, &(Map.has_key?(&1, :source) && &1.source == :logger)) do
      :ok
    else
      log_send_result(send_result, item_type(items))
    end
  end

  defp log_send_result({:error, %ClientError{reason: :rate_limited} = error}, type) do
    LoggerUtils.debug(fn -> failure_message(type, error) end)
  end

  defp log_send_result({:error, %ClientError{} = error}, type) do
    LoggerUtils.log(fn -> failure_message(type, error) end)
  end

  defp log_send_result({:ok, _envelope_id}, _type) do
    :ok
  end

  defp failure_message(type, error) do
    ["Failed to send ", type, " to Sentry. ", Exception.message(error)]
  end

  defp item_type(items) do
    items
    |> Enum.reject(&is_struct(&1, Attachment))
    |> List.first()
    |> type_name()
  end

  defp type_name(%Event{}), do: "event"
  defp type_name(%Transaction{}), do: "transaction"
  defp type_name(%CheckIn{}), do: "check-in"
  defp type_name(%LogBatch{}), do: "log"
  defp type_name(%MetricBatch{}), do: "metric"
  defp type_name(%ClientReport{}), do: "client report"
  defp type_name(_other), do: "event"
end
