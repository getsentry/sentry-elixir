defmodule Sentry.TransportTest do
  use Sentry.Case, async: false

  @compile {:no_warn_undefined, :zstd}

  import Sentry.TestHelpers
  import ExUnit.CaptureLog

  alias Sentry.{
    Attachment,
    ClientError,
    Envelope,
    Event,
    FinchClient,
    HackneyClient,
    Transport
  }

  @saas_dsn "https://public:secret@o1.ingest.us.sentry.io/1"

  # Runs in the test process: returns the queued `:responses` and keeps the `:requests`,
  # newest first.
  defmodule ScriptedClient do
    def post(_endpoint, headers, body) do
      [response | responses] = Process.get(:responses)
      Process.put(:responses, responses)
      Process.put(:requests, [{headers, body} | Process.get(:requests, [])])
      response
    end
  end

  describe "encode_and_post_envelope/2" do
    setup do
      result = setup_bypass()

      # Ensure Hackney is started for tests that use HackneyClient
      # Since the default client is now FinchClient, Hackney won't be started automatically
      if Code.ensure_loaded?(:hackney) do
        {:ok, _} = Application.ensure_all_started(:hackney)
      end

      result
    end

    test "sends a POST request with the right headers and payload", %{bypass: bypass} do
      envelope = Envelope.from_event(Event.create_event(message: "Hello 1"))

      Bypass.expect(bypass, "POST", "/api/1/envelope/", fn conn ->
        assert {:ok, body, conn} = Plug.Conn.read_body(conn)

        assert ["sentry-elixir/" <> _] = Plug.Conn.get_req_header(conn, "user-agent")
        assert [sentry_auth_header] = Plug.Conn.get_req_header(conn, "x-sentry-auth")

        assert sentry_auth_header =~
                 ~r/^Sentry sentry_version=5, sentry_client=sentry-elixir\/#{Application.spec(:sentry, :vsn)}, sentry_timestamp=\d{10}, sentry_key=public, sentry_secret=secret$/

        assert {:ok, ^body} = Envelope.to_binary(envelope)

        Plug.Conn.resp(conn, 200, ~s<{"id":"123"}>)
      end)

      assert {:ok, "123"} = Transport.encode_and_post_envelope(envelope, FinchClient)
    end

    test "gzips the payload for a self-hosted DSN", %{bypass: bypass} do
      put_test_config(http_compression: true)
      envelope = Envelope.from_event(Event.create_event(message: "Hello 1"))

      Bypass.expect(bypass, "POST", "/api/1/envelope/", fn conn ->
        assert {:ok, body, conn} = Plug.Conn.read_body(conn)
        assert Plug.Conn.get_req_header(conn, "content-encoding") == ["gzip"]
        assert Envelope.to_binary(envelope) == {:ok, :zlib.gunzip(body)}

        Plug.Conn.resp(conn, 200, ~s<{"id":"123"}>)
      end)

      assert {:ok, "123"} = Transport.encode_and_post_envelope(envelope, FinchClient)
    end

    if Code.ensure_loaded?(:zstd) do
      test "compresses the payload with zstd for a sentry.io DSN" do
        put_test_config(http_compression: true, dsn: @saas_dsn)

        # One chunk, and several chunks of data that does and does not compress.
        for data <- ["a", String.duplicate("a", 1_000_000), :crypto.strong_rand_bytes(1_000_000)] do
          envelope = envelope_with_attachment(data)
          Process.put(:responses, [{:ok, 200, [], ~s<{"id":"123"}>}])

          assert {:ok, "123"} = Transport.encode_and_post_envelope(envelope, ScriptedClient)

          assert [{headers, body}] = Process.delete(:requests)
          assert {"Content-Encoding", "zstd"} in headers

          assert Envelope.to_binary(envelope) ==
                   {:ok, body |> :zstd.decompress() |> IO.iodata_to_binary()}
        end
      end
    end

    test "discards the envelope when Sentry rejects the encoding",
         %{client_report_sender: sender} do
      put_test_config(http_compression: true, dsn: @saas_dsn)
      envelope = Envelope.from_event(Event.create_event(message: "Hello"))
      Process.put(:responses, [{:ok, 415, [], "Unsupported Media Type"}])

      assert {:error, %ClientError{reason: :server_error}} =
               Transport.encode_and_post_envelope(envelope, ScriptedClient, _retries = [])

      assert [_request] = Process.get(:requests)
      assert :sys.get_state(sender) == %{{:send_error, "error"} => 1}
    end

    test "reuses the encoded payload when a retry sends the same items" do
      put_test_config(http_compression: true)
      Process.put(:responses, [{:ok, 503, [], "{}"}, {:ok, 200, [], ~s<{"id":"123"}>}])

      assert {:ok, "123"} =
               Transport.encode_and_post_envelope(
                 envelope_with_attachment(),
                 ScriptedClient,
                 _retries = [0]
               )

      assert [{_, second_body}, {_, first_body}] = Process.get(:requests)
      # Equal bodies could also come from a second compression.
      assert :erts_debug.same(first_body, second_body)
    end

    test "encodes the payload again when a retry sends fewer items" do
      put_test_config(http_compression: true)

      Process.put(:responses, [
        {:ok, 503, [{"X-Sentry-Rate-Limits", "60:attachment:key"}], "{}"},
        {:ok, 200, [], ~s<{"id":"123"}>}
      ])

      assert {:ok, "123"} =
               Transport.encode_and_post_envelope(
                 envelope_with_attachment(),
                 ScriptedClient,
                 _retries = [0]
               )

      assert [{_, second_body}, {_, first_body}] = Process.get(:requests)
      assert :zlib.gunzip(first_body) =~ ~s("type":"attachment")
      refute :zlib.gunzip(second_body) =~ ~s("type":"attachment")
    end

    test "returns an error if the HTTP client returns a badly-typed response" do
      defmodule InvalidHTTPClient do
        def post(_endpoint, _headers, _body) do
          Process.get(:invalid_http_return_value) ||
            raise "missing :invalid_http_return_value from pdict"
        end
      end

      envelope = Envelope.from_event(Event.create_event(message: "Hello 1"))

      for {:ok, status, headers, body} = invalid_return_value <- [
            {:ok, 10000, [], ""},
            {:ok, 200, %{}, ""},
            {:ok, 200, [], :not_a_binary}
          ] do
        Process.put(:invalid_http_return_value, invalid_return_value)

        assert {:request_failure, {:malformed_http_client_response, ^status, ^headers, ^body}} =
                 error(fn ->
                   Transport.encode_and_post_envelope(envelope, InvalidHTTPClient, _retries = [])
                 end)
      end
    after
      Process.delete(:invalid_http_return_value)
      :code.delete(InvalidHTTPClient)
      :code.purge(InvalidHTTPClient)
    end

    test "returns the HTTP client's error if the HTTP client returns one", %{bypass: bypass} do
      envelope = Envelope.from_event(Event.create_event(message: "Hello"))

      Bypass.down(bypass)

      assert {:error,
              %Sentry.ClientError{
                reason: {:request_failure, error},
                http_response: nil
              }} =
               Transport.encode_and_post_envelope(envelope, FinchClient, _retries = [])

      assert %{reason: :econnrefused} = error
    end

    test "returns an error if the response from Sentry is not 200", %{bypass: bypass} do
      envelope = Envelope.from_event(Event.create_event(message: "Hello"))

      Bypass.expect(bypass, "POST", "/api/1/envelope/", fn conn ->
        conn
        |> Plug.Conn.put_resp_header("x-sentry-error", "some error")
        |> Plug.Conn.resp(400, ~s<{}>)
      end)

      {:error, %ClientError{} = error} =
        Transport.encode_and_post_envelope(envelope, FinchClient, _retries = [])

      assert error.reason == :server_error
      assert {400, headers, "{}"} = error.http_response
      assert :proplists.get_value("x-sentry-error", headers, nil) == "some error"

      assert Exception.message(error) =~
               "the Sentry server responded with an error, the details are below."
    end

    test "returns an error if the HTTP client raises an error when making the request",
         %{bypass: bypass} do
      envelope = Envelope.from_event(Event.create_event(message: "Hello"))

      defmodule RaisingHTTPClient do
        def post(_endpoint, _headers, _body) do
          raise "I'm a really bad HTTP client"
        end
      end

      assert {:error, %RuntimeError{message: "I'm a really bad HTTP client"}, _stacktrace} =
               error(fn ->
                 Transport.encode_and_post_envelope(envelope, RaisingHTTPClient, _retries = [])
               end)
    after
      :code.delete(RaisingHTTPClient)
      :code.purge(RaisingHTTPClient)
    end

    test "returns an error if the HTTP client EXITs when making the request",
         %{bypass: bypass} do
      envelope = Envelope.from_event(Event.create_event(message: "Hello"))

      defmodule ExitingHTTPClient do
        def post(_endpoint, _headers, _body) do
          exit(:through_the_window)
        end
      end

      assert {:exit, :through_the_window, _stacktrace} =
               error(fn ->
                 Transport.encode_and_post_envelope(envelope, ExitingHTTPClient, _retries = [])
               end)
    after
      :code.delete(ExitingHTTPClient)
      :code.purge(ExitingHTTPClient)
    end

    test "returns an error if the HTTP client throws when making the request",
         %{bypass: bypass} do
      envelope = Envelope.from_event(Event.create_event(message: "Hello"))

      defmodule ThrowingHTTPClient do
        def post(_endpoint, _headers, _body) do
          throw(:catch_me_if_you_can)
        end
      end

      assert {:throw, :catch_me_if_you_can, _stacktrace} =
               error(fn ->
                 Transport.encode_and_post_envelope(envelope, ThrowingHTTPClient, _retries = [])
               end)
    after
      :code.delete(ThrowingHTTPClient)
      :code.purge(ThrowingHTTPClient)
    end

    test "returns an error if the JSON library crashes when decoding the response",
         %{bypass: bypass} do
      envelope = Envelope.from_event(Event.create_event(message: "Hello"))

      defmodule CrashingJSONLibrary do
        defdelegate encode(term), to: Jason

        def decode("{}"), do: {:ok, %{}}
        def decode(_body), do: raise("I'm a really bad JSON library")
      end

      Bypass.expect_once(bypass, "POST", "/api/1/envelope/", fn conn ->
        Plug.Conn.resp(conn, 200, ~s<invalid JSON>)
      end)

      put_test_config(json_library: CrashingJSONLibrary)

      assert {:error, %RuntimeError{message: "I'm a really bad JSON library"}, _stacktrace} =
               error(fn ->
                 Transport.encode_and_post_envelope(envelope, FinchClient, _retries = [])
               end)
    after
      :code.delete(CrashingJSONLibrary)
      :code.purge(CrashingJSONLibrary)
    end

    test "returns an error if the response from Sentry is not valid JSON, and retries",
         %{bypass: bypass} do
      envelope = Envelope.from_event(Event.create_event(message: "Hello"))
      test_pid = self()
      ref = make_ref()

      Bypass.expect(bypass, "POST", "/api/1/envelope/", fn conn ->
        send(test_pid, {:request, ref})
        Plug.Conn.resp(conn, 200, ~s<invalid JSON>)
      end)

      assert {:request_failure, error} =
               error(fn ->
                 Transport.encode_and_post_envelope(envelope, FinchClient, _retries = [0])
               end)

      if Version.match?(System.version(), "~> 1.18") do
        assert error.__struct__ == JSON.DecodeError
      else
        assert error.__struct__ == Jason.DecodeError
      end

      assert_received {:request, ^ref}
      assert_received {:request, ^ref}
    end

    test "supports a list of retries", %{bypass: bypass} do
      envelope = Envelope.from_event(Event.create_event(message: "Hello"))
      test_pid = self()
      ref = make_ref()
      counter = :counters.new(1, [])

      start_time = System.system_time(:millisecond)

      Bypass.expect(bypass, "POST", "/api/1/envelope/", fn conn ->
        send(test_pid, {:request, ref})

        if :counters.get(counter, 1) < 2 do
          :counters.add(counter, 1, 1)
          Plug.Conn.resp(conn, 503, ~s<{}}>)
        else
          Plug.Conn.resp(conn, 200, ~s<{"id": "123"}>)
        end
      end)

      assert {:ok, "123"} =
               Transport.encode_and_post_envelope(envelope, FinchClient, _retries = [10, 25])

      assert System.system_time(:millisecond) - start_time >= 35

      assert_received {:request, ^ref}
      assert_received {:request, ^ref}
      assert_received {:request, ^ref}
    end

    test "fails immediately when Sentry replies with 429 (rate limited)", %{bypass: bypass} do
      envelope = Envelope.from_event(Event.create_event(message: "Hello"))
      test_pid = self()
      ref = make_ref()

      Bypass.expect(bypass, "POST", "/api/1/envelope/", fn conn ->
        send(test_pid, {:request, ref})

        conn
        |> Plug.Conn.put_resp_header("retry-after", "1")
        |> Plug.Conn.resp(429, ~s<{}>)
      end)

      log =
        capture_log(fn ->
          assert :rate_limited =
                   error(fn ->
                     Transport.encode_and_post_envelope(envelope, FinchClient, _retries = [])
                   end)
        end)

      assert log =~ "[warning]"
      assert log =~ "all data categories"
      assert_received {:request, ^ref}
    end

    test "does not record a client report when Sentry replies with 429",
         %{bypass: bypass, client_report_sender: sender} do
      envelope = Envelope.from_event(Event.create_event(message: "Hello"))

      Bypass.expect(bypass, "POST", "/api/1/envelope/", fn conn ->
        conn
        |> Plug.Conn.put_resp_header("retry-after", "1")
        |> Plug.Conn.resp(429, ~s<{}>)
      end)

      assert {:error, %ClientError{reason: :rate_limited}} =
               Transport.encode_and_post_envelope(envelope, FinchClient, _retries = [])

      assert :sys.get_state(sender) == %{}
    end

    test "stops retrying when a failed response carried a rate limit", %{bypass: bypass} do
      envelope = Envelope.from_event(Event.create_event(message: "Hello"))
      test_pid = self()
      ref = make_ref()

      Bypass.expect(bypass, "POST", "/api/1/envelope/", fn conn ->
        send(test_pid, {:request, ref})

        conn
        |> Plug.Conn.put_resp_header("X-Sentry-Rate-Limits", "60:error:key")
        |> Plug.Conn.resp(500, ~s<{}>)
      end)

      assert {:error, %ClientError{reason: :rate_limited}} =
               Transport.encode_and_post_envelope(envelope, FinchClient, _retries = [0])

      assert_received {:request, ^ref}
      refute_received {:request, ^ref}
    end

    test "strips newly rate-limited attachments before retrying", %{bypass: bypass} do
      test_pid = self()
      ref = make_ref()

      stub_attachment_limit_on_first_attempt(bypass, test_pid, ref)

      assert {:ok, "retried"} =
               Transport.encode_and_post_envelope(
                 envelope_with_attachment(),
                 FinchClient,
                 _retries = [0]
               )

      assert_received {:sent_attachment?, ^ref, true}
      assert_received {:sent_attachment?, ^ref, false}
    end

    test "records a retry-stripped attachment once",
         %{bypass: bypass, client_report_sender: sender} do
      stub_attachment_limit_on_first_attempt(bypass, self(), make_ref())

      assert {:ok, "retried"} =
               Transport.encode_and_post_envelope(
                 envelope_with_attachment(),
                 FinchClient,
                 _retries = [0]
               )

      assert :sys.get_state(sender) == %{{:ratelimit_backoff, "attachment"} => 1}
    end

    test "fails immediately when Sentry replies with 413 (envelope too large)", %{bypass: bypass} do
      envelope = Envelope.from_event(Event.create_event(message: "Hello"))
      test_pid = self()
      ref = make_ref()

      Bypass.expect(bypass, "POST", "/api/1/envelope/", fn conn ->
        send(test_pid, {:request, ref})

        conn
        |> Plug.Conn.put_resp_header("x-sentry-error", "Payload Too Large")
        |> Plug.Conn.resp(413, ~s<Payload Too Large>)
      end)

      {:error, %ClientError{} = error} =
        Transport.encode_and_post_envelope(envelope, FinchClient, _retries = [100, 200])

      assert error.reason == :envelope_too_large
      assert {413, headers, "Payload Too Large"} = error.http_response
      assert :proplists.get_value("x-sentry-error", headers, nil) == "Payload Too Large"

      assert Exception.message(error) =~
               "the envelope was rejected due to exceeding size limits"

      assert_received {:request, ^ref}
      refute_received {:request, ^ref}

      log =
        capture_log(fn ->
          Transport.encode_and_post_envelope(envelope, FinchClient, _retries = [])
        end)

      assert log =~ "[warning]"
      assert log =~ "exceeding size limits"
    end

    test "updates rate limits from X-Sentry-Rate-Limits header in 200 OK response", %{
      bypass: bypass
    } do
      envelope = Envelope.from_event(Event.create_event(message: "Hello"))

      # Simulate Sentry sending rate limit in successful response
      Bypass.expect(bypass, "POST", "/api/1/envelope/", fn conn ->
        conn
        |> Plug.Conn.put_resp_header("X-Sentry-Rate-Limits", "60:error:key")
        |> Plug.Conn.resp(200, ~s<{"id":"abc123"}>)
      end)

      # Request should succeed
      assert {:ok, "abc123"} = Transport.encode_and_post_envelope(envelope, HackneyClient)

      # But rate limit should be stored
      assert Transport.RateLimiter.rate_limited?("error")
      refute Transport.RateLimiter.rate_limited?("transaction")
    end

    test "updates rate limits from X-Sentry-Rate-Limits header in error responses", %{
      bypass: bypass
    } do
      envelope = Envelope.from_event(Event.create_event(message: "Hello"))

      # Simulate Sentry sending rate limit in error response
      Bypass.expect(bypass, "POST", "/api/1/envelope/", fn conn ->
        conn
        |> Plug.Conn.put_resp_header("X-Sentry-Rate-Limits", "120:transaction:organization")
        |> Plug.Conn.resp(500, ~s<{"error":"Internal Server Error"}>)
      end)

      # Request should fail
      assert {:error, %ClientError{reason: :server_error}} =
               Transport.encode_and_post_envelope(envelope, HackneyClient, _retries = [])

      # But rate limit should still be stored
      assert Transport.RateLimiter.rate_limited?("transaction")
      refute Transport.RateLimiter.rate_limited?("error")
    end

    test "proactively enforces rate limits from 200 OK before subsequent requests", %{
      bypass: bypass
    } do
      # First request returns 200 with rate limit header
      Bypass.expect(bypass, "POST", "/api/1/envelope/", fn conn ->
        conn
        |> Plug.Conn.put_resp_header("X-Sentry-Rate-Limits", "60:error:key")
        |> Plug.Conn.resp(200, ~s<{"id":"first-event"}>)
      end)

      envelope1 = Envelope.from_event(Event.create_event(message: "First error"))
      assert {:ok, "first-event"} = Transport.encode_and_post_envelope(envelope1, HackneyClient)

      # Verify rate limit was stored
      assert Transport.RateLimiter.rate_limited?("error")

      # Second error event should be dropped BEFORE making HTTP request
      # This happens at the higher level (encode_and_post_envelope checks rate limits first)
      envelope2 = Envelope.from_event(Event.create_event(message: "Second error"))

      # The bypass will NOT receive a request because it's dropped before sending
      assert {:error, %ClientError{reason: :rate_limited}} =
               Transport.encode_and_post_envelope(envelope2, HackneyClient, _retries = [])
    end

    test "sends an event without attachments when attachments are rate limited", %{bypass: bypass} do
      event = Event.create_event(message: "event with attachment")
      event = %Event{event | attachments: [%Attachment{filename: "report.txt", data: "report"}]}

      envelope = Envelope.from_event(event)
      set_rate_limit("attachment")

      Bypass.expect_once(bypass, "POST", "/api/1/envelope/", fn conn ->
        assert {:ok, body, conn} = Plug.Conn.read_body(conn)
        assert [{%{"type" => "event"}, _event}] = decode_envelope!(body)
        Plug.Conn.resp(conn, 200, ~s<{"id":"event-id"}>)
      end)

      assert {:ok, "event-id"} = Transport.encode_and_post_envelope(envelope, FinchClient)
    end

    test "sends an event while dropping all of its rate-limited attachments",
         %{bypass: bypass, client_report_sender: sender} do
      event = Event.create_event(message: "event with attachments")

      event =
        %Event{
          event
          | attachments: [
              %Attachment{filename: "first.txt", data: "first"},
              %Attachment{filename: "second.txt", data: "second"}
            ]
        }

      envelope = Envelope.from_event(event)
      set_rate_limit("attachment")

      Bypass.expect_once(bypass, "POST", "/api/1/envelope/", fn conn ->
        assert {:ok, body, conn} = Plug.Conn.read_body(conn)
        assert [{%{"type" => "event"}, _event}] = decode_envelope!(body)
        Plug.Conn.resp(conn, 200, ~s<{"id":"event-id"}>)
      end)

      assert {:ok, "event-id"} = Transport.encode_and_post_envelope(envelope, FinchClient)

      assert :sys.get_state(sender) == %{
               {:ratelimit_backoff, "attachment"} => 2
             }
    end

    test "sends an event without attachments when attachment items are rate limited", %{
      bypass: bypass
    } do
      event = Event.create_event(message: "event with attachment")
      event = %Event{event | attachments: [%Attachment{filename: "report.txt", data: "report"}]}
      envelope = Envelope.from_event(event)
      set_rate_limit("attachment_item")

      Bypass.expect_once(bypass, "POST", "/api/1/envelope/", fn conn ->
        assert {:ok, body, conn} = Plug.Conn.read_body(conn)
        assert [{%{"type" => "event"}, _event}] = decode_envelope!(body)
        Plug.Conn.resp(conn, 200, ~s<{"id":"event-id"}>)
      end)

      assert {:ok, "event-id"} = Transport.encode_and_post_envelope(envelope, FinchClient)
    end

    test "records only dropped attachments in the client report", %{client_report_sender: sender} do
      event = Event.create_event(message: "event with attachment")
      attachment = %Attachment{filename: "report.txt", data: "report"}
      envelope = Envelope.from_event(%Event{event | attachments: [attachment]})
      set_rate_limit("attachment")

      assert {:ok, _event_id} =
               Transport.encode_and_post_envelope(envelope, FinchClient, _retries = [])

      assert :sys.get_state(sender) == %{
               {:ratelimit_backoff, "attachment"} => 1
             }
    end

    test "drops an event and its attachments when the error category is rate limited",
         %{client_report_sender: sender} do
      event = Event.create_event(message: "event with attachment")
      event = %Event{event | attachments: [%Attachment{filename: "report.txt", data: "report"}]}
      envelope = Envelope.from_event(event)
      set_rate_limit("error")

      assert {:error, %ClientError{reason: :rate_limited}} =
               Transport.encode_and_post_envelope(envelope, FinchClient, _retries = [])

      assert :sys.get_state(sender) == %{
               {:ratelimit_backoff, "attachment"} => 1,
               {:ratelimit_backoff, "error"} => 1
             }
    end

    test "drops an event and its attachments when error and attachment limits are active",
         %{client_report_sender: sender} do
      event = Event.create_event(message: "event with attachment")
      event = %Event{event | attachments: [%Attachment{filename: "report.txt", data: "report"}]}
      envelope = Envelope.from_event(event)
      set_rate_limit("error")
      set_rate_limit("attachment")

      assert {:error, %ClientError{reason: :rate_limited}} =
               Transport.encode_and_post_envelope(envelope, FinchClient, _retries = [])

      assert :sys.get_state(sender) == %{
               {:ratelimit_backoff, "attachment"} => 1,
               {:ratelimit_backoff, "error"} => 1
             }
    end

    test "drops an event and its attachments when a global rate limit is active" do
      event = Event.create_event(message: "event with attachment")
      event = %Event{event | attachments: [%Attachment{filename: "report.txt", data: "report"}]}
      envelope = Envelope.from_event(event)
      set_rate_limit(:global)

      assert {:error, %ClientError{reason: :rate_limited}} =
               Transport.encode_and_post_envelope(envelope, FinchClient, _retries = [])
    end

    test "keeps the longer error limit when a later response carries a shorter one", %{
      bypass: bypass
    } do
      Bypass.expect(bypass, "POST", "/api/1/envelope/", fn conn ->
        assert {:ok, body, conn} = Plug.Conn.read_body(conn)

        rate_limits =
          case decode_envelope!(body) do
            [{%{"type" => "event"}, _item}] -> "60:error:key"
            [{%{"type" => "log"}, _item}] -> "0:error:key"
          end

        conn
        |> Plug.Conn.put_resp_header("X-Sentry-Rate-Limits", rate_limits)
        |> Plug.Conn.resp(200, ~s<{"id":"accepted"}>)
      end)

      assert {:ok, "accepted"} =
               Transport.encode_and_post_envelope(
                 Envelope.from_event(Event.create_event(message: "First")),
                 FinchClient
               )

      assert {:ok, "accepted"} =
               Transport.encode_and_post_envelope(
                 Envelope.from_log_events([make_log_event("keeps flowing")]),
                 FinchClient
               )

      assert {:error, %ClientError{reason: :rate_limited}} =
               Transport.encode_and_post_envelope(
                 Envelope.from_event(Event.create_event(message: "Second")),
                 FinchClient,
                 _retries = []
               )
    end

    test "applies a fractional retry delay from the rate limits header", %{bypass: bypass} do
      Bypass.expect_once(bypass, "POST", "/api/1/envelope/", fn conn ->
        conn
        |> Plug.Conn.put_resp_header("X-Sentry-Rate-Limits", "1.5:error:key")
        |> Plug.Conn.resp(200, ~s<{"id":"first"}>)
      end)

      first = Envelope.from_event(Event.create_event(message: "First"))
      assert {:ok, "first"} = Transport.encode_and_post_envelope(first, FinchClient)

      second = Envelope.from_event(Event.create_event(message: "Second"))

      assert {:error, %ClientError{reason: :rate_limited}} =
               Transport.encode_and_post_envelope(second, FinchClient, _retries = [])
    end

    test "keeps a sub-second limit from the header active until it expires", %{bypass: bypass} do
      stub_rate_limit(bypass, "0.2:error:key")

      first = Envelope.from_event(Event.create_event(message: "First"))
      assert {:ok, "accepted"} = Transport.encode_and_post_envelope(first, FinchClient)

      second = Envelope.from_event(Event.create_event(message: "Second"))

      assert {:error, %ClientError{reason: :rate_limited}} =
               Transport.encode_and_post_envelope(second, FinchClient, _retries = [])

      Process.sleep(250)

      assert {:ok, "accepted"} = Transport.encode_and_post_envelope(second, FinchClient)
    end

    test "warns once when a rate limit starts", %{bypass: bypass} do
      stub_rate_limit(bypass, "60:error:key")

      log =
        capture_log(fn ->
          assert {:ok, "accepted"} =
                   Transport.encode_and_post_envelope(
                     Envelope.from_event(Event.create_event(message: "First")),
                     FinchClient
                   )
        end)

      assert log =~ "[warning]"
      assert log =~ ~s("error")
      assert log =~ "60s"
    end

    test "warns once about a category limited by several quotas", %{bypass: bypass} do
      stub_rate_limit(bypass, "60:error:key, 120:error:organization")

      log =
        capture_log(fn ->
          assert {:ok, "accepted"} =
                   Transport.encode_and_post_envelope(
                     Envelope.from_event(Event.create_event(message: "First")),
                     FinchClient
                   )
        end)

      assert length(String.split(log, ~s("error"))) == 2
      assert log =~ "120s"
      refute log =~ "60s"
    end

    test "stays quiet while an active rate limit drops events", %{bypass: bypass} do
      stub_rate_limit(bypass, "60:error:key")

      assert {:ok, "accepted"} =
               Transport.encode_and_post_envelope(
                 Envelope.from_event(Event.create_event(message: "First")),
                 FinchClient
               )

      log =
        capture_log(fn ->
          for index <- 1..5 do
            assert {:error, %ClientError{reason: :rate_limited}} =
                     Transport.encode_and_post_envelope(
                       Envelope.from_event(Event.create_event(message: "Dropped #{index}")),
                       FinchClient,
                       _retries = []
                     )
          end
        end)

      refute log =~ ~r/\[warning\]\s+Failed to send event to Sentry/
      assert log =~ ~r/\[debug\]\s+Failed to send event to Sentry/
    end

    test "stays quiet when an active rate limit is extended", %{bypass: bypass} do
      stub_rate_limit(bypass, "60:error:key")

      assert {:ok, "accepted"} =
               Transport.encode_and_post_envelope(
                 Envelope.from_event(Event.create_event(message: "First")),
                 FinchClient
               )

      log =
        capture_log(fn ->
          assert {:ok, "accepted"} =
                   Transport.encode_and_post_envelope(
                     Envelope.from_log_events([make_log_event("keeps flowing")]),
                     FinchClient
                   )
        end)

      refute log =~ "Sentry is rate-limiting"
    end

    test "warns again when a rate limit starts after the previous one expired", %{bypass: bypass} do
      stub_rate_limit(bypass, "0.2:error:key")

      assert {:ok, "accepted"} =
               Transport.encode_and_post_envelope(
                 Envelope.from_event(Event.create_event(message: "First")),
                 FinchClient
               )

      Process.sleep(250)

      log =
        capture_log(fn ->
          assert {:ok, "accepted"} =
                   Transport.encode_and_post_envelope(
                     Envelope.from_event(Event.create_event(message: "Second")),
                     FinchClient
                   )
        end)

      assert log =~ "[warning]"
    end

    test "stays quiet about a rate limit that is already over", %{bypass: bypass} do
      stub_rate_limit(bypass, "0:error:key")

      log =
        capture_log(fn ->
          assert {:ok, "accepted"} =
                   Transport.encode_and_post_envelope(
                     Envelope.from_event(Event.create_event(message: "First")),
                     FinchClient
                   )
        end)

      refute log =~ "Sentry is rate-limiting"
    end

    test "handles multiple categories in single X-Sentry-Rate-Limits header", %{bypass: bypass} do
      envelope = Envelope.from_event(Event.create_event(message: "Hello"))

      # Simulate Sentry rate-limiting multiple categories at once
      Bypass.expect(bypass, "POST", "/api/1/envelope/", fn conn ->
        conn
        |> Plug.Conn.put_resp_header(
          "X-Sentry-Rate-Limits",
          "60:error;transaction:key, 120:attachment:org"
        )
        |> Plug.Conn.resp(200, ~s<{"id":"xyz"}>)
      end)

      assert {:ok, "xyz"} = Transport.encode_and_post_envelope(envelope, HackneyClient)

      # Both error and transaction should be rate-limited for 60 seconds
      assert Transport.RateLimiter.rate_limited?("error")
      assert Transport.RateLimiter.rate_limited?("transaction")

      # Attachment should be rate-limited for 120 seconds
      assert Transport.RateLimiter.rate_limited?("attachment")

      # Other categories should not be rate-limited
      refute Transport.RateLimiter.rate_limited?("session")
    end

    test "drops log envelopes when a log_byte rate limit is active", %{bypass: bypass} do
      Bypass.expect_once(bypass, "POST", "/api/1/envelope/", fn conn ->
        conn
        |> Plug.Conn.put_resp_header("X-Sentry-Rate-Limits", "60:log_byte:key")
        |> Plug.Conn.resp(200, ~s<{"id":"first"}>)
      end)

      first = Envelope.from_event(Event.create_event(message: "First"))
      assert {:ok, "first"} = Transport.encode_and_post_envelope(first, HackneyClient)
      assert Transport.RateLimiter.rate_limited?("log_byte")

      log_envelope = Envelope.from_log_events([make_log_event("dropped")])

      assert {:error, %ClientError{reason: :rate_limited}} =
               Transport.encode_and_post_envelope(log_envelope, HackneyClient, _retries = [])
    end

    test "drops metric envelopes when a trace_metric_byte rate limit is active", %{bypass: bypass} do
      Bypass.expect_once(bypass, "POST", "/api/1/envelope/", fn conn ->
        conn
        |> Plug.Conn.put_resp_header("X-Sentry-Rate-Limits", "60:trace_metric_byte:key")
        |> Plug.Conn.resp(200, ~s<{"id":"first"}>)
      end)

      first = Envelope.from_event(Event.create_event(message: "First"))
      assert {:ok, "first"} = Transport.encode_and_post_envelope(first, HackneyClient)
      assert Transport.RateLimiter.rate_limited?("trace_metric_byte")

      metric_envelope = Envelope.from_metric_events([make_metric("dropped", 1)])

      assert {:error, %ClientError{reason: :rate_limited}} =
               Transport.encode_and_post_envelope(metric_envelope, HackneyClient, _retries = [])
    end

    test "names the failing item type when an envelope cannot be sent", %{bypass: bypass} do
      Bypass.expect(bypass, "POST", "/api/1/envelope/", fn conn ->
        Plug.Conn.resp(conn, 500, ~s<{"error": "internal"}>)
      end)

      envelopes = [
        {"event", Envelope.from_event(Event.create_event(message: "Boom"))},
        {"transaction", Envelope.from_transaction(make_transaction())},
        {"check-in",
         Envelope.from_check_in(Sentry.CheckIn.new(status: :ok, monitor_slug: "job"))},
        {"metric", Envelope.from_metric_events([make_metric("failing", 1)])}
      ]

      for {expected_type, envelope} <- envelopes do
        log =
          capture_log(fn ->
            assert {:error, %ClientError{}} =
                     Transport.encode_and_post_envelope(envelope, FinchClient, _retries = [])
          end)

        assert log =~ "Failed to send #{expected_type} to Sentry"
      end
    end
  end

  defp make_log_event(body) do
    %Sentry.LogEvent{
      timestamp: System.system_time(:nanosecond) / 1_000_000_000,
      level: :info,
      body: body
    }
  end

  defp make_transaction do
    now = System.system_time(:microsecond)

    %Sentry.Transaction{
      event_id: Sentry.UUID.uuid4_hex(),
      span_id: Sentry.UUID.uuid4_hex() |> binary_part(0, 16),
      start_timestamp: (now - 1_000_000) / 1_000_000,
      timestamp: now / 1_000_000,
      spans: []
    }
  end

  defp make_metric(name, value) do
    %Sentry.Metric{
      type: :counter,
      name: name,
      value: value,
      timestamp: System.system_time(:nanosecond) / 1_000_000_000,
      attributes: %{}
    }
  end

  defp error(fun) do
    assert {:error, %ClientError{} = error} = fun.()
    assert is_binary(Exception.message(error))
    error.reason
  end

  defp envelope_with_attachment(data \\ "report") do
    event = Event.create_event(message: "event with attachment")
    attachment = %Attachment{filename: "report.txt", data: data}

    Envelope.from_event(%Event{event | attachments: [attachment]})
  end

  # An attachment's payload is raw binary, so the envelope cannot go through
  # decode_envelope!/1 here — match on the item header instead.
  defp stub_attachment_limit_on_first_attempt(bypass, test_pid, ref) do
    Bypass.expect(bypass, "POST", "/api/1/envelope/", fn conn ->
      assert {:ok, body, conn} = Plug.Conn.read_body(conn)
      sent_attachment? = String.contains?(body, ~s("type":"attachment"))
      send(test_pid, {:sent_attachment?, ref, sent_attachment?})

      if sent_attachment? do
        conn
        |> Plug.Conn.put_resp_header("X-Sentry-Rate-Limits", "60:attachment:key")
        |> Plug.Conn.resp(500, ~s<{}>)
      else
        Plug.Conn.resp(conn, 200, ~s<{"id":"retried"}>)
      end
    end)
  end
end
